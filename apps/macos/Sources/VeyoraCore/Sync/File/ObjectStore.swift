import Foundation

/// A decrypted-with-metadata object returned by an object store.
public struct StoredObject: Sendable, Equatable {
    public var data: Data
    public var etag: String?

    public init(data: Data, etag: String? = nil) {
        self.data = data
        self.etag = etag
    }
}

public struct ObjectInfo: Sendable, Equatable {
    public var etag: String?
    public var size: Int?

    public init(etag: String? = nil, size: Int? = nil) {
        self.etag = etag
        self.size = size
    }
}

/// Conditional write intent. A backend that cannot honor the condition must
/// fail with `precondition_failed` rather than silently overwrite.
public enum WriteCondition: Sendable, Equatable {
    case none
    case ifAbsent
    case ifMatch(String)
}

/// The only surface the file transport needs from S3 and WebDAV.
public protocol SyncObjectStore: Sendable {
    func head(_ path: String) async throws -> ObjectInfo?
    func read(_ path: String) async throws -> StoredObject?
    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> ObjectInfo
}

/// Deterministic in-memory backend for tests and previews.
public actor InMemoryObjectStore: SyncObjectStore {
    private var objects: [String: StoredObject] = [:]
    private var counter = 0
    public private(set) var writes = 0
    public private(set) var reads = 0
    public private(set) var failedWrites = 0

    /// Fails the next N writes with the given error, simulating an outage.
    public var failNextWrites: [(Int, TransportError)] = []

    public init(objects: [String: Data] = [:]) {
        for (path, data) in objects {
            counter += 1
            self.objects[path] = StoredObject(data: data, etag: "etag-\(counter)")
        }
    }

    public func head(_ path: String) async throws -> ObjectInfo? {
        guard let object = objects[path] else { return nil }
        return ObjectInfo(etag: object.etag, size: object.data.count)
    }

    public func read(_ path: String) async throws -> StoredObject? {
        reads += 1
        return objects[path]
    }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> ObjectInfo {
        if !failNextWrites.isEmpty {
            let (remaining, error) = failNextWrites[0]
            if remaining <= 1 {
                failNextWrites.removeFirst()
            } else {
                failNextWrites[0] = (remaining - 1, error)
            }
            failedWrites += 1
            throw error
        }
        let existing = objects[path]
        switch condition {
        case .none:
            break
        case .ifAbsent:
            if existing != nil {
                throw TransportError.preconditionFailed("对象已存在：\(path)")
            }
        case .ifMatch(let etag):
            guard let existing, existing.etag == etag else {
                throw TransportError.preconditionFailed("对象已被其他设备更新：\(path)")
            }
        }
        counter += 1
        let info = ObjectInfo(etag: "etag-\(counter)", size: data.count)
        objects[path] = StoredObject(data: data, etag: info.etag)
        writes += 1
        return info
    }

    // MARK: Test helpers

    /// Fails the next `count` writes, simulating an outage at any point.
    public func scheduleFailures(_ count: Int, _ error: TransportError) {
        failNextWrites.append((count, error))
    }

    public func allPaths() -> [String] {
        objects.keys.sorted()
    }

    public func object(at path: String) -> Data? {
        objects[path]?.data
    }

    public func remove(_ path: String) {
        objects.removeValue(forKey: path)
    }

    public func corrupt(_ path: String) {
        guard let object = objects[path], !object.data.isEmpty else { return }
        var data = object.data
        data[data.count - 1] ^= 0xFF
        objects[path] = StoredObject(data: data, etag: object.etag)
    }
}
