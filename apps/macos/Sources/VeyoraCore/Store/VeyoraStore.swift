import Foundation
import SystemConfiguration

/// The app's local database: typed rows, a per-device operation outbox and the
/// applied-stream cursor.
///
/// Every mutation happens in one SQLite transaction that writes the row **and**
/// the change operation, so a crash can never leave a local edit that will not
/// be synced. Reads never touch the network.
public final class VeyoraStore {
    public let database: SQLiteDatabase
    public private(set) var device: Device
    public let platform: String

    private let encoder = VeyoraJSON.encoder()
    private let decoder = VeyoraJSON.decoder()

    // MARK: - Lifecycle

    /// Opens or creates the database and makes sure this install has an identity.
    public init(
        path: String,
        platform: String = SyncSchema.platformMacOS,
        defaultDeviceName: String = VeyoraStore.suggestedDeviceName()
    ) throws {
        let database = try SQLiteDatabase(path: path)
        try Migrations.migrate(database)
        self.database = database
        self.platform = platform

        let deviceID = try Self.ensureSetting(database, key: "device.id") {
            UUID().uuidString.lowercased()
        }
        let name = try Self.ensureSetting(database, key: "device.name") {
            defaultDeviceName
        }
        self.device = Device(deviceId: deviceID, displayName: name, platform: platform)
        try Self.ensureSetting(database, key: "local.sequence") { "0" }
        try Self.ensureSetting(database, key: "sync.cursor") { "{}" }
        try database.execute(
            "INSERT INTO devices (device_id, display_name, platform, created_at) VALUES (?, ?, ?, ?) ON CONFLICT(device_id) DO UPDATE SET display_name = excluded.display_name, platform = excluded.platform",
            [.text(deviceID), .text(name), .text(platform), .text(VeyoraJSON.format(Date()))]
        )
    }

    /// Default database location in Application Support.
    public static func defaultDatabasePath() throws -> String {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = base.appending(path: "Veyora", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "veyora.db").path(percentEncoded: false)
    }

    /// Reads the computer name from local configuration. `ProcessInfo.hostName`
    /// would trigger the macOS local-network prompt on first launch for no
    /// reason, since device naming has nothing to do with the network.
    public static func suggestedDeviceName() -> String {
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty {
            return name
        }
        return "我的 Mac"
    }

    public var schemaVersion: Int { (try? Int(database.userVersion)) ?? 0 }

    // MARK: - Settings

    public func setting(_ key: String) -> String? {
        (try? database.query("SELECT value FROM settings WHERE key = ?", [.text(key)]))?.first?.string("value")
    }

    public func setSetting(_ key: String, _ value: String?) throws {
        if let value {
            try database.execute(
                "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                [.text(key), .text(value)]
            )
        } else {
            try database.execute("DELETE FROM settings WHERE key = ?", [.text(key)])
        }
    }

    private func boolSetting(_ key: String) -> Bool { setting(key) == "1" }

    public var serverURL: String? {
        get { setting("sync.serverURL") }
        set { try? setSetting("sync.serverURL", newValue) }
    }

    public var isSyncConfigured: Bool { serverURL?.isEmpty == false }

    public var lastSyncAt: Date? {
        setting("sync.lastSyncAt").flatMap(VeyoraJSON.parse)
    }

    public var lastSyncError: String? {
        setting("sync.lastError")
    }

    public func recordSyncSuccess(at date: Date = Date()) throws {
        try setSetting("sync.lastSyncAt", VeyoraJSON.format(date))
        try setSetting("sync.lastError", nil)
    }

    public func recordSyncFailure(_ message: String) throws {
        try setSetting("sync.lastError", message)
    }

    public var cursor: SyncCursor {
        guard let raw = setting("sync.cursor"), let data = raw.data(using: .utf8),
              let cursor = try? decoder.decode(SyncCursor.self, from: data)
        else { return [:] }
        return cursor
    }

    public func setCursor(_ cursor: SyncCursor) throws {
        let data = try encoder.encode(cursor)
        try setSetting("sync.cursor", String(data: data, encoding: .utf8))
    }

    public var resumeToken: String? {
        get { setting("sync.resume") }
        set { try? setSetting("sync.resume", newValue) }
    }

    public var isDeviceRegistered: Bool {
        get { boolSetting("sync.deviceRegistered") }
        set { try? setSetting("sync.deviceRegistered", newValue ? "1" : nil) }
    }

    public func setDeviceName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else {
            throw ValidationFailure([.init(field: "displayName", message: "设备名称需为 1–80 个字符")])
        }
        device.displayName = trimmed
        try database.transaction {
            try setSetting("device.name", trimmed)
            try database.execute(
                "UPDATE devices SET display_name = ? WHERE device_id = ?",
                [.text(trimmed), .text(device.deviceId)]
            )
        }
    }

    // MARK: - Games

    public func games(includeDeleted: Bool = false) throws -> [Game] {
        let sql = includeDeleted
            ? "SELECT * FROM games ORDER BY updated_at DESC"
            : "SELECT * FROM games WHERE deleted_at IS NULL ORDER BY updated_at DESC"
        return try database.query(sql).compactMap { row in
            guard let game = try? game(from: row) else { return nil }
            return game
        }
    }

    public func game(id: String) throws -> Game? {
        guard let row = try database.query("SELECT * FROM games WHERE id = ?", [.text(id)]).first else {
            return nil
        }
        return try game(from: row)
    }

    @discardableResult
    public func createGame(_ draft: GameDraft) throws -> Game {
        try database.transaction {
            let now = Date()
            var game = draft.makeGame(now: now)
            game.normalizedTitle = NormalizeTitle.apply(game.title)
            game.platformNames = Validators.dedupePlatformNames(game.platformNames)
            game.tags = Validators.dedupeStrings(game.tags)
            game.genres = Validators.dedupeStrings(game.genres)
            try Self.requireValid(GameValidator.validate(game))

            var payload = Self.payload(of: game)
            payload.removeValue(forKey: "deletedAt")
            let stamp = try nextStamp()
            game.fieldVersions = payload.keys.reduce(into: [:]) { result, key in
                result[key] = stamp
            }
            try upsert(game, extras: [:])
            try enqueue(
                type: .game, entityId: game.id, operation: .create,
                payload: payload,
                versions: game.fieldVersions,
                sequence: stamp.counter, at: now
            )
            return game
        }
    }

    @discardableResult
    public func updateGame(id: String, _ mutate: (inout Game) -> Void) throws -> Game {
        try database.transaction {
            guard var game = try self.game(id: id) else {
                throw ValidationFailure([.init(field: "id", message: "游戏不存在")])
            }
            let before = game
            mutate(&game)
            game.normalizedTitle = NormalizeTitle.apply(game.title)
            game.platformNames = Validators.dedupePlatformNames(game.platformNames)
            game.tags = Validators.dedupeStrings(game.tags)
            game.genres = Validators.dedupeStrings(game.genres)
            try Self.requireValid(GameValidator.validate(game))

            let changed = Self.changedFields(before: before, after: game)
            guard !changed.isEmpty else { return game }

            let now = Date()
            let stamp = try nextStamp()
            for field in changed.keys { game.fieldVersions[field] = stamp }
            game.updatedAt = now
            try upsert(game, extras: try extras(type: .game, id: id))
            try enqueue(
                type: .game, entityId: id, operation: .update,
                payload: changed,
                versions: changed.keys.reduce(into: [:]) { result, key in result[key] = stamp },
                sequence: stamp.counter, at: now
            )
            return game
        }
    }

    public func deleteGame(id: String) throws {
        try database.transaction {
            guard var game = try self.game(id: id) else { return }
            guard game.deletedAt == nil else { return }
            let now = Date()
            let stamp = try nextStamp()
            game.deletedAt = now
            game.updatedAt = now
            game.fieldVersions["deletedAt"] = stamp
            try upsert(game, extras: try extras(type: .game, id: id))
            try enqueue(
                type: .game, entityId: id, operation: .delete,
                payload: [:], versions: [:], sequence: stamp.counter, at: now
            )
        }
    }

    public func restoreGame(id: String) throws {
        try updateGame(id: id) { $0.deletedAt = nil }
    }

    // MARK: - Steam import bookkeeping

    /// Looks a game up by `(source = steam, sourceGameId = appId)`.
    public func gameBySteamId(_ appId: String) throws -> Game? {
        guard let row = try database.query(
            "SELECT * FROM games WHERE source = 'steam' AND source_game_id = ?",
            [.text(appId)]
        ).first else { return nil }
        return try game(from: row)
    }

    /// Title last written by the Steam importer. nil means "unknown", which is
    /// treated as "do not overwrite" so a user edit can never be lost.
    public func steamTitleAtImport(gameID: String) throws -> String? {
        try database.query(
            "SELECT steam_title_at_import FROM games WHERE id = ?",
            [.text(gameID)]
        ).first?.string("steam_title_at_import")
    }

    public func setSteamTitleAtImport(gameID: String, title: String) throws {
        try database.execute(
            "UPDATE games SET steam_title_at_import = ? WHERE id = ?",
            [.text(title), .text(gameID)]
        )
    }

    public func steamMetadataFetchedAt(gameID: String) throws -> Date? {
        try database.query(
            "SELECT steam_metadata_at FROM games WHERE id = ?",
            [.text(gameID)]
        ).first?.string("steam_metadata_at").flatMap(VeyoraJSON.parse)
    }

    public func markSteamMetadataFetched(gameID: String, at date: Date = Date()) throws {
        try database.execute(
            "UPDATE games SET steam_metadata_at = ? WHERE id = ?",
            [.text(VeyoraJSON.format(date)), .text(gameID)]
        )
    }

    // MARK: - Sessions

    public func sessions(gameID: String, includeDeleted: Bool = false) throws -> [PlaySession] {
        let sql = includeDeleted
            ? "SELECT * FROM play_sessions WHERE game_id = ? ORDER BY played_on DESC, created_at DESC"
            : "SELECT * FROM play_sessions WHERE game_id = ? AND deleted_at IS NULL ORDER BY played_on DESC, created_at DESC"
        return try database.query(sql, [.text(gameID)]).compactMap { try? session(from: $0) }
    }

    public func allSessions(includeDeleted: Bool = false) throws -> [PlaySession] {
        let sql = includeDeleted
            ? "SELECT * FROM play_sessions ORDER BY played_on DESC, created_at DESC"
            : "SELECT * FROM play_sessions WHERE deleted_at IS NULL ORDER BY played_on DESC, created_at DESC"
        return try database.query(sql).compactMap { try? session(from: $0) }
    }

    public func session(id: String) throws -> PlaySession? {
        guard let row = try database.query("SELECT * FROM play_sessions WHERE id = ?", [.text(id)]).first else {
            return nil
        }
        return try session(from: row)
    }

    @discardableResult
    public func createSession(_ draft: SessionDraft) throws -> PlaySession {
        try database.transaction {
            let now = Date()
            var session = draft.makeSession(now: now)
            session.platformName = Validators.trimmed(session.platformName)
            session.note = Validators.trimmed(session.note)
            try Self.requireValid(SessionValidator.validate(session))

            let payload = Self.payload(of: session)
            let stamp = try nextStamp()
            session.fieldVersions = payload.keys.reduce(into: [:]) { result, key in
                result[key] = stamp
            }
            try upsert(session, extras: [:])
            try enqueue(
                type: .playSession, entityId: session.id, operation: .create,
                payload: payload,
                versions: session.fieldVersions,
                sequence: stamp.counter, at: now
            )
            return session
        }
    }

    @discardableResult
    public func updateSession(id: String, _ mutate: (inout PlaySession) -> Void) throws -> PlaySession {
        try database.transaction {
            guard var session = try self.session(id: id) else {
                throw ValidationFailure([.init(field: "id", message: "会话不存在")])
            }
            let before = session
            mutate(&session)
            session.platformName = Validators.trimmed(session.platformName)
            session.note = Validators.trimmed(session.note)
            try Self.requireValid(SessionValidator.validate(session))

            let changed = Self.changedFields(before: before, after: session)
            guard !changed.isEmpty else { return session }

            let now = Date()
            let stamp = try nextStamp()
            for field in changed.keys { session.fieldVersions[field] = stamp }
            session.updatedAt = now
            try upsert(session, extras: try extras(type: .playSession, id: id))
            try enqueue(
                type: .playSession, entityId: id, operation: .update,
                payload: changed,
                versions: changed.keys.reduce(into: [:]) { result, key in result[key] = stamp },
                sequence: stamp.counter, at: now
            )
            return session
        }
    }

    public func deleteSession(id: String) throws {
        try database.transaction {
            guard var session = try self.session(id: id) else { return }
            guard session.deletedAt == nil else { return }
            let now = Date()
            let stamp = try nextStamp()
            session.deletedAt = now
            session.updatedAt = now
            session.fieldVersions["deletedAt"] = stamp
            try upsert(session, extras: try extras(type: .playSession, id: id))
            try enqueue(
                type: .playSession, entityId: id, operation: .delete,
                payload: [:], versions: [:], sequence: stamp.counter, at: now
            )
        }
    }

    public func restoreSession(id: String) throws {
        try updateSession(id: id) { $0.deletedAt = nil }
    }

    // MARK: - Sync outbox

    public func pendingOperationCount() throws -> Int {
        Int(try database.query(
            "SELECT COUNT(1) AS count FROM change_operations WHERE uploaded_at IS NULL"
        ).first?.int("count") ?? 0)
    }

    public func appliedOperationCount() throws -> Int {
        Int(try database.query(
            "SELECT COUNT(1) AS count FROM applied_operations"
        ).first?.int("count") ?? 0)
    }

    public func rejectedOperationCount() throws -> Int {
        Int(try database.query(
            "SELECT COUNT(1) AS count FROM change_operations WHERE reject_reason IS NOT NULL"
        ).first?.int("count") ?? 0)
    }

    public func pendingOperations(limit: Int = 200) throws -> [ChangeOperation] {
        let rows = try database.query(
            "SELECT * FROM change_operations WHERE uploaded_at IS NULL ORDER BY sequence LIMIT ?",
            [.int(Int64(limit))]
        )
        return try rows.map { try operation(from: $0) }
    }

    /// Marks operations as handled. A rejected operation is also marked so a
    /// permanently invalid write cannot block the queue forever; the reason is
    /// kept for the settings screen.
    public func markUploaded(opIds: [String], rejections: [String: String] = [:]) throws {
        guard !opIds.isEmpty else { return }
        try database.transaction {
            let now = VeyoraJSON.format(Date())
            for opId in opIds {
                try database.execute(
                    "UPDATE change_operations SET uploaded_at = ?, reject_reason = ? WHERE op_id = ?",
                    [.text(now), .text(rejections[opId]), .text(opId)]
                )
            }
        }
    }

    // MARK: - Remote operations

    /// Applies one operation pulled from a backend. Returns nil when the operation
    /// had already been applied (idempotent replay).
    @discardableResult
    public func applyRemote(_ operation: ChangeOperation) throws -> MergeOutcome? {
        try database.transaction { () -> MergeOutcome? in
            let seen = try database.query(
                "SELECT 1 FROM applied_operations WHERE op_id = ?", [.text(operation.opId)]
            )
            if !seen.isEmpty { return nil }

            let existing = try loadRecord(type: operation.entityType, id: operation.entityId)
            let outcome = try MergeEngine.apply(operation: operation, to: existing)
            try saveRecord(outcome.record)
            for conflict in outcome.conflicts {
                try insertConflict(conflict)
            }
            try database.execute(
                "INSERT OR IGNORE INTO applied_operations (op_id, applied_at) VALUES (?, ?)",
                [.text(operation.opId), .text(VeyoraJSON.format(Date()))]
            )
            var cursor = cursor
            cursor.advance(deviceId: operation.deviceId, sequence: operation.sequence)
            try setCursor(cursor)

            // Never let a local write reuse a counter we have already observed.
            var highest = operation.sequence
            for stamp in operation.fieldVersions.values {
                highest = max(highest, stamp.counter)
            }
            let localSequence = UInt64(setting("local.sequence") ?? "0") ?? 0
            if highest > localSequence {
                try setSetting("local.sequence", String(highest))
            }
            return outcome
        }
    }

    public func applyRemote(_ operations: [ChangeOperation]) throws -> Int {
        var applied = 0
        for operation in operations {
            if try applyRemote(operation) != nil { applied += 1 }
        }
        return applied
    }

    // MARK: - Snapshot bootstrap (S3 / WebDAV)

    /// True only when this install has never held any data. A snapshot may only
    /// replace the local state in that case; otherwise chunks are merged.
    public func isEmptyForBootstrap() throws -> Bool {
        for table in ["games", "play_sessions", "change_operations", "applied_operations"] {
            let count = try database.query("SELECT COUNT(1) AS count FROM \(table)").first?.int("count") ?? 0
            if count > 0 { return false }
        }
        return true
    }

    /// Materialized state for a new snapshot: every record, tombstones included.
    public func localSnapshot() throws -> LocalSnapshot {
        LocalSnapshot(
            cursor: cursor,
            games: try games(includeDeleted: true),
            sessions: try allSessions(includeDeleted: true)
        )
    }

    /// Imports a bootstrap snapshot in one transaction. No local change
    /// operations are generated: the snapshot already represents merged state.
    public func importSnapshot(_ snapshot: SyncSnapshot) throws {
        try database.transaction {
            for game in snapshot.games { try upsert(game, extras: [:]) }
            for session in snapshot.sessions { try upsert(session, extras: [:]) }
            try setCursor(cursor.merged(with: snapshot.cursor))
            let observed = snapshot.maxCounter
            let local = UInt64(setting("local.sequence") ?? "0") ?? 0
            if observed > local {
                try setSetting("local.sequence", String(observed))
            }
            try setSetting("sync.snapshotImportedAt", VeyoraJSON.format(Date()))
        }
    }

    // MARK: - Conflicts

    public func conflicts(unresolvedOnly: Bool = false) throws -> [ConflictRecord] {
        let sql = unresolvedOnly
            ? "SELECT * FROM conflicts WHERE resolution = 'unresolved' ORDER BY created_at"
            : "SELECT * FROM conflicts ORDER BY created_at"
        return try database.query(sql).compactMap { row in
            try? ConflictRecord(
                id: row.string("id") ?? "",
                entityType: EntityType(rawValue: row.string("entity_type") ?? "") ?? .game,
                entityId: row.string("entity_id") ?? "",
                field: row.string("field") ?? "",
                localValue: decodeJSONValue(row.string("local_value")),
                remoteValue: decodeJSONValue(row.string("remote_value")),
                winner: row.string("winner") ?? "local",
                localVersion: decodeStamp(row.string("local_version")),
                remoteVersion: decodeStamp(row.string("remote_version")),
                resolution: ConflictResolution(rawValue: row.string("resolution") ?? "") ?? .unresolved,
                createdAt: VeyoraJSON.parse(row.string("created_at") ?? "") ?? Date()
            )
        }
    }

    /// Marks a conflict resolved. Choosing the remote value writes a new local
    /// update so the decision propagates to the other devices.
    public func resolveConflict(id: String, resolution: ConflictResolution) throws {
        guard resolution != .unresolved else {
            throw ValidationFailure([.init(field: "resolution", message: "必须选择处理方式")])
        }
        guard let conflict = try conflicts().first(where: { $0.id == id }) else {
            throw ValidationFailure([.init(field: "id", message: "冲突不存在")])
        }
        if resolution == .keptRemote, conflict.winner == "local" {
            try applyConflictValue(conflict, value: conflict.remoteValue)
        } else if resolution == .keptRemote, conflict.winner == "remote" {
            // Remote value is already applied.
        } else if resolution == .keptLocal, conflict.winner == "remote" {
            try applyConflictValue(conflict, value: conflict.localValue)
        }
        try database.execute(
            "UPDATE conflicts SET resolution = ? WHERE id = ?",
            [.text(resolution.rawValue), .text(id)]
        )
    }

    private func applyConflictValue(_ conflict: ConflictRecord, value: JSONValue) throws {
        switch conflict.entityType {
        case .game:
            try updateGame(id: conflict.entityId) { game in
                Game.apply(field: conflict.field, value: value, to: &game)
            }
        case .playSession:
            try updateSession(id: conflict.entityId) { session in
                PlaySession.apply(field: conflict.field, value: value, to: &session)
            }
        }
    }

    // MARK: - Row conversion

    private func game(from row: Row) throws -> Game {
        let id = row.string("id") ?? ""
        let createdAt = VeyoraJSON.parse(row.string("created_at") ?? "") ?? Date()
        let updatedAt = VeyoraJSON.parse(row.string("updated_at") ?? "") ?? createdAt
        return Game(
            id: id,
            source: GameSource(rawValue: row.string("source") ?? "") ?? .local,
            sourceGameId: row.string("source_game_id"),
            title: row.string("title") ?? "",
            normalizedTitle: row.string("normalized_title") ?? "",
            coverURL: row.string("cover_url"),
            coverArtURL: row.string("cover_art_url"),
            heroArtURL: row.string("hero_art_url"),
            artworkAttribution: row.string("artwork_attribution"),
            artworkSourceURL: row.string("artwork_source_url"),
            platformNames: Self.decodeStringArray(row.string("platform_names")),
            status: GameStatus(rawValue: row.string("status") ?? "") ?? .backlog,
            rating: row.double("rating"),
            tags: Self.decodeStringArray(row.string("tags")),
            genres: Self.decodeStringArray(row.string("genres")),
            releaseYear: row.int("release_year").map(Int.init),
            startedAt: row.string("started_at").flatMap(CivilDate.init),
            completedAt: row.string("completed_at").flatMap(CivilDate.init),
            notes: row.string("notes"),
            importedPlaytimeSeconds: row.int("imported_playtime_seconds") ?? 0,
            createdAt: createdAt,
            updatedAt: updatedAt,
            deletedAt: row.string("deleted_at").flatMap(VeyoraJSON.parse),
            fieldVersions: Self.decodeVersions(row.string("field_versions"))
        )
    }

    private func session(from row: Row) throws -> PlaySession {
        let createdAt = VeyoraJSON.parse(row.string("created_at") ?? "") ?? Date()
        let updatedAt = VeyoraJSON.parse(row.string("updated_at") ?? "") ?? createdAt
        guard let playedOn = row.string("played_on").flatMap(CivilDate.init) else {
            throw ValidationFailure([.init(field: "playedOn", message: "日期损坏")])
        }
        return PlaySession(
            id: row.string("id") ?? "",
            gameId: row.string("game_id") ?? "",
            playedOn: playedOn,
            startedAt: row.string("started_at").flatMap(VeyoraJSON.parse),
            endedAt: row.string("ended_at").flatMap(VeyoraJSON.parse),
            durationSeconds: row.int("duration_seconds") ?? 0,
            platformName: row.string("platform_name"),
            note: row.string("note"),
            createdAt: createdAt,
            updatedAt: updatedAt,
            deletedAt: row.string("deleted_at").flatMap(VeyoraJSON.parse),
            fieldVersions: Self.decodeVersions(row.string("field_versions"))
        )
    }

    private func loadRecord(type: EntityType, id: String) throws -> EntityRecord? {
        switch type {
        case .game:
            guard let row = try database.query("SELECT * FROM games WHERE id = ?", [.text(id)]).first else {
                return nil
            }
            var record = EntityRecord(game: try game(from: row))
            record.fields.merge(Self.decodeExtraFields(row.string("extra_fields"))) { _, new in new }
            return record
        case .playSession:
            guard let row = try database.query("SELECT * FROM play_sessions WHERE id = ?", [.text(id)]).first else {
                return nil
            }
            var record = EntityRecord(session: try session(from: row))
            record.fields.merge(Self.decodeExtraFields(row.string("extra_fields"))) { _, new in new }
            return record
        }
    }

    private func saveRecord(_ record: EntityRecord) throws {
        let extras = Self.extraFields(record)
        switch record.type {
        case .game:
            var game = try record.gameUnvalidated()
            game.normalizedTitle = NormalizeTitle.apply(game.title)
            try upsert(game, extras: extras)
        case .playSession:
            let session = try record.sessionUnvalidated()
            try upsert(session, extras: extras)
        }
    }

    private func extras(type: EntityType, id: String) throws -> [String: JSONValue] {
        let table = type == .game ? "games" : "play_sessions"
        let row = try database.query("SELECT extra_fields FROM \(table) WHERE id = ?", [.text(id)]).first
        return Self.decodeExtraFields(row?.string("extra_fields"))
    }

    private func upsert(_ game: Game, extras: [String: JSONValue]) throws {
        try database.execute(
            """
            INSERT INTO games (
                id, source, source_game_id, title, normalized_title, cover_url,
                cover_art_url, hero_art_url, artwork_attribution, artwork_source_url,
                platform_names, status, rating, tags, genres, release_year,
                started_at, completed_at, notes, imported_playtime_seconds,
                created_at, updated_at, deleted_at, field_versions, extra_fields
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                source = excluded.source, source_game_id = excluded.source_game_id,
                title = excluded.title, normalized_title = excluded.normalized_title,
                cover_url = excluded.cover_url,
                cover_art_url = excluded.cover_art_url, hero_art_url = excluded.hero_art_url,
                artwork_attribution = excluded.artwork_attribution,
                artwork_source_url = excluded.artwork_source_url,
                platform_names = excluded.platform_names,
                status = excluded.status, rating = excluded.rating, tags = excluded.tags,
                genres = excluded.genres, release_year = excluded.release_year,
                started_at = excluded.started_at, completed_at = excluded.completed_at,
                notes = excluded.notes, imported_playtime_seconds = excluded.imported_playtime_seconds,
                created_at = excluded.created_at, updated_at = excluded.updated_at,
                deleted_at = excluded.deleted_at, field_versions = excluded.field_versions,
                extra_fields = excluded.extra_fields
            """,
            [
                .text(game.id), .text(game.source.rawValue), .text(game.sourceGameId),
                .text(game.title), .text(game.normalizedTitle), .text(game.coverURL),
                .text(game.coverArtURL), .text(game.heroArtURL),
                .text(game.artworkAttribution), .text(game.artworkSourceURL),
                .text(Self.encodeStringArray(game.platformNames)), .text(game.status.rawValue),
                .double(game.rating), .text(Self.encodeStringArray(game.tags)),
                .text(Self.encodeStringArray(game.genres)),
                .int64(game.releaseYear.map(Int64.init)),
                .text(game.startedAt?.description), .text(game.completedAt?.description),
                .text(game.notes), .int64(game.importedPlaytimeSeconds),
                .text(VeyoraJSON.format(game.createdAt)), .text(VeyoraJSON.format(game.updatedAt)),
                .text(game.deletedAt.map(VeyoraJSON.format)),
                .text(Self.encodeVersions(game.fieldVersions)),
                .text(Self.encodeJSONObject(extras)),
            ]
        )
    }

    private func upsert(_ session: PlaySession, extras: [String: JSONValue]) throws {
        try database.execute(
            """
            INSERT INTO play_sessions (
                id, game_id, played_on, started_at, ended_at, duration_seconds,
                platform_name, note, created_at, updated_at, deleted_at,
                field_versions, extra_fields
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                game_id = excluded.game_id, played_on = excluded.played_on,
                started_at = excluded.started_at, ended_at = excluded.ended_at,
                duration_seconds = excluded.duration_seconds,
                platform_name = excluded.platform_name, note = excluded.note,
                created_at = excluded.created_at, updated_at = excluded.updated_at,
                deleted_at = excluded.deleted_at, field_versions = excluded.field_versions,
                extra_fields = excluded.extra_fields
            """,
            [
                .text(session.id), .text(session.gameId), .text(session.playedOn.description),
                .text(session.startedAt.map(VeyoraJSON.format)),
                .text(session.endedAt.map(VeyoraJSON.format)),
                .int64(session.durationSeconds), .text(session.platformName),
                .text(session.note),
                .text(VeyoraJSON.format(session.createdAt)),
                .text(VeyoraJSON.format(session.updatedAt)),
                .text(session.deletedAt.map(VeyoraJSON.format)),
                .text(Self.encodeVersions(session.fieldVersions)),
                .text(Self.encodeJSONObject(extras)),
            ]
        )
    }

    private func insertConflict(_ conflict: ConflictRecord) throws {
        try database.execute(
            """
            INSERT OR IGNORE INTO conflicts (
                id, entity_type, entity_id, field, local_value, remote_value, winner,
                local_version, remote_version, resolution, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(conflict.id), .text(conflict.entityType.rawValue), .text(conflict.entityId),
                .text(conflict.field), .text(conflict.localValue.canonicalDescription),
                .text(conflict.remoteValue.canonicalDescription), .text(conflict.winner),
                .text(Self.encodeStamp(conflict.localVersion)),
                .text(Self.encodeStamp(conflict.remoteVersion)),
                .text(conflict.resolution.rawValue), .text(VeyoraJSON.format(conflict.createdAt)),
            ]
        )
    }

    // MARK: - Outbox helpers

    private func nextStamp() throws -> VersionStamp {
        let current = UInt64(setting("local.sequence") ?? "0") ?? 0
        let next = current + 1
        try setSetting("local.sequence", String(next))
        return VersionStamp(deviceId: device.deviceId, counter: next)
    }

    private func enqueue(
        type: EntityType, entityId: String, operation: OperationKind,
        payload: [String: JSONValue], versions: [String: VersionStamp],
        sequence: UInt64, at date: Date
    ) throws {
        let op = ChangeOperation(
            deviceId: device.deviceId,
            sequence: sequence,
            entityType: type,
            entityId: entityId,
            operation: operation,
            payload: payload,
            fieldVersions: versions,
            createdAt: date
        )
        let payloadText = String(data: try encoder.encode(payload), encoding: .utf8) ?? "{}"
        let versionsText = Self.encodeVersions(versions)
        try database.execute(
            """
            INSERT INTO change_operations (
                op_id, device_id, sequence, entity_type, entity_id, operation,
                payload, field_versions, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(op.opId), .text(op.deviceId), .int64(Int64(op.sequence)),
                .text(op.entityType.rawValue), .text(op.entityId), .text(op.operation.rawValue),
                .text(payloadText), .text(versionsText), .text(VeyoraJSON.format(op.createdAt)),
            ]
        )
    }

    private func operation(from row: Row) throws -> ChangeOperation {
        let payloadData = (row.string("payload") ?? "{}").data(using: .utf8) ?? Data("{}".utf8)
        let payload = (try? decoder.decode([String: JSONValue].self, from: payloadData)) ?? [:]
        return ChangeOperation(
            opId: row.string("op_id") ?? "",
            deviceId: row.string("device_id") ?? "",
            sequence: UInt64(row.int("sequence") ?? 0),
            entityType: EntityType(rawValue: row.string("entity_type") ?? "") ?? .game,
            entityId: row.string("entity_id") ?? "",
            operation: OperationKind(rawValue: row.string("operation") ?? "") ?? .update,
            payload: payload,
            fieldVersions: Self.decodeVersions(row.string("field_versions")),
            createdAt: VeyoraJSON.parse(row.string("created_at") ?? "") ?? Date()
        )
    }

    // MARK: - Field mapping

    static func payload(of game: Game) -> [String: JSONValue] {
        [
            "source": .string(game.source.rawValue),
            "sourceGameId": .init(string: game.sourceGameId),
            "title": .string(game.title),
            "normalizedTitle": .string(NormalizeTitle.apply(game.title)),
            "coverURL": .init(string: game.coverURL),
            "coverArtURL": .init(string: game.coverArtURL),
            "heroArtURL": .init(string: game.heroArtURL),
            "artworkAttribution": .init(string: game.artworkAttribution),
            "artworkSourceURL": .init(string: game.artworkSourceURL),
            "platformNames": .init(strings: game.platformNames),
            "status": .string(game.status.rawValue),
            "rating": .init(double: game.rating),
            "tags": .init(strings: game.tags),
            "genres": .init(strings: game.genres),
            "releaseYear": .init(int: game.releaseYear),
            "startedAt": .init(civilDate: game.startedAt),
            "completedAt": .init(civilDate: game.completedAt),
            "notes": .init(string: game.notes),
            "importedPlaytimeSeconds": .number(Double(game.importedPlaytimeSeconds)),
            "deletedAt": .init(date: game.deletedAt),
        ]
    }

    static func payload(of session: PlaySession) -> [String: JSONValue] {
        [
            "gameId": .string(session.gameId),
            "playedOn": .string(session.playedOn.description),
            "startedAt": .init(date: session.startedAt),
            "endedAt": .init(date: session.endedAt),
            "durationSeconds": .number(Double(session.durationSeconds)),
            "platformName": .init(string: session.platformName),
            "note": .init(string: session.note),
            "deletedAt": .init(date: session.deletedAt),
        ]
    }

    static func changedFields(before: Game, after: Game) -> [String: JSONValue] {
        let old = payload(of: before)
        let new = payload(of: after)
        return new.filter { key, value in old[key] != value }
    }

    static func changedFields(before: PlaySession, after: PlaySession) -> [String: JSONValue] {
        let old = payload(of: before)
        let new = payload(of: after)
        return new.filter { key, value in old[key] != value }
    }

    static func extraFields(_ record: EntityRecord) -> [String: JSONValue] {
        let known = Set(EntityDefaults.fields(for: record.type).keys)
        return record.fields.filter { !known.contains($0.key) }
    }

    // MARK: - Encoding helpers

    private static func requireValid(_ issues: [ValidationIssue]) throws {
        if !issues.isEmpty { throw ValidationFailure(issues) }
    }

    private func decodeJSONValue(_ text: String?) -> JSONValue {
        guard let text, let data = text.data(using: .utf8),
              let value = try? decoder.decode(JSONValue.self, from: data)
        else { return .null }
        return value
    }

    private func decodeStamp(_ text: String?) -> VersionStamp {
        guard let text, let data = text.data(using: .utf8),
              let stamp = try? decoder.decode(VersionStamp.self, from: data)
        else { return VersionStamp(deviceId: "", counter: 0) }
        return stamp
    }

    static func encodeStamp(_ stamp: VersionStamp) -> String {
        (try? String(data: VeyoraJSON.encoder().encode(stamp), encoding: .utf8)) ?? "{}"
    }

    static func decodeVersions(_ text: String?) -> [String: VersionStamp] {
        guard let text, let data = text.data(using: .utf8),
              let versions = try? VeyoraJSON.decoder().decode([String: VersionStamp].self, from: data)
        else { return [:] }
        return versions
    }

    static func encodeVersions(_ versions: [String: VersionStamp]) -> String {
        (try? String(data: VeyoraJSON.encoder().encode(versions), encoding: .utf8)) ?? "{}"
    }

    static func encodeJSONObject(_ object: [String: JSONValue]) -> String {
        (try? String(data: VeyoraJSON.encoder().encode(object), encoding: .utf8)) ?? "{}"
    }

    static func decodeExtraFields(_ text: String?) -> [String: JSONValue] {
        guard let text, let data = text.data(using: .utf8),
              let object = try? VeyoraJSON.decoder().decode([String: JSONValue].self, from: data)
        else { return [:] }
        return object
    }

    static func encodeStringArray(_ values: [String]) -> String {
        (try? String(data: VeyoraJSON.encoder().encode(values), encoding: .utf8)) ?? "[]"
    }

    static func decodeStringArray(_ text: String?) -> [String] {
        guard let text, let data = text.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return values
    }

    private static func ensureSetting(_ database: SQLiteDatabase, key: String, make: () -> String) throws -> String {
        if let existing = try database.query("SELECT value FROM settings WHERE key = ?", [.text(key)]).first,
           let value = existing.string("value") {
            return value
        }
        let value = make()
        try database.execute("INSERT INTO settings (key, value) VALUES (?, ?)", [.text(key), .text(value)])
        return value
    }
}

// MARK: - Drafts

public struct GameDraft: Sendable {
    public var title: String
    public var source: GameSource
    public var sourceGameId: String?
    public var coverURL: String?
    public var platformNames: [String]
    public var status: GameStatus
    public var rating: Double?
    public var tags: [String]
    public var genres: [String]
    public var releaseYear: Int?
    public var startedAt: CivilDate?
    public var completedAt: CivilDate?
    public var notes: String?
    public var importedPlaytimeSeconds: Int64

    public init(
        title: String,
        source: GameSource = .local,
        sourceGameId: String? = nil,
        coverURL: String? = nil,
        platformNames: [String] = ["Steam"],
        status: GameStatus = .backlog,
        rating: Double? = nil,
        tags: [String] = [],
        genres: [String] = [],
        releaseYear: Int? = nil,
        startedAt: CivilDate? = nil,
        completedAt: CivilDate? = nil,
        notes: String? = nil,
        importedPlaytimeSeconds: Int64 = 0
    ) {
        self.title = title
        self.source = source
        self.sourceGameId = sourceGameId
        self.coverURL = coverURL
        self.platformNames = platformNames
        self.status = status
        self.rating = rating
        self.tags = tags
        self.genres = genres
        self.releaseYear = releaseYear
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.notes = notes
        self.importedPlaytimeSeconds = importedPlaytimeSeconds
    }

    public func makeGame(now: Date) -> Game {
        Game(
            source: source,
            sourceGameId: sourceGameId,
            title: title,
            normalizedTitle: NormalizeTitle.apply(title),
            coverURL: coverURL,
            platformNames: platformNames,
            status: status,
            rating: rating,
            tags: tags,
            genres: genres,
            releaseYear: releaseYear,
            startedAt: startedAt,
            completedAt: completedAt,
            notes: notes,
            importedPlaytimeSeconds: importedPlaytimeSeconds,
            createdAt: now,
            updatedAt: now
        )
    }
}

public struct SessionDraft: Sendable {
    public var gameId: String
    public var playedOn: CivilDate
    public var startedAt: Date?
    public var endedAt: Date?
    public var durationSeconds: Int64
    public var platformName: String?
    public var note: String?

    public init(
        gameId: String,
        playedOn: CivilDate,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        durationSeconds: Int64,
        platformName: String? = nil,
        note: String? = nil
    ) {
        self.gameId = gameId
        self.playedOn = playedOn
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.platformName = platformName
        self.note = note
    }

    public func makeSession(now: Date) -> PlaySession {
        PlaySession(
            gameId: gameId,
            playedOn: playedOn,
            startedAt: startedAt,
            endedAt: endedAt,
            durationSeconds: durationSeconds,
            platformName: platformName,
            note: note,
            createdAt: now,
            updatedAt: now
        )
    }
}

// MARK: - Field application for conflict resolution

extension Game {
    static func apply(field: String, value: JSONValue, to game: inout Game) {
        switch field {
        case "title": game.title = value.stringValue ?? game.title
        case "source": game.source = value.stringValue.flatMap(GameSource.init(rawValue:)) ?? game.source
        case "sourceGameId": game.sourceGameId = value.stringValue
        case "coverURL": game.coverURL = value.stringValue
        case "coverArtURL": game.coverArtURL = value.stringValue
        case "heroArtURL": game.heroArtURL = value.stringValue
        case "artworkAttribution": game.artworkAttribution = value.stringValue
        case "artworkSourceURL": game.artworkSourceURL = value.stringValue
        case "platformNames": game.platformNames = value.arrayValue?.compactMap(\.stringValue) ?? []
        case "status": game.status = value.stringValue.flatMap(GameStatus.init(rawValue:)) ?? game.status
        case "rating": game.rating = value.doubleValue
        case "tags": game.tags = value.arrayValue?.compactMap(\.stringValue) ?? []
        case "genres": game.genres = value.arrayValue?.compactMap(\.stringValue) ?? []
        case "releaseYear": game.releaseYear = value.intValue.map(Int.init)
        case "startedAt": game.startedAt = value.stringValue.flatMap(CivilDate.init)
        case "completedAt": game.completedAt = value.stringValue.flatMap(CivilDate.init)
        case "notes": game.notes = value.stringValue
        case "importedPlaytimeSeconds": game.importedPlaytimeSeconds = value.intValue ?? 0
        case "deletedAt": game.deletedAt = value.stringValue.flatMap(VeyoraJSON.parse)
        default: break
        }
    }
}

extension PlaySession {
    static func apply(field: String, value: JSONValue, to session: inout PlaySession) {
        switch field {
        case "gameId": session.gameId = value.stringValue ?? session.gameId
        case "playedOn": session.playedOn = value.stringValue.flatMap(CivilDate.init) ?? session.playedOn
        case "startedAt": session.startedAt = value.stringValue.flatMap(VeyoraJSON.parse)
        case "endedAt": session.endedAt = value.stringValue.flatMap(VeyoraJSON.parse)
        case "durationSeconds": session.durationSeconds = value.intValue ?? session.durationSeconds
        case "platformName": session.platformName = value.stringValue
        case "note": session.note = value.stringValue
        case "deletedAt": session.deletedAt = value.stringValue.flatMap(VeyoraJSON.parse)
        default: break
        }
    }
}

/// Materialized state handed to a file backend when it writes a snapshot.
public struct LocalSnapshot: Sendable, Equatable {
    public var cursor: SyncCursor
    public var games: [Game]
    public var sessions: [PlaySession]

    public init(cursor: SyncCursor, games: [Game], sessions: [PlaySession]) {
        self.cursor = cursor
        self.games = games
        self.sessions = sessions
    }
}
