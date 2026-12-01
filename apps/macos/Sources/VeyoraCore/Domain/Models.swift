import Foundation

// MARK: - Enums

public enum GameSource: String, Codable, CaseIterable, Sendable {
    case local
    case steam
}

/// Lifecycle state. Imported games always start as `backlog`, even when Steam
/// already reports playtime.
public enum GameStatus: String, Codable, CaseIterable, Sendable {
    case backlog
    case playing
    case completed
    case paused
    case dropped

    public var label: String {
        switch self {
        case .backlog: return "待玩"
        case .playing: return "在玩"
        case .completed: return "已完成"
        case .paused: return "暂停"
        case .dropped: return "放弃"
        }
    }

    public var symbolName: String {
        switch self {
        case .backlog: return "tray.full"
        case .playing: return "gamecontroller"
        case .completed: return "checkmark.seal"
        case .paused: return "pause.circle"
        case .dropped: return "xmark.circle"
        }
    }
}

public enum EntityType: String, Codable, CaseIterable, Sendable {
    case game
    case playSession

    /// Mutable fields that may appear in a change payload.
    public var fieldNames: [String] {
        switch self {
        case .game: return Game.fieldNames
        case .playSession: return PlaySession.fieldNames
        }
    }
}

public enum OperationKind: String, Codable, Sendable {
    case create
    case update
    case delete
}

// MARK: - Game

public struct Game: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var source: GameSource
    public var sourceGameId: String?
    public var title: String
    public var normalizedTitle: String
    public var coverURL: String?
    /// User-selected artwork (SteamGridDB or any URL). These win over the
    /// importer-supplied `coverURL` and are synced like any other field.
    public var coverArtURL: String?
    public var heroArtURL: String?
    public var artworkAttribution: String?
    public var artworkSourceURL: String?
    public var platformNames: [String]
    public var status: GameStatus
    /// 0...10 in half steps; nil when unrated.
    public var rating: Double?
    public var tags: [String]
    public var genres: [String]
    public var releaseYear: Int?
    public var startedAt: CivilDate?
    public var completedAt: CivilDate?
    public var notes: String?
    /// Platform-reported total. Never merged into date-based statistics.
    public var importedPlaytimeSeconds: Int64
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var fieldVersions: [String: VersionStamp]

    public static let fieldNames = [
        "source", "sourceGameId", "title", "normalizedTitle", "coverURL",
        "coverArtURL", "heroArtURL", "artworkAttribution", "artworkSourceURL",
        "platformNames", "status", "rating", "tags", "genres", "releaseYear",
        "startedAt", "completedAt", "notes", "importedPlaytimeSeconds", "deletedAt",
    ]

    public init(
        id: String = UUID().uuidString.lowercased(),
        source: GameSource = .local,
        sourceGameId: String? = nil,
        title: String,
        normalizedTitle: String? = nil,
        coverURL: String? = nil,
        coverArtURL: String? = nil,
        heroArtURL: String? = nil,
        artworkAttribution: String? = nil,
        artworkSourceURL: String? = nil,
        platformNames: [String] = [],
        status: GameStatus = .backlog,
        rating: Double? = nil,
        tags: [String] = [],
        genres: [String] = [],
        releaseYear: Int? = nil,
        startedAt: CivilDate? = nil,
        completedAt: CivilDate? = nil,
        notes: String? = nil,
        importedPlaytimeSeconds: Int64 = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        fieldVersions: [String: VersionStamp] = [:]
    ) {
        self.id = id
        self.source = source
        self.sourceGameId = sourceGameId
        self.title = title
        self.normalizedTitle = normalizedTitle ?? NormalizeTitle.apply(title)
        self.coverURL = coverURL
        self.coverArtURL = coverArtURL
        self.heroArtURL = heroArtURL
        self.artworkAttribution = artworkAttribution
        self.artworkSourceURL = artworkSourceURL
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
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.fieldVersions = fieldVersions
    }

    private enum CodingKeys: String, CodingKey {
        case id, source, sourceGameId, title, normalizedTitle, coverURL,
             coverArtURL, heroArtURL, artworkAttribution, artworkSourceURL,
             platformNames, status, rating, tags, genres, releaseYear, startedAt,
             completedAt, notes, importedPlaytimeSeconds, createdAt, updatedAt,
             deletedAt, fieldVersions
    }

    /// Tolerant decoding: another implementation may serialize an empty slice as
    /// null, or omit a field a newer schema added. Missing arrays become empty
    /// arrays, never a decode failure.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        source = try container.decodeIfPresent(GameSource.self, forKey: .source) ?? .local
        sourceGameId = try container.decodeIfPresent(String.self, forKey: .sourceGameId)
        title = try container.decode(String.self, forKey: .title)
        normalizedTitle = try container.decodeIfPresent(String.self, forKey: .normalizedTitle) ?? NormalizeTitle.apply(title)
        coverURL = try container.decodeIfPresent(String.self, forKey: .coverURL)
        coverArtURL = try container.decodeIfPresent(String.self, forKey: .coverArtURL)
        heroArtURL = try container.decodeIfPresent(String.self, forKey: .heroArtURL)
        artworkAttribution = try container.decodeIfPresent(String.self, forKey: .artworkAttribution)
        artworkSourceURL = try container.decodeIfPresent(String.self, forKey: .artworkSourceURL)
        platformNames = try container.decodeIfPresent([String].self, forKey: .platformNames) ?? []
        status = try container.decodeIfPresent(GameStatus.self, forKey: .status) ?? .backlog
        rating = try container.decodeIfPresent(Double.self, forKey: .rating)
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        releaseYear = try container.decodeIfPresent(Int.self, forKey: .releaseYear)
        startedAt = try container.decodeIfPresent(CivilDate.self, forKey: .startedAt)
        completedAt = try container.decodeIfPresent(CivilDate.self, forKey: .completedAt)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        importedPlaytimeSeconds = try container.decodeIfPresent(Int64.self, forKey: .importedPlaytimeSeconds) ?? 0
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
        fieldVersions = try container.decodeIfPresent([String: VersionStamp].self, forKey: .fieldVersions) ?? [:]
    }

    public var isDeleted: Bool { deletedAt != nil }

    /// Stable import identity, nil for local games.
    public var dedupeKey: String? {
        guard source != .local, let sourceGameId, !sourceGameId.isEmpty else { return nil }
        return "\(source.rawValue):\(sourceGameId)"
    }

    /// Imported playtime plus locally recorded sessions.
    public func totalPlaytimeSeconds(localSessionSeconds: Int64) -> Int64 {
        importedPlaytimeSeconds + max(0, localSessionSeconds)
    }

    public var primaryPlatform: String? { platformNames.first }
}

// MARK: - PlaySession

public struct PlaySession: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var gameId: String
    public var playedOn: CivilDate
    public var startedAt: Date?
    public var endedAt: Date?
    public var durationSeconds: Int64
    public var platformName: String?
    public var note: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var fieldVersions: [String: VersionStamp]

    public static let fieldNames = [
        "gameId", "playedOn", "startedAt", "endedAt", "durationSeconds",
        "platformName", "note", "deletedAt",
    ]

    public static let maxDurationSeconds: Int64 = 7 * 24 * 60 * 60

    public init(
        id: String = UUID().uuidString.lowercased(),
        gameId: String,
        playedOn: CivilDate,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        durationSeconds: Int64,
        platformName: String? = nil,
        note: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        fieldVersions: [String: VersionStamp] = [:]
    ) {
        self.id = id
        self.gameId = gameId
        self.playedOn = playedOn
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationSeconds = durationSeconds
        self.platformName = platformName
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.fieldVersions = fieldVersions
    }

    private enum CodingKeys: String, CodingKey {
        case id, gameId, playedOn, startedAt, endedAt, durationSeconds,
             platformName, note, createdAt, updatedAt, deletedAt, fieldVersions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        gameId = try container.decode(String.self, forKey: .gameId)
        playedOn = try container.decode(CivilDate.self, forKey: .playedOn)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        durationSeconds = try container.decodeIfPresent(Int64.self, forKey: .durationSeconds) ?? 0
        platformName = try container.decodeIfPresent(String.self, forKey: .platformName)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
        fieldVersions = try container.decodeIfPresent([String: VersionStamp].self, forKey: .fieldVersions) ?? [:]
    }

    public var isDeleted: Bool { deletedAt != nil }

    public var durationMinutes: Double { Double(durationSeconds) / 60 }
}

// MARK: - Sync entities

public struct ChangeOperation: Identifiable, Hashable, Codable, Sendable {
    public var opId: String
    public var deviceId: String
    public var sequence: UInt64
    public var entityType: EntityType
    public var entityId: String
    public var operation: OperationKind
    public var payload: [String: JSONValue]
    public var fieldVersions: [String: VersionStamp]
    public var createdAt: Date
    public var schemaVersion: Int

    public var id: String { opId }

    public init(
        opId: String = UUID().uuidString.lowercased(),
        deviceId: String,
        sequence: UInt64,
        entityType: EntityType,
        entityId: String,
        operation: OperationKind,
        payload: [String: JSONValue] = [:],
        fieldVersions: [String: VersionStamp] = [:],
        createdAt: Date = Date(),
        schemaVersion: Int = SyncSchema.version
    ) {
        self.opId = opId
        self.deviceId = deviceId
        self.sequence = sequence
        self.entityType = entityType
        self.entityId = entityId
        self.operation = operation
        self.payload = payload
        self.fieldVersions = fieldVersions
        self.createdAt = createdAt
        self.schemaVersion = schemaVersion
    }
}

public struct ChangeBatch: Codable, Sendable {
    public var schemaVersion: Int
    public var deviceId: String
    public var operations: [ChangeOperation]

    public init(schemaVersion: Int = SyncSchema.version, deviceId: String, operations: [ChangeOperation]) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.operations = operations
    }
}

public enum ConflictResolution: String, Codable, CaseIterable, Sendable {
    case unresolved
    case keptLocal
    case keptRemote
    case merged
}

public struct ConflictRecord: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var entityType: EntityType
    public var entityId: String
    public var field: String
    /// The value the local record held before the remote operation was merged.
    public var localValue: JSONValue
    /// The value carried by the incoming operation.
    public var remoteValue: JSONValue
    /// `local` means the incoming value was rejected.
    public var winner: String
    public var localVersion: VersionStamp
    public var remoteVersion: VersionStamp
    public var resolution: ConflictResolution
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        entityType: EntityType,
        entityId: String,
        field: String,
        localValue: JSONValue,
        remoteValue: JSONValue,
        winner: String,
        localVersion: VersionStamp,
        remoteVersion: VersionStamp,
        resolution: ConflictResolution = .unresolved,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.entityType = entityType
        self.entityId = entityId
        self.field = field
        self.localValue = localValue
        self.remoteValue = remoteValue
        self.winner = winner
        self.localVersion = localVersion
        self.remoteVersion = remoteVersion
        self.resolution = resolution
        self.createdAt = createdAt
    }
}

public struct Device: Codable, Hashable, Sendable {
    public var deviceId: String
    public var displayName: String
    public var platform: String
    public var lastSeenAt: Date

    public init(deviceId: String, displayName: String, platform: String, lastSeenAt: Date = Date()) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.platform = platform
        self.lastSeenAt = lastSeenAt
    }
}

// MARK: - Protocol envelopes

public struct PushRequest: Codable, Sendable {
    public var schemaVersion: Int
    public var deviceId: String
    public var operations: [ChangeOperation]
    public var device: Device?

    public init(deviceId: String, operations: [ChangeOperation], device: Device? = nil) {
        self.schemaVersion = SyncSchema.version
        self.deviceId = deviceId
        self.operations = operations
        self.device = device
    }
}

public struct AcceptedOperation: Codable, Sendable {
    public var opId: String
    public var sequence: UInt64
}

public struct RejectedOperation: Codable, Sendable {
    public var opId: String
    public var code: String
    public var message: String
}

public struct PushResponse: Codable, Sendable {
    public var accepted: [AcceptedOperation]
    public var duplicates: [String]
    public var rejected: [RejectedOperation]
    public var cursor: SyncCursor
}

public struct PullRequest: Codable, Sendable {
    public var schemaVersion: Int
    public var deviceId: String
    public var cursor: SyncCursor
    public var resume: String?
    public var limit: Int?
    public var includeOwn: Bool

    public init(deviceId: String, cursor: SyncCursor, resume: String? = nil, limit: Int? = nil, includeOwn: Bool = false) {
        self.schemaVersion = SyncSchema.version
        self.deviceId = deviceId
        self.cursor = cursor
        self.resume = resume
        self.limit = limit
        self.includeOwn = includeOwn
    }
}

public struct PullResponse: Codable, Sendable {
    public var operations: [ChangeOperation]
    public var cursor: SyncCursor
    public var resume: String
    public var hasMore: Bool
    public var devices: [Device]
}

public struct StatusResponse: Codable, Sendable {
    public var schemaVersion: Int
    public var cursor: SyncCursor
    public var operationCount: Int
    public var tombstoneCount: Int
    public var devices: [Device]
    public var serverTime: Date?
}

public struct HealthResponse: Codable, Sendable {
    public var status: String
    public var schemaVersion: Int
    public var serverTime: Date?
}

public enum SyncSchema {
    public static let version = 1
    public static let platformMacOS = "macos"
    public static let platformHarmonyOS = "harmonyos"
}

// MARK: - Validation issues

public struct ValidationIssue: Error, Hashable, Sendable, Identifiable {
    public var field: String
    public var message: String
    public var id: String { field + "|" + message }

    public init(field: String, message: String) {
        self.field = field
        self.message = message
    }
}

public struct ValidationFailure: Error, Hashable, Sendable {
    public var issues: [ValidationIssue]

    public init(_ issues: [ValidationIssue]) {
        self.issues = issues
    }

    public var localizedDescription: String {
        issues.map { "\($0.field): \($0.message)" }.joined(separator: "; ")
    }
}
