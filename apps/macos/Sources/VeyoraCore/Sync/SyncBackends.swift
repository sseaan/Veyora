import Foundation

/// The three interchangeable sync backends from the contract.
public enum SyncBackendKind: String, Codable, CaseIterable, Hashable, Sendable {
    case selfHosted = "go"
    case s3
    case webdav

    public var label: String {
        switch self {
        case .selfHosted: return "自部署服务"
        case .s3: return "S3 兼容存储"
        case .webdav: return "WebDAV"
        }
    }

    public var detail: String {
        switch self {
        case .selfHosted: return "Go 服务 + SQLite，令牌认证，依赖 HTTPS"
        case .s3: return "对象存储 + 客户端加密（口令不上传）"
        case .webdav: return "任意 WebDAV 目录 + 客户端加密（口令不上传）"
        }
    }

    public var requiresPassphrase: Bool { self != .selfHosted }
}

/// Everything needed to build a transport, minus secrets.
public struct BackendConfiguration: Codable, Sendable, Equatable {
    public var kind: SyncBackendKind
    public var goServerURL: String
    public var s3: S3Configuration
    public var webdav: WebDAVConfiguration

    public init(
        kind: SyncBackendKind,
        goServerURL: String = "",
        s3: S3Configuration = S3Configuration(endpoint: "", bucket: "", accessKeyId: ""),
        webdav: WebDAVConfiguration = WebDAVConfiguration(baseURL: "", username: "")
    ) {
        self.kind = kind
        self.goServerURL = goServerURL
        self.s3 = s3
        self.webdav = webdav
    }

    public var prefix: String {
        switch kind {
        case .selfHosted: return ""
        case .s3: return s3.normalizedPrefix
        case .webdav: return webdav.normalizedPrefix
        }
    }
}

/// Secrets for the configured backend. Never persisted by this type.
public struct BackendSecrets: Sendable, Equatable {
    public var goToken: String
    public var s3SecretAccessKey: String
    public var webdavPassword: String
    public var passphrase: String

    public init(
        goToken: String = "",
        s3SecretAccessKey: String = "",
        webdavPassword: String = "",
        passphrase: String = ""
    ) {
        self.goToken = goToken
        self.s3SecretAccessKey = s3SecretAccessKey
        self.webdavPassword = webdavPassword
        self.passphrase = passphrase
    }

    public func trimmed() -> BackendSecrets {
        BackendSecrets(
            goToken: goToken.trimmingCharacters(in: .whitespacesAndNewlines),
            s3SecretAccessKey: s3SecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines),
            webdavPassword: webdavPassword,
            passphrase: passphrase
        )
    }

    public static func read(from credentials: CredentialStore) -> BackendSecrets {
        BackendSecrets(
            goToken: credentials.read(CredentialKeys.goServerToken) ?? "",
            s3SecretAccessKey: credentials.read(CredentialKeys.s3Secret) ?? "",
            webdavPassword: credentials.read(CredentialKeys.webdavPassword) ?? "",
            passphrase: credentials.read(CredentialKeys.passphrase) ?? ""
        )
    }

    /// Writes every non-empty secret. Empty values leave the stored secret
    /// untouched so a form that hides an existing secret cannot erase it.
    public func save(to credentials: CredentialStore, clearing: Bool = false) throws {
        if clearing {
            credentials.delete(CredentialKeys.goServerToken)
            credentials.delete(CredentialKeys.s3Secret)
            credentials.delete(CredentialKeys.webdavPassword)
            credentials.delete(CredentialKeys.passphrase)
            return
        }
        let trimmed = self.trimmed()
        if !trimmed.goToken.isEmpty { try credentials.save(trimmed.goToken, for: CredentialKeys.goServerToken) }
        if !trimmed.s3SecretAccessKey.isEmpty { try credentials.save(trimmed.s3SecretAccessKey, for: CredentialKeys.s3Secret) }
        if !trimmed.webdavPassword.isEmpty { try credentials.save(trimmed.webdavPassword, for: CredentialKeys.webdavPassword) }
        if !trimmed.passphrase.isEmpty { try credentials.save(trimmed.passphrase, for: CredentialKeys.passphrase) }
    }
}

// MARK: - Persistence

public extension VeyoraStore {
    enum SyncSettingKey {
        public static let backend = "sync.backend"
        public static let s3 = "sync.s3.config"
        public static let webdav = "sync.webdav.config"
        public static let serverURL = "sync.serverURL"
        public static let switchedAt = "sync.backendSwitchedAt"
    }

    /// The configured backend, or nil when sync was never set up / was disconnected.
    var configuredBackend: SyncBackendKind? {
        guard isSyncBackendConfigured else { return nil }
        guard let raw = setting(SyncSettingKey.backend) else { return .selfHosted }
        return SyncBackendKind(rawValue: raw) ?? .selfHosted
    }

    /// `sync.backend` is set when connected; legacy phase-3 databases only have
    /// a server URL and are treated as connected Go backends.
    var isSyncBackendConfigured: Bool {
        if setting("sync.backendConfigured") == "0" { return false }
        if setting(SyncSettingKey.backend) != nil { return true }
        return serverURL?.isEmpty == false
    }

    func loadBackendConfiguration() -> BackendConfiguration {
        var configuration = BackendConfiguration(kind: configuredBackend ?? .selfHosted)
        configuration.goServerURL = serverURL ?? ""
        if let raw = setting(SyncSettingKey.s3), let data = raw.data(using: .utf8),
           let decoded = try? VeyoraJSON.decoder().decode(S3Configuration.self, from: data) {
            configuration.s3 = decoded
        }
        if let raw = setting(SyncSettingKey.webdav), let data = raw.data(using: .utf8),
           let decoded = try? VeyoraJSON.decoder().decode(WebDAVConfiguration.self, from: data) {
            configuration.webdav = decoded
        }
        return configuration
    }

    /// Stores every backend's form values so switching back does not require
    /// retyping them. Only `sync.backend` decides which one is active.
    func saveBackendConfiguration(_ configuration: BackendConfiguration) throws {
        try setSetting(SyncSettingKey.backend, configuration.kind.rawValue)
        try setSetting("sync.backendConfigured", "1")
        try setSetting(
            SyncSettingKey.serverURL,
            configuration.goServerURL.isEmpty ? nil : configuration.goServerURL
        )
        try setSetting(
            SyncSettingKey.s3,
            String(data: try VeyoraJSON.encoder().encode(configuration.s3), encoding: .utf8)
        )
        try setSetting(
            SyncSettingKey.webdav,
            String(data: try VeyoraJSON.encoder().encode(configuration.webdav), encoding: .utf8)
        )
    }

    func markSyncDisconnected() throws {
        try setSetting("sync.backendConfigured", "0")
        try setSetting(SyncSettingKey.backend, nil)
        try setSetting(SyncSettingKey.serverURL, nil)
        try setSetting("sync.resume", nil)
        isDeviceRegistered = false
    }

    /// Clears the applied-stream position for a new backend but keeps the local
    /// library and outbox intact.
    func resetSyncStateForBackendSwitch(at date: Date = Date()) throws {
        try database.transaction {
            try setCursor([:])
            try setSetting("sync.resume", nil)
            try setSetting(SyncSettingKey.switchedAt, VeyoraJSON.format(date))
            isDeviceRegistered = false
        }
    }
}

// MARK: - Transport factory

public enum SyncTransportFactory {
    /// Builds the transport for a backend configuration. Throws
    /// `invalidConfiguration` with a user-facing message when something is missing.
    public static func make(
        configuration: BackendConfiguration,
        secrets: BackendSecrets,
        snapshotProvider: (@Sendable () async throws -> SyncSnapshot)? = nil,
        session: URLSession? = nil
    ) throws -> SyncTransport {
        let secrets = secrets.trimmed()
        switch configuration.kind {
        case .selfHosted:
            guard !configuration.goServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TransportError.invalidConfiguration("请填写同步服务地址")
            }
            guard !secrets.goToken.isEmpty else {
                throw TransportError.invalidConfiguration("请填写同步令牌")
            }
            let url = try SyncEndpoint.normalize(configuration.goServerURL)
            return HTTPTransport(baseURL: url, token: secrets.goToken)

        case .s3:
            let s3 = try configuration.s3.validated()
            guard !secrets.s3SecretAccessKey.isEmpty else {
                throw TransportError.invalidConfiguration("请填写 S3 Secret Access Key")
            }
            try validate(passphrase: secrets.passphrase)
            let store = S3ObjectStore(
                configuration: s3,
                secretAccessKey: secrets.s3SecretAccessKey,
                session: session ?? S3ObjectStore.makeSession()
            )
            return FileSyncTransport(
                store: store,
                configuration: FileSyncConfiguration(prefix: s3.normalizedPrefix, passphrase: secrets.passphrase),
                snapshotProvider: snapshotProvider
            )

        case .webdav:
            let webdav = try configuration.webdav.validated()
            guard !secrets.webdavPassword.isEmpty else {
                throw TransportError.invalidConfiguration("请填写 WebDAV 密码或应用密码")
            }
            try validate(passphrase: secrets.passphrase)
            let store = WebDAVObjectStore(
                configuration: webdav,
                password: secrets.webdavPassword,
                session: session ?? WebDAVObjectStore.makeSession()
            )
            return FileSyncTransport(
                store: store,
                configuration: FileSyncConfiguration(prefix: webdav.normalizedPrefix, passphrase: secrets.passphrase),
                snapshotProvider: snapshotProvider
            )
        }
    }

    public static func validate(passphrase: String) throws {
        guard passphrase.count >= 8 else {
            throw TransportError.invalidConfiguration("同步口令至少 8 个字符，且无法找回")
        }
    }
}
