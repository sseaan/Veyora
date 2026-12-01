import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Errors that only the encrypted file backends can produce. They are thrown as
/// `TransportError` cases so the sync engine and UI never branch on a backend.
public enum SyncCryptoError: Error, LocalizedError, Sendable, Equatable {
    case decryptionFailed
    case schemaUnsupported(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .decryptionFailed: return "同步口令错误或远端对象被篡改"
        case .schemaUnsupported(let what): return "远端数据的格式版本不受支持：\(what)"
        case .invalid(let what): return "加密参数无效：\(what)"
        }
    }
}

/// Cleartext header of a `sync-v1` encrypted object.
public struct SyncEnvelope: Sendable, Equatable {
    public var version: UInt8
    public var kdf: UInt8
    public var aead: UInt8
    public var iterations: UInt32
    public var salt: Data
    public var nonce: Data
}

/// Versioned envelope: PBKDF2-HMAC-SHA256 + AES-256-GCM.
///
/// Every object carries its own salt, nonce and iteration count, and the remote
/// path is bound as additional authenticated data so a chunk cannot be moved to
/// another path. The layout is defined in
/// `contracts/sync/sync-v1-file-format.md` §2 and mirrored by `internal/syncfile`.
public enum SyncCrypto {
    public static let formatVersion: UInt8 = 0x01
    public static let kdfPBKDF2SHA256: UInt8 = 0x01
    public static let aeadAES256GCM: UInt8 = 0x01

    public static let saltLength = 16
    public static let nonceLength = 12
    public static let tagLength = 16
    public static let headerLength = 20

    public static let defaultIterations: UInt32 = 600_000
    public static let minIterations: UInt32 = 10_000
    public static let maxIterations: UInt32 = 5_000_000

    public static let format = "sync-v1"

    // MARK: - Encryption

    public static func encrypt(
        _ plaintext: Data,
        passphrase: String,
        prefix: String,
        path: String
    ) throws -> Data {
        try encrypt(
            plaintext,
            passphrase: passphrase,
            aad: objectAAD(prefix: prefix, path: path),
            salt: try randomBytes(saltLength),
            nonce: try randomBytes(nonceLength),
            iterations: defaultIterations
        )
    }

    /// Deterministic variant used by tests and fixtures.
    public static func encrypt(
        _ plaintext: Data,
        passphrase: String,
        aad: String,
        salt: Data,
        nonce: Data,
        iterations: UInt32 = SyncCrypto.defaultIterations
    ) throws -> Data {
        guard salt.count == saltLength else {
            throw SyncCryptoError.invalid("salt must be \(saltLength) bytes")
        }
        guard nonce.count == nonceLength else {
            throw SyncCryptoError.invalid("nonce must be \(nonceLength) bytes")
        }
        guard iterations >= minIterations, iterations <= maxIterations else {
            throw SyncCryptoError.invalid("iterations out of range")
        }

        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.seal(
                plaintext,
                using: key,
                nonce: AES.GCM.Nonce(data: nonce),
                authenticating: Data(aad.utf8)
            )
        } catch {
            throw SyncCryptoError.invalid("AES-GCM 加密失败：\(error.localizedDescription)")
        }

        var header = Data()
        header.append(formatVersion)
        header.append(kdfPBKDF2SHA256)
        header.append(aeadAES256GCM)
        header.append(0)
        header.appendBigEndian(UInt32(saltLength))
        header.appendBigEndian(UInt32(nonceLength))
        header.appendBigEndian(UInt32(tagLength))
        header.appendBigEndian(iterations)

        var object = Data()
        object.append(header)
        object.append(salt)
        object.append(nonce)
        object.append(sealed.ciphertext)
        object.append(sealed.tag)
        return object
    }

    // MARK: - Decryption

    /// Parses and validates the cleartext header without touching the passphrase.
    public static func parse(_ object: Data) throws -> SyncEnvelope {
        guard object.count >= headerLength else {
            throw SyncCryptoError.decryptionFailed
        }
        let bytes = [UInt8](object)
        guard bytes[0] == formatVersion, bytes[1] == kdfPBKDF2SHA256, bytes[2] == aeadAES256GCM else {
            throw SyncCryptoError.schemaUnsupported(
                "version=\(bytes[0]) kdf=\(bytes[1]) aead=\(bytes[2])"
            )
        }
        guard bytes[3] == 0 else {
            throw SyncCryptoError.schemaUnsupported("reserved byte must be zero")
        }
        let saltLength = object.bigEndianUInt32(at: 4)
        let nonceLength = object.bigEndianUInt32(at: 8)
        let tagLength = object.bigEndianUInt32(at: 12)
        let iterations = object.bigEndianUInt32(at: 16)
        guard saltLength == UInt32(SyncCrypto.saltLength),
              nonceLength == UInt32(SyncCrypto.nonceLength),
              tagLength == UInt32(SyncCrypto.tagLength)
        else {
            throw SyncCryptoError.schemaUnsupported("unexpected salt/nonce/tag lengths")
        }
        guard iterations >= minIterations, iterations <= maxIterations else {
            throw SyncCryptoError.schemaUnsupported("iterations \(iterations) out of range")
        }
        let body = object.dropFirst(headerLength)
        guard body.count >= Int(saltLength + nonceLength + tagLength) else {
            throw SyncCryptoError.decryptionFailed
        }
        let bodyBytes = Data(body)
        return SyncEnvelope(
            version: formatVersion,
            kdf: kdfPBKDF2SHA256,
            aead: aeadAES256GCM,
            iterations: iterations,
            salt: bodyBytes.prefix(Int(saltLength)),
            nonce: bodyBytes.dropFirst(Int(saltLength)).prefix(Int(nonceLength))
        )
    }

    public static func decrypt(
        _ object: Data,
        passphrase: String,
        prefix: String,
        path: String
    ) throws -> Data {
        try decrypt(object, passphrase: passphrase, aad: objectAAD(prefix: prefix, path: path))
    }

    public static func decrypt(_ object: Data, passphrase: String, aad: String) throws -> Data {
        let envelope = try parse(object)
        let key = try deriveKey(passphrase: passphrase, salt: envelope.salt, iterations: envelope.iterations)
        let remaining = Data(object.dropFirst(headerLength + SyncCrypto.saltLength + SyncCrypto.nonceLength))
        guard remaining.count >= tagLength else {
            throw SyncCryptoError.decryptionFailed
        }
        let ciphertext = remaining.dropLast(tagLength)
        let tag = remaining.suffix(tagLength)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: envelope.nonce),
                ciphertext: ciphertext,
                tag: tag
            )
            return try AES.GCM.open(box, using: key, authenticating: Data(aad.utf8))
        } catch {
            throw SyncCryptoError.decryptionFailed
        }
    }

    // MARK: - Path AAD

    /// AAD = `<prefix>/<path>` with duplicate slashes collapsed.
    public static func objectAAD(prefix: String, path: String) -> String {
        let components = [prefix, path]
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { !$0.isEmpty }
        var joined = components.joined(separator: "/")
        while joined.contains("//") {
            joined = joined.replacingOccurrences(of: "//", with: "/")
        }
        return joined.isEmpty ? "/" : joined
    }

    // MARK: - Key derivation

    public static func deriveKey(passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        guard iterations >= minIterations, iterations <= maxIterations else {
            throw SyncCryptoError.invalid("iterations \(iterations) out of range")
        }
        let passphraseData = Data(passphrase.utf8)
        let cacheKey = [
            String(iterations),
            salt.hexString,
            SHA256.hash(data: passphraseData).hexString,
        ].joined(separator: "|")
        if let cached = DerivedKeyCache.shared.value(for: cacheKey) {
            return SymmetricKey(data: cached)
        }
        let derived = try pbkdf2(passphrase: passphraseData, salt: salt, iterations: iterations)
        DerivedKeyCache.shared.store(derived, for: cacheKey)
        return SymmetricKey(data: derived)
    }

    static func pbkdf2(passphrase: Data, salt: Data, iterations: UInt32) throws -> Data {
        var derived = Data(count: 32)
        let derivedCount = derived.count
        let status: Int32 = derived.withUnsafeMutableBytes { derivedBuffer in
            salt.withUnsafeBytes { saltBuffer in
                passphrase.withUnsafeBytes { passphraseBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passphraseBuffer.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passphrase.count,
                        saltBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        derivedBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        derivedCount
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw SyncCryptoError.invalid("PBKDF2 失败（\(status)）")
        }
        return derived
    }

    static func randomBytes(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw SyncCryptoError.invalid("安全随机数生成失败")
        }
        return data
    }
}

// MARK: - Helpers

/// Bounded in-memory key cache. PBKDF2 at 600k iterations costs ~0.3 s, and a
/// pull touches dozens of objects; the cache makes that one-time per salt.
/// Nothing is ever written to disk.
final class DerivedKeyCache: @unchecked Sendable {
    static let shared = DerivedKeyCache(limit: 64)

    private let lock = NSLock()
    private let limit: Int
    private var values: [String: Data] = [:]

    init(limit: Int) {
        self.limit = limit
    }

    func value(for key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func store(_ key: Data, for cacheKey: String) {
        lock.lock()
        defer { lock.unlock() }
        if values.count >= limit { values.removeAll(keepingCapacity: true) }
        values[cacheKey] = key
    }
}

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var data = Data(capacity: hexString.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    func bigEndianUInt32(at offset: Int) -> UInt32 {
        let start = index(startIndex, offsetBy: offset)
        var value: UInt32 = 0
        for index in start..<self.index(start, offsetBy: 4) {
            value = (value << 8) | UInt32(self[index])
        }
        return value
    }

    var sha256Hex: String {
        SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}

extension Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
