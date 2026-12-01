import Foundation
import Security

/// Storage for secrets. API keys, sync tokens and WebDAV passwords never touch
/// the SQLite database or the sync stream.
public protocol CredentialStore: AnyObject {
    func save(_ value: String, for key: String) throws
    func read(_ key: String) -> String?
    func delete(_ key: String)
}

public enum KeychainError: Error, LocalizedError, Sendable {
    case status(OSStatus, String)

    public var errorDescription: String? {
        switch self {
        case .status(let status, let context): return "钥匙串错误 \(status)：\(context)"
        }
    }
}

/// Generic-password Keychain storage, scoped to this app's service name.
public final class KeychainCredentialStore: CredentialStore {
    private let service: String

    public init(service: String = "dev.veyora.app") {
        self.service = service
    }

    public func save(_ value: String, for key: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw KeychainError.status(errSecParam, "无法编码凭据")
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.status(status, "保存 \(key) 失败")
        }
    }

    public func read(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Deterministic store used by tests and by previews.
public final class InMemoryCredentialStore: CredentialStore {
    private var values: [String: String]

    public init(values: [String: String] = [:]) {
        self.values = values
    }

    public func save(_ value: String, for key: String) throws {
        values[key] = value
    }

    public func read(_ key: String) -> String? { values[key] }

    public func delete(_ key: String) { values.removeValue(forKey: key) }
}

public enum CredentialKeys {
    public static let goServerToken = "sync.go.token"
    public static let steamAPIKey = "steam.apiKey"
    /// Optional artwork provider key. Device-local like every other secret.
    public static let steamGridDBAPIKey = "steamgriddb.apiKey"
    public static let s3Secret = "sync.s3.secret"
    public static let webdavPassword = "sync.webdav.password"
    /// Sync passphrase for S3/WebDAV. Device-local by design: it is never part
    /// of the synchronized data, so a new device must type it again.
    public static let passphrase = "sync.passphrase"
}
