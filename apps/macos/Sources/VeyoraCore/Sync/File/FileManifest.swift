import Foundation

// MARK: - Canonical values

/// A JSON subset used to produce the byte-exact canonical manifest form.
///
/// Stock encoders disagree about escaping (`<`, `&`, `/`, U+2028) and key order,
/// so the checksum is defined over this hand-built representation instead.
/// See `contracts/sync/sync-v1-file-format.md` §3.1.
public indirect enum SyncCanonicalValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case integer(UInt64)
    case string(String)
    case array([SyncCanonicalValue])
    case object([String: SyncCanonicalValue])

    /// Object keys are sorted byte-wise (UTF-8) and no insignificant whitespace
    /// is emitted.
    public var serialized: String {
        switch self {
        case .null:
            return "null"
        case .bool(let value):
            return value ? "true" : "false"
        case .integer(let value):
            return String(value)
        case .string(let value):
            return Self.quote(value)
        case .array(let values):
            return "[" + values.map(\.serialized).joined(separator: ",") + "]"
        case .object(let values):
            let keys = values.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            let body = keys.map { key in
                Self.quote(key) + ":" + (values[key]?.serialized ?? "null")
            }
            return "{" + body.joined(separator: ",") + "}"
        }
    }

    /// Only `"`, `\` and C0 control characters are escaped. Everything else,
    /// including non-ASCII, `/`, `<`, `>` and `&`, is emitted as raw UTF-8.
    static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// Bridges an unknown JSON field. Floats cannot be canonicalized across
    /// languages, so a newer client must not put them in the manifest.
    init(json value: JSONValue) throws {
        switch value {
        case .null: self = .null
        case .bool(let flag): self = .bool(flag)
        case .number(let number):
            guard number.rounded() == number, number >= 0, number < 9_007_199_254_740_992 else {
                throw FileManifestError.schemaUnsupported("manifest 中的数字必须是非负整数")
            }
            self = .integer(UInt64(number))
        case .string(let text): self = .string(text)
        case .array(let values): self = .array(try values.map(SyncCanonicalValue.init(json:)))
        case .object(let object):
            self = .object(try object.mapValues(SyncCanonicalValue.init(json:)))
        }
    }
}

public enum FileManifestError: Error, LocalizedError, Sendable, Equatable {
    case schemaUnsupported(String)
    case integrity(String)

    public var errorDescription: String? {
        switch self {
        case .schemaUnsupported(let what): return "远端 manifest 版本不受支持：\(what)"
        case .integrity(let what): return "远端 manifest 校验失败：\(what)"
        }
    }
}

// MARK: - Manifest

public struct FileManifestDevice: Codable, Sendable, Equatable {
    public var deviceId: String
    public var displayName: String
    public var platform: String
    public var lastSeenAt: String

    public init(deviceId: String, displayName: String, platform: String, lastSeenAt: String) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.platform = platform
        self.lastSeenAt = lastSeenAt
    }
}

public struct FileManifestChunk: Codable, Sendable, Equatable {
    public var deviceId: String
    public var start: UInt64
    public var end: UInt64
    public var path: String
    public var operationCount: Int
    public var maxSequence: UInt64
    public var sha256: String

    public init(
        deviceId: String,
        start: UInt64,
        end: UInt64,
        path: String,
        operationCount: Int,
        maxSequence: UInt64,
        sha256: String
    ) {
        self.deviceId = deviceId
        self.start = start
        self.end = end
        self.path = path
        self.operationCount = operationCount
        self.maxSequence = maxSequence
        self.sha256 = sha256
    }
}

public struct FileManifestSnapshot: Codable, Sendable, Equatable {
    public var id: String
    public var path: String
    public var upTo: [String: UInt64]
    public var createdAt: String
    public var sha256: String

    public init(id: String, path: String, upTo: [String: UInt64], createdAt: String, sha256: String) {
        self.id = id
        self.path = path
        self.upTo = upTo
        self.createdAt = createdAt
        self.sha256 = sha256
    }
}

/// The decrypted index of a file backend.
public struct FileManifest: Sendable, Equatable {
    public var schemaVersion: Int
    public var format: String
    public var prefix: String
    public var createdAt: String
    public var updatedAt: String
    public var revision: UInt64
    public var devices: [FileManifestDevice]
    public var chunks: [FileManifestChunk]
    public var snapshots: [FileManifestSnapshot]
    public var checksum: String
    /// Fields written by a newer client. Kept so an older client cannot erase
    /// indexes it does not understand.
    public var extra: [String: JSONValue]

    public static let knownKeys: Set<String> = [
        "schemaVersion", "format", "prefix", "createdAt", "updatedAt",
        "revision", "devices", "chunks", "snapshots", "checksum",
    ]

    public init(
        schemaVersion: Int = FileManifest.schemaVersion,
        format: String = SyncCrypto.format,
        prefix: String,
        createdAt: String,
        updatedAt: String,
        revision: UInt64 = 0,
        devices: [FileManifestDevice] = [],
        chunks: [FileManifestChunk] = [],
        snapshots: [FileManifestSnapshot] = [],
        checksum: String = "",
        extra: [String: JSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.format = format
        self.prefix = prefix
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
        self.devices = devices
        self.chunks = chunks
        self.snapshots = snapshots
        self.checksum = checksum
        self.extra = extra
    }

    public static let schemaVersion = 1

    public static func fresh(prefix: String, now: Date = Date()) -> FileManifest {
        let timestamp = VeyoraJSON.format(now)
        return FileManifest(prefix: prefix, createdAt: timestamp, updatedAt: timestamp)
    }

    // MARK: Verification

    public func canonicalJSON(includingChecksum: Bool = false) throws -> String {
        var object: [String: SyncCanonicalValue] = [:]
        object["schemaVersion"] = .integer(UInt64(schemaVersion))
        object["format"] = .string(format)
        object["prefix"] = .string(prefix)
        object["createdAt"] = .string(createdAt)
        object["updatedAt"] = .string(updatedAt)
        object["revision"] = .integer(revision)
        object["devices"] = .array(
            sortedDevices.map { device in
                .object([
                    "displayName": .string(device.displayName),
                    "deviceId": .string(device.deviceId),
                    "lastSeenAt": .string(device.lastSeenAt),
                    "platform": .string(device.platform),
                ])
            }
        )
        object["chunks"] = .array(
            sortedChunks.map { chunk in
                .object([
                    "deviceId": .string(chunk.deviceId),
                    "end": .integer(chunk.end),
                    "maxSequence": .integer(chunk.maxSequence),
                    "operationCount": .integer(UInt64(max(0, chunk.operationCount))),
                    "path": .string(chunk.path),
                    "sha256": .string(chunk.sha256),
                    "start": .integer(chunk.start),
                ])
            }
        )
        object["snapshots"] = .array(
            sortedSnapshots.map { snapshot in
                .object([
                    "createdAt": .string(snapshot.createdAt),
                    "id": .string(snapshot.id),
                    "path": .string(snapshot.path),
                    "sha256": .string(snapshot.sha256),
                    "upTo": .object(snapshot.upTo.mapValues { .integer($0) }),
                ])
            }
        )
        for (key, value) in extra where !Self.knownKeys.contains(key) {
            object[key] = try SyncCanonicalValue(json: value)
        }
        if includingChecksum {
            object["checksum"] = .string(checksum)
        }
        return SyncCanonicalValue.object(object).serialized
    }

    public func computeChecksum() throws -> String {
        Data(try canonicalJSON().utf8).sha256Hex
    }

    /// Object bytes written to the backend: canonical JSON with the checksum.
    public func encodedObject() throws -> Data {
        var copy = self
        copy.checksum = try computeChecksum()
        return Data(try copy.canonicalJSON(includingChecksum: true).utf8)
    }

    public mutating func seal() throws {
        checksum = try computeChecksum()
    }

    public func verify() throws {
        guard schemaVersion == Self.schemaVersion else {
            throw FileManifestError.schemaUnsupported("schemaVersion \(schemaVersion)")
        }
        guard format == SyncCrypto.format else {
            throw FileManifestError.schemaUnsupported("format \(format)")
        }
        guard !checksum.isEmpty else {
            throw FileManifestError.integrity("缺少 checksum")
        }
        let expected = try computeChecksum()
        guard expected.lowercased() == checksum.lowercased() else {
            throw FileManifestError.integrity("checksum 不匹配")
        }
        for chunk in chunks {
            guard let parsed = FileSyncPaths.parseChunkPath(chunk.path),
                  parsed.deviceId == chunk.deviceId.lowercased(),
                  parsed.start == chunk.start,
                  parsed.end == chunk.end
            else {
                throw FileManifestError.integrity("chunk 索引与路径不一致：\(chunk.path)")
            }
            guard chunk.start > 0, chunk.end >= chunk.start,
                  chunk.maxSequence == chunk.end, chunk.operationCount > 0
            else {
                throw FileManifestError.integrity("chunk 区间非法：\(chunk.path)")
            }
        }
    }

    // MARK: Derived

    public var cursor: SyncCursor {
        var result: SyncCursor = [:]
        for chunk in chunks {
            result.advance(deviceId: chunk.deviceId, sequence: chunk.end)
        }
        return result
    }

    public var operationCount: Int {
        chunks.reduce(0) { $0 + $1.operationCount }
    }

    public var latestSnapshot: FileManifestSnapshot? {
        snapshots.max { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }
    }

    func chunks(for deviceId: String) -> [FileManifestChunk] {
        chunks.filter { $0.deviceId == deviceId.lowercased() }.sorted { $0.start < $1.start }
    }

    var sortedChunks: [FileManifestChunk] {
        chunks.sorted {
            if $0.deviceId != $1.deviceId { return $0.deviceId < $1.deviceId }
            return $0.start < $1.start
        }
    }

    var sortedSnapshots: [FileManifestSnapshot] {
        snapshots.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
    }

    var sortedDevices: [FileManifestDevice] {
        devices.sorted { $0.deviceId < $1.deviceId }
    }

    // MARK: Mutation

    public mutating func upsert(device: Device, now: Date = Date()) {
        let entry = FileManifestDevice(
            deviceId: device.deviceId.lowercased(),
            displayName: device.displayName,
            platform: device.platform,
            lastSeenAt: VeyoraJSON.format(now)
        )
        if let index = devices.firstIndex(where: { $0.deviceId == entry.deviceId }) {
            devices[index] = entry
        } else {
            devices.append(entry)
        }
    }

    public mutating func add(chunks newChunks: [FileManifestChunk], now: Date = Date()) {
        for chunk in newChunks where !chunks.contains(where: { $0.path == chunk.path }) {
            chunks.append(chunk)
        }
        updatedAt = VeyoraJSON.format(now)
    }

    public mutating func add(snapshot: FileManifestSnapshot, retention: Int = 3, now: Date = Date()) {
        snapshots.removeAll { $0.id == snapshot.id }
        snapshots.append(snapshot)
        snapshots = Array(sortedSnapshots.suffix(max(1, retention)))
        updatedAt = VeyoraJSON.format(now)
    }
}

// MARK: - Decoding

extension FileManifest: Codable {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, format, prefix, createdAt, updatedAt, revision, devices, chunks, snapshots, checksum
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        format = try container.decode(String.self, forKey: .format)
        prefix = try container.decode(String.self, forKey: .prefix)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        updatedAt = try container.decode(String.self, forKey: .updatedAt)
        revision = try container.decode(UInt64.self, forKey: .revision)
        devices = try container.decodeIfPresent([FileManifestDevice].self, forKey: .devices) ?? []
        chunks = try container.decodeIfPresent([FileManifestChunk].self, forKey: .chunks) ?? []
        snapshots = try container.decodeIfPresent([FileManifestSnapshot].self, forKey: .snapshots) ?? []
        checksum = try container.decodeIfPresent(String.self, forKey: .checksum) ?? ""

        let dynamic = try decoder.container(keyedBy: DynamicKey.self)
        var extras: [String: JSONValue] = [:]
        for key in dynamic.allKeys where !Self.knownKeys.contains(key.stringValue) {
            extras[key.stringValue] = try dynamic.decode(JSONValue.self, forKey: key)
        }
        extra = extras
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(format, forKey: .format)
        try container.encode(prefix, forKey: .prefix)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(revision, forKey: .revision)
        try container.encode(devices, forKey: .devices)
        try container.encode(chunks, forKey: .chunks)
        try container.encode(snapshots, forKey: .snapshots)
        try container.encode(checksum, forKey: .checksum)
        var dynamic = encoder.container(keyedBy: DynamicKey.self)
        for (key, value) in extra where !Self.knownKeys.contains(key) {
            try dynamic.encode(value, forKey: DynamicKey(key))
        }
    }
}

struct DynamicKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init(_ stringValue: String) { self.stringValue = stringValue }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { nil }
}

// MARK: - Snapshot

/// Materialized state used to bootstrap a brand-new device without replaying
/// every chunk.
public struct SyncSnapshot: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var format: String
    public var snapshotId: String
    public var createdAt: String
    public var deviceId: String
    public var cursor: SyncCursor
    public var games: [Game]
    public var sessions: [PlaySession]

    public init(
        schemaVersion: Int = SyncSnapshot.schemaVersion,
        format: String = SyncCrypto.format,
        snapshotId: String,
        createdAt: String,
        deviceId: String,
        cursor: SyncCursor,
        games: [Game],
        sessions: [PlaySession]
    ) {
        self.schemaVersion = schemaVersion
        self.format = format
        self.snapshotId = snapshotId
        self.createdAt = createdAt
        self.deviceId = deviceId
        self.cursor = cursor
        self.games = games
        self.sessions = sessions
    }

    public static let schemaVersion = 1

    public func encoded() throws -> Data {
        try VeyoraJSON.encoder(pretty: true).encode(self)
    }

    public static func decode(_ data: Data) throws -> SyncSnapshot {
        try VeyoraJSON.decoder().decode(SyncSnapshot.self, from: data)
    }

    public var maxCounter: UInt64 {
        var highest: UInt64 = 0
        for game in games {
            for stamp in game.fieldVersions.values { highest = max(highest, stamp.counter) }
        }
        for session in sessions {
            for stamp in session.fieldVersions.values { highest = max(highest, stamp.counter) }
        }
        for sequence in cursor.values { highest = max(highest, sequence) }
        return highest
    }
}

// MARK: - Paths

public enum FileSyncPaths {
    public static let manifest = "manifest.v1.enc"

    public static func chunk(deviceId: String, start: UInt64, end: UInt64) -> String {
        "changes/\(deviceId.lowercased())/\(pad(start))-\(pad(end)).json.enc"
    }

    public static func snapshot(id: String) -> String {
        "snapshots/\(id).json.enc"
    }

    public static func pad(_ value: UInt64) -> String {
        String(format: "%010llu", value)
    }

    public static func parseChunkPath(_ path: String) -> (deviceId: String, start: UInt64, end: UInt64)? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0] == "changes" else { return nil }
        guard parts[2].hasSuffix(".json.enc") else { return nil }
        let name = String(parts[2].dropLast(".json.enc".count))
        let bounds = name.split(separator: "-").map(String.init)
        guard bounds.count == 2, bounds[0].count == 10, bounds[1].count == 10,
              let start = UInt64(bounds[0]), let end = UInt64(bounds[1]),
              start > 0, end >= start
        else { return nil }
        return (parts[1].lowercased(), start, end)
    }
}
