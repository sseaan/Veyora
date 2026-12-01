import Foundation

/// Configuration of one file backend (S3 or WebDAV share the same envelope and
/// manifest semantics).
public struct FileSyncConfiguration: Sendable, Equatable {
    public var prefix: String
    public var passphrase: String
    /// Operations per immutable chunk (contract: 100–5000).
    public var chunkSize: Int
    /// New snapshot after this many chunks since the last one.
    public var snapshotInterval: Int
    public var snapshotRetention: Int

    public init(
        prefix: String,
        passphrase: String,
        chunkSize: Int = 500,
        snapshotInterval: Int = 20,
        snapshotRetention: Int = 3
    ) {
        self.prefix = Self.normalizePrefix(prefix)
        self.passphrase = passphrase
        self.chunkSize = min(max(chunkSize, 100), 5000)
        self.snapshotInterval = max(snapshotInterval, 1)
        self.snapshotRetention = max(snapshotRetention, 1)
    }

    public static func normalizePrefix(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("/") { text.removeFirst() }
        while text.hasSuffix("/") { text.removeLast() }
        while text.contains("//") {
            text = text.replacingOccurrences(of: "//", with: "/")
        }
        return text
    }
}

/// One decrypted change chunk.
public struct FileChangeBatch: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var deviceId: String
    public var operations: [ChangeOperation]

    public init(deviceId: String, operations: [ChangeOperation]) {
        self.schemaVersion = SyncSchema.version
        self.deviceId = deviceId
        self.operations = operations
    }

    public func encoded() throws -> Data {
        try VeyoraJSON.encoder().encode(self)
    }

    public static func decode(_ data: Data) throws -> FileChangeBatch {
        try VeyoraJSON.decoder().decode(FileChangeBatch.self, from: data)
    }
}

/// Snapshot bootstrap is only meaningful for file backends; the engine probes
/// for this protocol instead of hard-coding a backend.
public protocol SnapshotBootstrapping: Sendable {
    func latestSnapshot() async throws -> SyncSnapshot?
}

/// `SyncTransport` over an object store: encrypted chunks + a conditional
/// manifest, exactly as specified by `sync-v1-file-format.md`.
public final class FileSyncTransport: SyncTransport, SnapshotBootstrapping, @unchecked Sendable {
    public let store: any SyncObjectStore
    public let configuration: FileSyncConfiguration
    public let prefix: String

    private let snapshotProvider: (@Sendable () async throws -> SyncSnapshot)?
    private let clock: @Sendable () -> Date
    private let retryLimit: Int

    public init(
        store: any SyncObjectStore,
        configuration: FileSyncConfiguration,
        snapshotProvider: (@Sendable () async throws -> SyncSnapshot)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() },
        retryLimit: Int = 5
    ) {
        self.store = store
        self.configuration = configuration
        self.prefix = configuration.prefix
        self.snapshotProvider = snapshotProvider
        self.clock = clock
        self.retryLimit = max(1, retryLimit)
    }

    // MARK: - SyncTransport

    public func health() async throws -> HealthResponse {
        let manifest = try await readOrCreateManifest()
        return HealthResponse(
            status: "ok",
            schemaVersion: SyncSchema.version,
            serverTime: VeyoraJSON.parse(manifest.updatedAt)
        )
    }

    public func register(_ device: Device) async throws -> Device {
        _ = try await mutateManifest { manifest in
            manifest.upsert(device: device, now: self.clock())
        }
        return device
    }

    public func status() async throws -> StatusResponse {
        guard let (manifest, _) = try await readManifestRetrying() else {
            return StatusResponse(
                schemaVersion: SyncSchema.version,
                cursor: [:],
                operationCount: 0,
                tombstoneCount: 0,
                devices: [],
                serverTime: clock()
            )
        }
        return StatusResponse(
            schemaVersion: SyncSchema.version,
            cursor: manifest.cursor,
            operationCount: manifest.operationCount,
            tombstoneCount: try await tombstoneCount(from: manifest),
            devices: manifest.devices.map { entry in
                Device(
                    deviceId: entry.deviceId,
                    displayName: entry.displayName,
                    platform: entry.platform,
                    lastSeenAt: VeyoraJSON.parse(entry.lastSeenAt) ?? clock()
                )
            },
            serverTime: VeyoraJSON.parse(manifest.updatedAt)
        )
    }

    public func push(_ request: PushRequest) async throws -> PushResponse {
        let operations = request.operations.sorted { $0.sequence < $1.sequence }
        var manifest = try await readOrCreateManifest()
        let remoteCursor = manifest.cursor

        var pending: [ChangeOperation] = []
        var duplicates: [String] = []
        var rejected: [RejectedOperation] = []

        for operation in operations {
            guard operation.deviceId == request.deviceId else {
                rejected.append(
                    RejectedOperation(
                        opId: operation.opId,
                        code: "validation_failed",
                        message: "操作作者与推送设备不一致"
                    )
                )
                continue
            }
            if operation.sequence <= remoteCursor.sequence(for: operation.deviceId) {
                duplicates.append(operation.opId)
            } else {
                pending.append(operation)
            }
        }

        var accepted: [AcceptedOperation] = []
        var newChunks: [FileManifestChunk] = []

        for run in Self.contiguousRuns(pending) {
            for slice in Self.split(run, size: configuration.chunkSize) {
                guard let first = slice.first, let last = slice.last else { continue }
                let path = FileSyncPaths.chunk(deviceId: request.deviceId, start: first.sequence, end: last.sequence)
                let batch = FileChangeBatch(deviceId: request.deviceId, operations: slice)
                let plaintext: Data
                do {
                    plaintext = try batch.encoded()
                } catch {
                    throw TransportError.unexpected("无法编码变更块：\(error.localizedDescription)")
                }
                try await putImmutable(path: path, plaintext: plaintext)

                newChunks.append(
                    FileManifestChunk(
                        deviceId: request.deviceId.lowercased(),
                        start: first.sequence,
                        end: last.sequence,
                        path: path,
                        operationCount: slice.count,
                        maxSequence: last.sequence,
                        sha256: plaintext.sha256Hex
                    )
                )
                accepted.append(contentsOf: slice.map { AcceptedOperation(opId: $0.opId, sequence: $0.sequence) })
            }
        }

        let deviceIsNew = request.device.map { device in
            !manifest.devices.contains { $0.deviceId == device.deviceId.lowercased() }
        } ?? false
        if !newChunks.isEmpty || deviceIsNew {
            manifest = try await mutateManifest { manifest in
                if let device = request.device {
                    manifest.upsert(device: device, now: self.clock())
                }
                manifest.add(chunks: newChunks, now: self.clock())
            }
        }

        if let provider = snapshotProvider {
            manifest = await createSnapshotIfNeeded(manifest: manifest, provider: provider)
        }

        return PushResponse(
            accepted: accepted,
            duplicates: duplicates,
            rejected: rejected,
            cursor: manifest.cursor
        )
    }

    public func pull(_ request: PullRequest) async throws -> PullResponse {
        guard let (manifest, _) = try await readManifestRetrying() else {
            return PullResponse(
                operations: [],
                cursor: request.cursor,
                resume: "",
                hasMore: false,
                devices: []
            )
        }

        let limit = max(1, request.limit ?? 500)
        var cursor = request.cursor
        var operations: [ChangeOperation] = []

        let deviceIds = Set(manifest.chunks.map(\.deviceId)).sorted()
        outer: for deviceId in deviceIds {
            if deviceId == request.deviceId.lowercased() && !request.includeOwn { continue }
            for chunk in manifest.chunks(for: deviceId) {
                guard chunk.end > cursor.sequence(for: deviceId) else { continue }
                let batch = try await readChunk(chunk)
                for operation in batch.operations where operation.sequence > cursor.sequence(for: deviceId) {
                    operations.append(operation)
                    cursor.advance(deviceId: deviceId, sequence: operation.sequence)
                    if operations.count >= limit { break outer }
                }
                // Defensive: a chunk whose index claims a higher end than its
                // content would otherwise stall the cursor forever.
                if let last = batch.operations.last, chunk.end > cursor.sequence(for: deviceId) {
                    cursor.advance(deviceId: deviceId, sequence: last.sequence)
                }
            }
        }

        var hasMore = false
        for deviceId in deviceIds {
            if deviceId == request.deviceId.lowercased() && !request.includeOwn { continue }
            if manifest.chunks(for: deviceId).contains(where: { $0.end > cursor.sequence(for: deviceId) }) {
                hasMore = true
                break
            }
        }

        return PullResponse(
            operations: operations,
            cursor: cursor,
            resume: "",
            hasMore: hasMore,
            devices: manifest.devices.map { entry in
                Device(
                    deviceId: entry.deviceId,
                    displayName: entry.displayName,
                    platform: entry.platform,
                    lastSeenAt: VeyoraJSON.parse(entry.lastSeenAt) ?? clock()
                )
            }
        )
    }

    // MARK: - Snapshot bootstrap

    public func latestSnapshot() async throws -> SyncSnapshot? {
        guard let (manifest, _) = try await readManifestRetrying(),
              let index = manifest.latestSnapshot
        else { return nil }
        guard let object = try await store.read(index.path) else { return nil }
        do {
            let plaintext = try decrypt(object.data, path: index.path)
            guard plaintext.sha256Hex == index.sha256.lowercased() else {
                return nil
            }
            let snapshot = try SyncSnapshot.decode(plaintext)
            guard snapshot.schemaVersion == SyncSnapshot.schemaVersion else { return nil }
            return snapshot
        } catch {
            // A corrupted snapshot is not fatal: chunks still rebuild the state.
            return nil
        }
    }

    // MARK: - Manifest plumbing

    private func readOrCreateManifest() async throws -> FileManifest {
        if let (manifest, _) = try await readManifestRetrying() {
            return manifest
        }
        return try await mutateManifest { _ in }
    }

    /// Reads and verifies the manifest, retrying once on integrity errors
    /// (truncated uploads are rare but recoverable by re-downloading).
    private func readManifestRetrying() async throws -> (manifest: FileManifest, etag: String?)? {
        do {
            return try await readManifest()
        } catch let error as TransportError {
            guard case .integrity = error else { throw error }
            try? await Task.sleep(for: .milliseconds(150))
            return try await readManifest()
        }
    }

    private func readManifest() async throws -> (manifest: FileManifest, etag: String?)? {
        guard let object = try await store.read(FileSyncPaths.manifest) else { return nil }
        let plaintext = try decrypt(object.data, path: FileSyncPaths.manifest)
        let manifest: FileManifest
        do {
            manifest = try VeyoraJSON.decoder().decode(FileManifest.self, from: plaintext)
            try manifest.verify()
        } catch let error as FileManifestError {
            throw map(error)
        } catch {
            throw TransportError.integrity("manifest 无法解析：\(error.localizedDescription)")
        }
        guard manifest.prefix == prefix else {
            throw TransportError.invalidConfiguration("远端 manifest 的 prefix 与配置不一致")
        }
        return (manifest, object.etag)
    }

    /// Read → mutate → conditional write, retrying on concurrent updates. The
    /// read-back comparison protects servers that ignore conditional headers.
    private func mutateManifest(_ mutate: (inout FileManifest) throws -> Void) async throws -> FileManifest {
        var lastError: TransportError?
        for attempt in 0..<retryLimit {
            do {
                let existing = try await readManifest()
                var manifest = existing?.manifest ?? FileManifest.fresh(prefix: prefix, now: clock())
                try mutate(&manifest)
                manifest.revision = (existing?.manifest.revision ?? 0) + 1
                manifest.updatedAt = VeyoraJSON.format(clock())
                let data = try encrypt(try manifest.encodedObject(), path: FileSyncPaths.manifest)
                _ = try await store.write(
                    FileSyncPaths.manifest,
                    data: data,
                    condition: existing?.etag.map { WriteCondition.ifMatch($0) } ?? .ifAbsent
                )
                // Verify nobody overwrote us (conditional headers are advisory on
                // some WebDAV servers).
                if let written = try await store.read(FileSyncPaths.manifest) {
                    let current = try VeyoraJSON.decoder().decode(FileManifest.self, from: try decrypt(written.data, path: FileSyncPaths.manifest))
                    guard current.revision == manifest.revision else {
                        throw TransportError.preconditionFailed("manifest 被其他设备更新")
                    }
                }
                return manifest
            } catch let error as TransportError {
                switch error {
                case .preconditionFailed, .integrity:
                    lastError = error
                    try? await Task.sleep(for: .milliseconds(120 * (attempt + 1)))
                    continue
                default:
                    throw error
                }
            }
        }
        throw lastError ?? TransportError.preconditionFailed("manifest 连续冲突，已停止以避免覆盖")
    }

    // MARK: - Snapshot creation

    private func createSnapshotIfNeeded(
        manifest: FileManifest,
        provider: @Sendable () async throws -> SyncSnapshot
    ) async -> FileManifest {
        let latest = manifest.latestSnapshot
        let chunkCount = manifest.chunks.reduce(0) { partial, chunk in
            let upTo = latest?.upTo[chunk.deviceId] ?? 0
            return partial + (chunk.end > upTo ? 1 : 0)
        }
        guard latest == nil || chunkCount >= configuration.snapshotInterval else { return manifest }

        do {
            let snapshot = try await provider()
            let plaintext = try snapshot.encoded()
            let path = FileSyncPaths.snapshot(id: snapshot.snapshotId)
            try await putImmutable(path: path, plaintext: plaintext)
            let entry = FileManifestSnapshot(
                id: snapshot.snapshotId,
                path: path,
                upTo: manifest.cursor,
                createdAt: snapshot.createdAt,
                sha256: plaintext.sha256Hex
            )
            return try await mutateManifest { manifest in
                manifest.add(snapshot: entry, retention: self.configuration.snapshotRetention, now: self.clock())
            }
        } catch {
            // Snapshots are an optimisation; chunks remain authoritative.
            return manifest
        }
    }

    private func tombstoneCount(from manifest: FileManifest) async throws -> Int {
        guard let snapshot = try await latestSnapshot() else { return 0 }
        let games = snapshot.games.filter { $0.deletedAt != nil }.count
        let sessions = snapshot.sessions.filter { $0.deletedAt != nil }.count
        return games + sessions
    }

    // MARK: - Object helpers

    private func putImmutable(path: String, plaintext: Data) async throws {
        let data = try encrypt(plaintext, path: path)
        do {
            _ = try await store.write(path, data: data, condition: .ifAbsent)
        } catch let error as TransportError {
            guard case .preconditionFailed = error else { throw error }
            // The range is immutable; an existing object with the same path is
            // either our earlier attempt or a peer's identical write.
            if let existing = try await store.read(path) {
                do {
                    _ = try decrypt(existing.data, path: path)
                } catch {
                    throw TransportError.conflict("远端块无法解密，可能是另一组口令写入的数据：\(path)")
                }
            }
        }
        if let info = try await store.head(path), let size = info.size, size != data.count {
            throw TransportError.integrity("对象长度不符：\(path)")
        }
    }

    private func readChunk(_ chunk: FileManifestChunk) async throws -> FileChangeBatch {
        guard let object = try await store.read(chunk.path) else {
            throw TransportError.notFound("缺少变更块：\(chunk.path)")
        }
        let plaintext = try decrypt(object.data, path: chunk.path)
        guard plaintext.sha256Hex == chunk.sha256.lowercased() else {
            throw TransportError.integrity("变更块校验失败：\(chunk.path)")
        }
        do {
            let batch = try FileChangeBatch.decode(plaintext)
            guard batch.deviceId.lowercased() == chunk.deviceId else {
                throw TransportError.integrity("变更块设备不匹配：\(chunk.path)")
            }
            guard batch.operations.last?.sequence == chunk.end, batch.operations.first?.sequence == chunk.start else {
                throw TransportError.integrity("变更块与索引区间不一致：\(chunk.path)")
            }
            return batch
        } catch let error as TransportError {
            throw error
        } catch {
            throw TransportError.integrity("变更块无法解析：\(chunk.path)")
        }
    }

    private func encrypt(_ plaintext: Data, path: String) throws -> Data {
        do {
            return try SyncCrypto.encrypt(
                plaintext,
                passphrase: configuration.passphrase,
                prefix: prefix,
                path: path
            )
        } catch let error as SyncCryptoError {
            throw map(error)
        }
    }

    private func decrypt(_ data: Data, path: String) throws -> Data {
        do {
            return try SyncCrypto.decrypt(
                data,
                passphrase: configuration.passphrase,
                prefix: prefix,
                path: path
            )
        } catch let error as SyncCryptoError {
            throw map(error)
        }
    }

    private func map(_ error: SyncCryptoError) -> TransportError {
        switch error {
        case .decryptionFailed:
            return .decryptionFailed
        case .schemaUnsupported(let what):
            return .schemaUnsupported(what)
        case .invalid(let what):
            return .invalidConfiguration(what)
        }
    }

    private func map(_ error: FileManifestError) -> TransportError {
        switch error {
        case .schemaUnsupported(let what):
            return .schemaUnsupported(what)
        case .integrity(let what):
            return .integrity(what)
        }
    }

    // MARK: - Ranges

    static func contiguousRuns(_ operations: [ChangeOperation]) -> [[ChangeOperation]] {
        var runs: [[ChangeOperation]] = []
        var current: [ChangeOperation] = []
        for operation in operations {
            if let previous = current.last, operation.sequence != previous.sequence + 1 {
                runs.append(current)
                current = []
            }
            current.append(operation)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    static func split(_ operations: [ChangeOperation], size: Int) -> [[ChangeOperation]] {
        guard size > 0 else { return operations.isEmpty ? [] : [operations] }
        return stride(from: 0, to: operations.count, by: size).map {
            Array(operations[$0..<min($0 + size, operations.count)])
        }
    }
}
