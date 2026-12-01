import Foundation

/// Transport-independent failures. Clients switch on the code, never on the
/// human-readable message.
public enum TransportError: Error, LocalizedError, Sendable, Equatable {
    case invalidConfiguration(String)
    case unauthorized
    case forbidden(String)
    case notFound(String)
    case validation(String)
    case conflict(String)
    /// Wrong sync passphrase, wrong AAD or tampered ciphertext.
    case decryptionFailed
    /// Plaintext did not match the recorded SHA-256, or a manifest checksum failed.
    case integrity(String)
    /// Remote data was written by a newer client.
    case schemaUnsupported(String)
    /// Conditional write lost a race. Retried internally before surfacing.
    case preconditionFailed(String)
    case rateLimited
    case offline
    case server(status: Int, code: String, message: String)
    case decoding(String)
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let message): return "配置无效：\(message)"
        case .unauthorized: return "同步令牌无效或已被撤销"
        case .forbidden(let message): return "服务器拒绝访问：\(message)"
        case .notFound(let message): return "服务器上找不到资源：\(message)"
        case .validation(let message): return "服务器拒绝了数据：\(message)"
        case .conflict(let message): return "同步冲突：\(message)"
        case .decryptionFailed: return "同步口令错误或远端数据被篡改，已保留本地数据"
        case .integrity(let message): return "远端数据校验失败：\(message)"
        case .schemaUnsupported(let message): return "远端数据版本高于当前客户端：\(message)"
        case .preconditionFailed(let message): return "多个设备同时写入，同步已中止：\(message)"
        case .rateLimited: return "请求过于频繁，请稍后重试"
        case .offline: return "网络不可用，已保留本地数据"
        case .server(_, _, let message): return "同步服务错误：\(message)"
        case .decoding(let message): return "响应解析失败：\(message)"
        case .unexpected(let message): return "同步失败：\(message)"
        }
    }

    public var isOffline: Bool {
        if case .offline = self { return true }
        return false
    }

    public var isRetryable: Bool {
        switch self {
        case .offline, .rateLimited, .server, .integrity, .preconditionFailed: return true
        default: return false
        }
    }
}

/// The logical interface every backend implements. HTTP, S3 and WebDAV all
/// satisfy the same operations so the sync engine never branches on a backend.
public protocol SyncTransport: Sendable {
    func health() async throws -> HealthResponse
    func register(_ device: Device) async throws -> Device
    func push(_ request: PushRequest) async throws -> PushResponse
    func pull(_ request: PullRequest) async throws -> PullResponse
    func status() async throws -> StatusResponse
}

/// JSON over HTTP against the self-hosted Go service.
public struct HTTPTransport: SyncTransport {
    public let baseURL: URL
    public let token: String
    private let session: URLSession

    public init(baseURL: URL, token: String, session: URLSession = HTTPTransport.makeSession()) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        configuration.httpAdditionalHeaders = ["Accept": "application/json"]
        return URLSession(configuration: configuration)
    }

    public func health() async throws -> HealthResponse {
        try await send(path: "/v1/health", method: "GET", body: Optional<EmptyBody>.none, authenticated: false)
    }

    public func register(_ device: Device) async throws -> Device {
        struct Body: Encodable {
            let deviceId: String
            let displayName: String
            let platform: String
        }
        let body = Body(deviceId: device.deviceId, displayName: device.displayName, platform: device.platform)
        return try await send(path: "/v1/devices/register", method: "POST", body: body)
    }

    public func push(_ request: PushRequest) async throws -> PushResponse {
        try await send(path: "/v1/sync/push", method: "POST", body: request)
    }

    public func pull(_ request: PullRequest) async throws -> PullResponse {
        try await send(path: "/v1/sync/pull", method: "POST", body: request)
    }

    public func status() async throws -> StatusResponse {
        try await send(path: "/v1/sync/status", method: "GET", body: Optional<EmptyBody>.none)
    }

    // MARK: - Request plumbing

    private struct EmptyBody: Encodable {}

    private struct ServerError: Decodable {
        let code: String
        let message: String
    }

    private func send<Response: Decodable, Body: Encodable>(
        path: String,
        method: String,
        body: Body?,
        authenticated: Bool = true
    ) async throws -> Response {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw TransportError.invalidConfiguration("服务器地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            do {
                request.httpBody = try VeyoraJSON.encoder().encode(body)
            } catch {
                throw TransportError.invalidConfiguration("无法编码请求：\(error.localizedDescription)")
            }
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
                 .cannotFindHost, .timedOut, .dnsLookupFailed, .secureConnectionFailed:
                throw TransportError.offline
            default:
                throw TransportError.unexpected(error.localizedDescription)
            }
        }

        guard let http = response as? HTTPURLResponse else {
            throw TransportError.unexpected("缺少 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let serverError = try? VeyoraJSON.decoder().decode(ServerError.self, from: data)
            let message = serverError?.message ?? String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            switch http.statusCode {
            case 401: throw TransportError.unauthorized
            case 403: throw TransportError.forbidden(message)
            case 404: throw TransportError.notFound(message)
            case 409: throw TransportError.conflict(message)
            case 413, 422: throw TransportError.validation(message)
            case 429: throw TransportError.rateLimited
            case 400: throw TransportError.validation(message)
            default: throw TransportError.server(status: http.statusCode, code: serverError?.code ?? "http_error", message: message)
            }
        }
        do {
            return try VeyoraJSON.decoder().decode(Response.self, from: data)
        } catch {
            throw TransportError.decoding(error.localizedDescription)
        }
    }
}
