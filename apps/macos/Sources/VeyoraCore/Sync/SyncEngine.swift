import Foundation
import SwiftUI

/// Drives push/pull against whichever transport is configured.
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

    @Published public private(set) var phase: Phase = .disabled
    @Published public private(set) var lastSyncAt: Date?
    @Published public private(set) var lastError: String?
    @Published public private(set) var pendingCount = 0
    @Published public private(set) var rejectedCount = 0
    @Published public private(set) var unresolvedConflicts = 0

    /// Called after a pull changed local data, so the UI can reload.
    public var onRemoteChanges: (() -> Void)?
    /// Called whenever counts or phase change.
    public var onStateChange: (() -> Void)?

    private let store: VeyoraStore
    private let credentials: CredentialStore
    private var transport: SyncTransport?
    private var syncTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?

    public init(store: VeyoraStore, credentials: CredentialStore, transport: SyncTransport? = nil) {
        self.store = store
        self.credentials = credentials
        self.lastSyncAt = store.lastSyncAt
        self.lastError = store.lastSyncError
        if let transport {
            // Injected transports are used by tests and by the S3/WebDAV
            // adapters added in a later phase.
            self.transport = transport
            self.phase = .idle
        } else {
            configureFromStoredSettings()
        }
        refreshCounts()
    }

    /// Rebuilds the transport from saved settings + Keychain, if present.
    public func configureFromStoredSettings() {
        guard let rawURL = store.serverURL,
              let token = credentials.read(CredentialKeys.goServerToken),
              let url = try? Self.normalizeURL(rawURL)
        else {
            transport = nil
            phase = .disabled
            return
        }
        transport = HTTPTransport(baseURL: url, token: token)
        if phase == .disabled { phase = .idle }
    }

    /// Validates a server + token, registers this device and runs a first sync.
    public func connect(serverURL: String, token: String) async throws {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw TransportError.invalidConfiguration("请填写同步令牌")
        }
        let url = try Self.normalizeURL(serverURL)
        let candidate = HTTPTransport(baseURL: url, token: trimmedToken)
        _ = try await candidate.health()
        _ = try await candidate.register(store.device)

        try credentials.save(trimmedToken, for: CredentialKeys.goServerToken)
        try store.setSetting("sync.serverURL", url.absoluteString)
        store.isDeviceRegistered = true
        transport = candidate
        lastError = nil
        phase = .idle
        refreshCounts()
        await syncNow()
    }

    public func disconnect() throws {
        debounceTask?.cancel()
        syncTask?.cancel()
        credentials.delete(CredentialKeys.goServerToken)
        try store.setSetting("sync.serverURL", nil)
        try store.setSetting("sync.resume", nil)
        store.isDeviceRegistered = false
        transport = nil
        phase = .disabled
        lastError = nil
        refreshCounts()
    }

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
            try await pushPending(transport: transport)
            appliedRemoteChanges = try await pullAll(transport: transport)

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

    public var isConfigured: Bool { transport != nil }

    // MARK: - URL handling

    static func normalizeURL(_ raw: String) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw TransportError.invalidConfiguration("请填写同步服务地址")
        }
        if !text.contains("://") {
            // The self-hosted server defaults to plain HTTP on loopback; remote
            // hosts must be HTTPS (validated below).
            let isLocal = text.hasPrefix("localhost") || text.hasPrefix("127.") || text.hasPrefix("[::1]")
            text = (isLocal ? "http://" : "https://") + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil
        else {
            throw TransportError.invalidConfiguration("同步服务地址格式不正确")
        }
        // Plain HTTP is only acceptable for a loopback / LAN development server.
        if scheme == "http", let host = url.host,
           host != "localhost", host != "127.0.0.1", host != "::1",
           !host.hasPrefix("192.168."), !host.hasPrefix("10."), !host.hasPrefix("172.") {
            throw TransportError.invalidConfiguration("远程地址必须使用 HTTPS")
        }
        return url
    }
}
