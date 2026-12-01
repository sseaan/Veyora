import Foundation

/// A materialized entity: business field values plus the stamp that produced
/// each one. Unknown fields are kept so a downgrade never destroys data.
public struct EntityRecord: Hashable, Sendable {
    public var type: EntityType
    public var id: String
    public var fields: [String: JSONValue]
    public var versions: [String: VersionStamp]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        type: EntityType,
        id: String,
        fields: [String: JSONValue],
        versions: [String: VersionStamp] = [:],
        createdAt: Date,
        updatedAt: Date
    ) {
        self.type = type
        self.id = id
        self.fields = fields
        self.versions = versions
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var deletedAt: Date? {
        guard let raw = fields["deletedAt"]?.stringValue else { return nil }
        return VeyoraJSON.parse(raw)
    }

    public var isDeleted: Bool { deletedAt != nil }

    // MARK: - Typed views

    /// Decodes a typed game without validating it. Storage uses this so a
    /// tombstone or a field written by a newer client is never dropped just
    /// because it does not satisfy today's rules.
    public func gameUnvalidated() throws -> Game {
        guard type == .game else {
            throw ValidationFailure([.init(field: "entityType", message: "记录不是游戏")])
        }
        var document = fields
        document["id"] = .string(id)
        document["createdAt"] = .string(VeyoraJSON.format(createdAt))
        document["updatedAt"] = .string(VeyoraJSON.format(updatedAt))
        document["fieldVersions"] = .object(VersionStamp.jsonObject(versions))
        let data = try VeyoraJSON.encoder().encode(document)
        var game = try VeyoraJSON.decoder().decode(Game.self, from: data)
        game.normalizedTitle = NormalizeTitle.apply(game.title)
        return game
    }

    /// Decodes a full typed game, recomputing the derived title key first.
    public func game() throws -> Game {
        let game = try gameUnvalidated()
        let issues = GameValidator.validate(game)
        if !issues.isEmpty { throw ValidationFailure(issues) }
        return game
    }

    /// Decodes a typed session without validating it.
    public func sessionUnvalidated() throws -> PlaySession {
        guard type == .playSession else {
            throw ValidationFailure([.init(field: "entityType", message: "记录不是游玩会话")])
        }
        var document = fields
        document["id"] = .string(id)
        document["createdAt"] = .string(VeyoraJSON.format(createdAt))
        document["updatedAt"] = .string(VeyoraJSON.format(updatedAt))
        document["fieldVersions"] = .object(VersionStamp.jsonObject(versions))
        let data = try VeyoraJSON.encoder().encode(document)
        return try VeyoraJSON.decoder().decode(PlaySession.self, from: data)
    }

    /// Decodes a full typed session.
    public func session() throws -> PlaySession {
        let session = try sessionUnvalidated()
        let issues = SessionValidator.validate(session)
        if !issues.isEmpty { throw ValidationFailure(issues) }
        return session
    }

    // MARK: - Construction from typed values

    public init(game: Game) {
        var fields: [String: JSONValue] = [
            "source": .string(game.source.rawValue),
            "sourceGameId": .init(string: game.sourceGameId),
            "title": .string(game.title),
            "normalizedTitle": .string(game.normalizedTitle),
            "coverURL": .init(string: game.coverURL),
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
        fields["normalizedTitle"] = .string(NormalizeTitle.apply(game.title))
        self.init(
            type: .game,
            id: game.id,
            fields: fields,
            versions: game.fieldVersions,
            createdAt: game.createdAt,
            updatedAt: game.updatedAt
        )
    }

    public init(session: PlaySession) {
        let fields: [String: JSONValue] = [
            "gameId": .string(session.gameId),
            "playedOn": .string(session.playedOn.description),
            "startedAt": .init(date: session.startedAt),
            "endedAt": .init(date: session.endedAt),
            "durationSeconds": .number(Double(session.durationSeconds)),
            "platformName": .init(string: session.platformName),
            "note": .init(string: session.note),
            "deletedAt": .init(date: session.deletedAt),
        ]
        self.init(
            type: .playSession,
            id: session.id,
            fields: fields,
            versions: session.fieldVersions,
            createdAt: session.createdAt,
            updatedAt: session.updatedAt
        )
    }
}

extension VersionStamp {
    static func jsonObject(_ versions: [String: VersionStamp]) -> [String: JSONValue] {
        versions.mapValues { stamp in
            .object(["deviceId": .string(stamp.deviceId), "counter": .number(Double(stamp.counter))])
        }
    }
}

// MARK: - Defaults

public enum EntityDefaults {
    public static func fields(for type: EntityType) -> [String: JSONValue] {
        switch type {
        case .game:
            return [
                "source": .string(GameSource.local.rawValue),
                "sourceGameId": .null,
                "title": .string(""),
                "normalizedTitle": .string(""),
                "coverURL": .null,
                "coverArtURL": .null,
                "heroArtURL": .null,
                "artworkAttribution": .null,
                "artworkSourceURL": .null,
                "platformNames": .array([]),
                "status": .string(GameStatus.backlog.rawValue),
                "rating": .null,
                "tags": .array([]),
                "genres": .array([]),
                "releaseYear": .null,
                "startedAt": .null,
                "completedAt": .null,
                "notes": .null,
                "importedPlaytimeSeconds": .number(0),
                "deletedAt": .null,
            ]
        case .playSession:
            return [
                "gameId": .string(""),
                "playedOn": .string("1970-01-01"),
                "startedAt": .null,
                "endedAt": .null,
                "durationSeconds": .number(0),
                "platformName": .null,
                "note": .null,
                "deletedAt": .null,
            ]
        }
    }
}

// MARK: - Merge

public struct MergeOutcome: Sendable {
    public var record: EntityRecord
    public var created: Bool
    public var changedFields: [String]
    public var conflicts: [ConflictRecord]
}

public enum MergeEngine {
    /// Merges one operation into a record (or creates it) using the same rules
    /// as `internal/domain/materialize.go`.
    public static func apply(
        operation: ChangeOperation,
        to existing: EntityRecord?,
        now: Date = Date()
    ) throws -> MergeOutcome {
        try validateOperation(operation)

        var payload = operation.payload
        var versions = operation.fieldVersions
        if operation.operation == .delete {
            payload = ["deletedAt": .string(VeyoraJSON.format(operation.createdAt))]
            versions = ["deletedAt": VersionStamp(deviceId: operation.deviceId, counter: operation.sequence)]
        }

        var record: EntityRecord
        var created = false
        if var current = existing {
            if operation.createdAt < current.createdAt { current.createdAt = operation.createdAt }
            record = current
        } else {
            record = EntityRecord(
                type: operation.entityType,
                id: operation.entityId,
                fields: EntityDefaults.fields(for: operation.entityType),
                versions: [:],
                createdAt: operation.createdAt,
                updatedAt: operation.createdAt
            )
            created = true
        }

        var changedFields: [String] = []
        var conflicts: [ConflictRecord] = []

        for field in payload.keys.sorted() {
            guard let raw = payload[field] else { continue }
            guard let incoming = versions[field], !incoming.isZero else {
                throw ValidationFailure([.init(field: "fieldVersions", message: "缺少字段 \(field) 的版本")])
            }
            if let message = PayloadValidator.validateField(entityType: operation.entityType, field: field, value: raw) {
                throw ValidationFailure([.init(field: field, message: message)])
            }

            let hasExisting = record.fields[field] != nil
            let existingStamp = record.versions[field]
            let existingValue = record.fields[field]

            if !hasExisting || existingStamp == nil {
                record.fields[field] = raw
                record.versions[field] = incoming
                changedFields.append(field)
                continue
            }

            guard let existingValue, let existingStamp else { continue }
            let comparison = VersionStamp.compare(incoming, existingStamp)
            let sameValue = existingValue == raw

            if comparison > 0 {
                if VersionStamp.concurrent(incoming, existingStamp) && !sameValue {
                    conflicts.append(makeConflict(
                        operation: operation, field: field,
                        localValue: existingValue, remoteValue: raw,
                        localStamp: existingStamp, remoteStamp: incoming, winner: "remote"
                    ))
                }
                record.fields[field] = raw
                record.versions[field] = incoming
                changedFields.append(field)
            } else if comparison < 0,
                      VersionStamp.concurrent(incoming, existingStamp),
                      !sameValue {
                conflicts.append(makeConflict(
                    operation: operation, field: field,
                    localValue: existingValue, remoteValue: raw,
                    localStamp: existingStamp, remoteStamp: incoming, winner: "local"
                ))
            }
        }

        if operation.createdAt > record.updatedAt {
            record.updatedAt = operation.createdAt
        }
        _ = now
        return MergeOutcome(record: record, created: created, changedFields: changedFields, conflicts: conflicts)
    }

    /// Validates operation-level invariants. Unknown payload fields are allowed
    /// (forward compatibility), known ones are checked by PayloadValidator.
    public static func validateOperation(_ operation: ChangeOperation) throws -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func fail(_ field: String, _ message: String) { issues.append(.init(field: field, message: message)) }

        if !Validators.isCanonicalUUID(operation.opId) { fail("opId", "必须是规范 UUID") }
        if !Validators.isCanonicalDeviceId(operation.deviceId) { fail("deviceId", "必须是规范 UUID") }
        if operation.sequence == 0 { fail("sequence", "必须 >= 1") }
        if !Validators.isCanonicalUUID(operation.entityId) { fail("entityId", "必须是规范 UUID") }
        if operation.schemaVersion != SyncSchema.version {
            fail("schemaVersion", "仅支持 \(SyncSchema.version)")
        }
        if operation.createdAt.timeIntervalSince1970 == 0 { fail("createdAt", "不能为空") }

        if operation.operation == .delete {
            if !operation.payload.isEmpty { fail("payload", "删除操作不能携带 payload") }
        } else {
            if operation.payload.isEmpty { fail("payload", "至少需要一个字段") }
            for (field, value) in operation.payload {
                guard let stamp = operation.fieldVersions[field] else {
                    fail("fieldVersions", "缺少字段 \(field) 的版本")
                    continue
                }
                if stamp.deviceId != operation.deviceId {
                    fail("fieldVersions.\(field)", "作者必须是操作设备")
                }
                if stamp.counter > operation.sequence {
                    fail("fieldVersions.\(field)", "counter 不能超过操作序号")
                }
                if let message = PayloadValidator.validateField(
                    entityType: operation.entityType, field: field, value: value
                ) {
                    fail(field, message)
                }
            }
        }

        if operation.operation == .create {
            switch operation.entityType {
            case .game:
                for field in ["title", "source", "status", "platformNames"] where operation.payload[field] == nil {
                    fail("payload.\(field)", "创建时必须提供 \(field)")
                }
            case .playSession:
                if operation.payload["gameId"] == nil { fail("payload.gameId", "创建时必须提供 gameId") }
                if operation.payload["playedOn"] == nil { fail("payload.playedOn", "创建时必须提供游玩日期") }
                if operation.payload["durationSeconds"] == nil { fail("payload.durationSeconds", "创建时必须提供时长") }
            }
        }

        if !issues.isEmpty { throw ValidationFailure(issues) }
        return issues
    }

    private static func makeConflict(
        operation: ChangeOperation,
        field: String,
        localValue: JSONValue,
        remoteValue: JSONValue,
        localStamp: VersionStamp,
        remoteStamp: VersionStamp,
        winner: String
    ) -> ConflictRecord {
        ConflictRecord(
            entityType: operation.entityType,
            entityId: operation.entityId,
            field: field,
            localValue: localValue,
            remoteValue: remoteValue,
            winner: winner,
            localVersion: localStamp,
            remoteVersion: remoteStamp,
            createdAt: operation.createdAt
        )
    }
}

// MARK: - Materializer

public struct ApplyOutcome: Sendable {
    public var opId: String
    public var duplicate: Bool
    public var created: Bool
    public var changedFields: [String]
    public var conflicts: [ConflictRecord]
}

/// In-memory merge used by tests and fixture replay. The app uses the store's
/// row-level merge, which shares `MergeEngine`.
public final class Materializer {
    public private(set) var games: [String: EntityRecord] = [:]
    public private(set) var sessions: [String: EntityRecord] = [:]
    public private(set) var conflicts: [ConflictRecord] = []
    public private(set) var appliedOperations: Set<String> = []
    public private(set) var cursor: SyncCursor = [:]
    public let clock: LogicalClock

    public init(deviceId: String) {
        self.clock = LogicalClock(deviceId: deviceId)
    }

    public func record(_ entityId: String) -> EntityRecord? {
        games[entityId] ?? sessions[entityId]
    }

    public func records(_ type: EntityType) -> [EntityRecord] {
        let source = type == .game ? games : sessions
        return source.values.sorted { $0.id < $1.id }
    }

    @discardableResult
    public func apply(_ operation: ChangeOperation) throws -> ApplyOutcome {
        if appliedOperations.contains(operation.opId) {
            return ApplyOutcome(opId: operation.opId, duplicate: true, created: false, changedFields: [], conflicts: [])
        }
        let existing = operation.entityType == .game
            ? games[operation.entityId]
            : sessions[operation.entityId]
        let outcome = try MergeEngine.apply(operation: operation, to: existing)

        if operation.entityType == .game {
            games[operation.entityId] = outcome.record
        } else {
            sessions[operation.entityId] = outcome.record
        }
        appliedOperations.insert(operation.opId)
        cursor.advance(deviceId: operation.deviceId, sequence: operation.sequence)
        clock.observe(outcome.record.versions.values)
        clock.observe(VersionStamp(deviceId: operation.deviceId, counter: operation.sequence))
        conflicts.append(contentsOf: outcome.conflicts)

        return ApplyOutcome(
            opId: operation.opId,
            duplicate: false,
            created: outcome.created,
            changedFields: outcome.changedFields,
            conflicts: outcome.conflicts
        )
    }

    public func batch(_ operations: [ChangeOperation]) throws -> Int {
        var applied = 0
        for operation in operations {
            let outcome = try apply(operation)
            if !outcome.duplicate { applied += 1 }
        }
        return applied
    }
}
