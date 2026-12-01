import Foundation
import SwiftUI

/// Drives push/pull against whichever backend is configured (Go service, S3 or
/// WebDAV).
///
/// Everything is local-first: `syncNow` only moves operations in and out of the
/// local database. A failure records a message and leaves the library fully
/// editable; the next attempt resumes from the stored cursor.
@MainActor
public final class SyncEngine: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case disabled
        case idle
        case syncing
        case offline
        case failed(String)

        public var isBusy: Bool { self == .syncing }
    }

    /// What the user must know before moving to another backend.
    public struct BackendSwitchPlan: Sendable, Equatable {
        public var from: SyncBackendKind?
        public var to: SyncBackendKind
        public var pendingUploads: Int
        public var appliedOperations: Int
        public var lastSyncAt: Date?
        public var localGames: Int
        public var warnings: [String]

        public var requiresConfirmation: Bool {
            from != nil && from != to
        }
    }

    @Published public private(set) var phase: Phase = .disabled
    @Published public private(set) var backend: SyncBackendKind?
    @Published public private(set) var lastSyncAt: Date?
    @Published public private(set) var lastError: String?
    @Published public private(set) var pendingCount = 0
    @Published public private(set) var rejectedCount = 0
    @Published public private(set) var unresolvedConflicts = 0

    /// Called after a pull changed local data, so the UI can reload.
    public var onRemoteChanges: (() -> Void)?
    /// Called whenever counts or phase change.
    public var onStateChange: (() -> Void)?

    /// Injection point for tests: replace transport creation without a network.
    public var transportFactory: ((BackendConfiguration, BackendSecrets) throws -> SyncTransport)?

    private let store: VeyoraStore
    private let credentials: CredentialStore
    private var transport: SyncTransport?
    private var configuration: BackendConfiguration
    private var syncTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?

    public init(store: VeyoraStore, credentials: CredentialStore, transport: SyncTransport? = nil) {
        self.store = store
        self.credentials = credentials
        self.configuration = store.loadBackendConfiguration()
        self.lastSyncAt = store.lastSyncAt
        self.lastError = store.lastSyncError
        if let transport {
            // Injected transports are used by tests.
            self.transport = transport
            self.backend = configuration.kind
            self.phase = .idle
        } else {
            configureFromStoredSettings()
        }
        refreshCounts()
    }

    // MARK: - Configuration

    public var isConfigured: Bool { transport != nil }

    public var currentConfiguration: BackendConfiguration { configuration }

    public var currentSecrets: BackendSecrets { BackendSecrets.read(from: credentials) }

    /// Rebuilds the transport from saved settings + secure storage, if present.
    public func configureFromStoredSettings() {
        guard let kind = store.configuredBackend else {
            transport = nil
            backend = nil
            phase = .disabled
            return
        }
        var configuration = store.loadBackendConfiguration()
        configuration.kind = kind
        let secrets = BackendSecrets.read(from: credentials)
        do {
            transport = try makeTransport(configuration: configuration, secrets: secrets)
            self.configuration = configuration
            self.backend = kind
            if phase == .disabled { phase = .idle }
        } catch {
            transport = nil
            backend = kind
            lastError = error.localizedDescription
            phase = .failed(error.localizedDescription)
        }
    }

    /// Validates the Go service + token, registers this device and syncs once.
    public func connect(serverURL: String, token: String) async throws {
        var configuration = store.loadBackendConfiguration()
        configuration.kind = .selfHosted
        configuration.goServerURL = serverURL
        var secrets = BackendSecrets.read(from: credentials)
        secrets.goToken = token
        try await connect(configuration: configuration, secrets: secrets, confirmedBackendSwitch: true)
    }

    /// Connects any backend. Switching away from a different, already configured
    /// backend requires `confirmedBackendSwitch` so data is never moved silently.
    public func connect(
        configuration input: BackendConfiguration,
        secrets: BackendSecrets,
        confirmedBackendSwitch: Bool = false
    ) async throws {
        if let active = backend, active != input.kind, !confirmedBackendSwitch {
            throw TransportError.validation("切换同步后端需要先确认")
        }

        // Merge over the persisted configuration so connecting one backend
        // never erases the others' saved form values.
        var candidate = store.loadBackendConfiguration()
        candidate.kind = input.kind
        switch input.kind {
        case .selfHosted: candidate.goServerURL = input.goServerURL
        case .s3: candidate.s3 = input.s3
        case .webdav: candidate.webdav = input.webdav
        }
        if candidate.kind == .selfHosted {
            candidate.goServerURL = try SyncEndpoint.normalize(candidate.goServerURL).absoluteString
        }
        let trimmedSecrets = secrets.trimmed()
        if candidate.kind.requiresPassphrase {
            try SyncTransportFactory.validate(passphrase: trimmedSecrets.passphrase)
        }

        let transport = try makeTransport(configuration: candidate, secrets: trimmedSecrets)
        _ = try await transport.health()
        _ = try await transport.register(store.device)

        // Persist only after the backend accepted us: a failed connect must not
        // leave the app pointing at a backend that was never validated.
        try trimmedSecrets.save(to: credentials)
        try store.saveBackendConfiguration(candidate)
        let previous = store.setting(SyncSettingsKeySnapshot.previousBackend)
        if previous != candidate.kind.rawValue {
            try store.resetSyncStateForBackendSwitch()
            try store.setSetting(SyncSettingsKeySnapshot.previousBackend, candidate.kind.rawValue)
        }

        self.configuration = candidate
        self.transport = transport
        self.backend = candidate.kind
        store.isDeviceRegistered = true
        lastError = nil
        phase = .idle
        refreshCounts()
        await syncNow()
    }

    public func disconnect() throws {
        debounceTask?.cancel()
        syncTask?.cancel()
        try BackendSecrets().save(to: credentials, clearing: true)
        try store.markSyncDisconnected()
        transport = nil
        backend = nil
        phase = .disabled
        lastError = nil
        refreshCounts()
    }

    /// What switching to `kind` would do, for the confirmation sheet.
    public func switchPlan(to kind: SyncBackendKind) -> BackendSwitchPlan {
        let pending = (try? store.pendingOperationCount()) ?? 0
        let applied = (try? store.appliedOperationCount()) ?? 0
        let active = backend
        var warnings: [String] = []
        if pending > 0 {
            warnings.append("\(pending) 条本地操作将上传到新的后端")
        }
        if kind.requiresPassphrase {
            warnings.append("S3 / WebDAV 使用客户端加密：口令丢失后远端数据无法恢复")
        }
        if active != nil, active != kind {
            warnings.append("新后端已有的数据会被拉取并与本地库合并，本地数据不会被删除")
        }
        return BackendSwitchPlan(
            from: active,
            to: kind,
            pendingUploads: pending,
            appliedOperations: applied,
            lastSyncAt: lastSyncAt,
            localGames: (try? store.games().count) ?? 0,
            warnings: warnings
        )
    }

    // MARK: - Sync scheduling

    /// Schedules a sync after local writes settle. Safe to call on every edit.
    public func requestSync(debounce: Duration = .seconds(2)) {
        guard transport != nil else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// Runs a full push/pull cycle. Concurrent calls collapse into one.
    public func syncNow() async {
        guard let transport else {
            phase = .disabled
            return
        }
        guard syncTask == nil else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performSync(transport: transport)
        }
        syncTask = task
        await task.value
        syncTask = nil
    }

    private func performSync(transport: SyncTransport) async {
        phase = .syncing
        var appliedRemoteChanges = false
        do {
            if !store.isDeviceRegistered {
                _ = try await transport.register(store.device)
                store.isDeviceRegistered = true
            }
            appliedRemoteChanges = try await bootstrapSnapshotIfEmpty(transport: transport)
            try await pushPending(transport: transport)
            if try await pullAll(transport: transport) { appliedRemoteChanges = true }

            try store.recordSyncSuccess()
            lastSyncAt = store.lastSyncAt
            lastError = nil
            phase = .idle
        } catch let error as TransportError {
            lastError = error.localizedDescription
            try? store.recordSyncFailure(error.localizedDescription)
            phase = error.isOffline ? .offline : .failed(error.localizedDescription)
        } catch {
            lastError = error.localizedDescription
            try? store.recordSyncFailure(error.localizedDescription)
            phase = .failed(error.localizedDescription)
        }
        refreshCounts()
        if appliedRemoteChanges {
            onRemoteChanges?()
        } else {
            onStateChange?()
        }
    }

    /// A brand-new install on a file backend can jump straight to the latest
    /// snapshot instead of replaying every chunk. Never runs when local data
    /// exists, so a snapshot can never overwrite offline edits.
    private func bootstrapSnapshotIfEmpty(transport: SyncTransport) async throws -> Bool {
        guard let bootstrapping = transport as? SnapshotBootstrapping else { return false }
        guard (try? store.isEmptyForBootstrap()) == true else { return false }
        guard let snapshot = try await bootstrapping.latestSnapshot() else { return false }
        try store.importSnapshot(snapshot)
        return true
    }

    // MARK: - Push

    private func pushPending(transport: SyncTransport) async throws {
        let pageSize = 200
        while true {
            let operations = try store.pendingOperations(limit: pageSize)
            guard !operations.isEmpty else { return }

            let response = try await transport.push(
                PushRequest(deviceId: store.device.deviceId, operations: operations, device: store.device)
            )

            var rejections: [String: String] = [:]
            for rejected in response.rejected {
                rejections[rejected.opId] = "\(rejected.code): \(rejected.message)"
            }
            let handled = response.accepted.map(\.opId) + response.duplicates + response.rejected.map(\.opId)
            guard !handled.isEmpty else { return }
            try store.markUploaded(opIds: handled, rejections: rejections)
            if operations.count < pageSize { return }
        }
    }

    // MARK: - Pull

    /// Returns true when at least one operation changed local state.
    @discardableResult
    private func pullAll(transport: SyncTransport) async throws -> Bool {
        var cursor = store.cursor
        var resume = store.resumeToken
        var changed = false

        for _ in 0..<1000 {
            let response = try await transport.pull(
                PullRequest(deviceId: store.device.deviceId, cursor: cursor, resume: resume, limit: 500)
            )
            if !response.operations.isEmpty {
                let applied = try store.applyRemote(response.operations)
                if applied > 0 { changed = true }
            }
            cursor = cursor.merged(with: response.cursor)
            try store.setCursor(cursor)
            resume = response.resume
            store.resumeToken = resume
            if !response.hasMore { break }
        }
        return changed
    }

    // MARK: - Counts

    public func refreshCounts() {
        pendingCount = (try? store.pendingOperationCount()) ?? 0
        rejectedCount = (try? store.rejectedOperationCount()) ?? 0
        unresolvedConflicts = (try? store.conflicts(unresolvedOnly: true).count) ?? 0
        if lastSyncAt == nil { lastSyncAt = store.lastSyncAt }
        onStateChange?()
    }

    // MARK: - Transport creation

    private func makeTransport(configuration: BackendConfiguration, secrets: BackendSecrets) throws -> SyncTransport {
        if let transportFactory {
            return try transportFactory(configuration, secrets)
        }
        return try SyncTransportFactory.make(
            configuration: configuration,
            secrets: secrets,
            snapshotProvider: snapshotProvider()
        )
    }

    private func snapshotProvider() -> @Sendable () async throws -> SyncSnapshot {
        { [weak self] in
            guard let self else {
                throw TransportError.unexpected("同步引擎已释放")
            }
            return try await self.makeSnapshot()
        }
    }

    private func makeSnapshot() throws -> SyncSnapshot {
        let local = try store.localSnapshot()
        return SyncSnapshot(
            snapshotId: UUID().uuidString.lowercased(),
            createdAt: VeyoraJSON.format(Date()),
            deviceId: store.device.deviceId,
            cursor: local.cursor,
            games: local.games,
            sessions: local.sessions
        )
    }

    // MARK: - URL handling

    static func normalizeURL(_ raw: String) throws -> URL {
        try SyncEndpoint.normalize(raw)
    }
}

private enum SyncSettingsKeySnapshot {
    static let previousBackend = "sync.previousBackend"
}
