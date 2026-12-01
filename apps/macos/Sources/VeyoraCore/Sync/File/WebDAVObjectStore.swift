import Foundation

/// WebDAV connection settings. The password (or app password) lives in the
/// platform secure storage, never in this type.
public struct WebDAVConfiguration: Codable, Sendable, Equatable {
    /// Collection that contains the sync prefix, e.g.
    /// `https://dav.example.com/remote.php/dav/files/sean/Veyora`.
    public var baseURL: String
    /// Directory created inside `baseURL`.
    public var prefix: String
    public var username: String

    public init(baseURL: String, prefix: String = "veyora-sync", username: String) {
        self.baseURL = baseURL
        self.prefix = prefix
        self.username = username
    }

    public var normalizedPrefix: String { FileSyncConfiguration.normalizePrefix(prefix) }

    public func validated() throws -> WebDAVConfiguration {
        var copy = self
        copy.baseURL = try SyncEndpoint.normalize(baseURL).absoluteString
        copy.prefix = normalizedPrefix
        copy.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !copy.username.isEmpty else {
            throw TransportError.invalidConfiguration("请填写 WebDAV 用户名")
        }
        return copy
    }
}

/// WebDAV object store: Basic auth, conditional PUT, ETag-aware reads.
///
/// Servers that ignore `If-Match`/`If-None-Match` are still safe: the manifest
/// write is read back and compared by revision in `FileSyncTransport`.
public struct WebDAVObjectStore: SyncObjectStore {
    public let configuration: WebDAVConfiguration
    private let password: String
    private let session: URLSession
    private let clock: @Sendable () -> Date

    public init(
        configuration: WebDAVConfiguration,
        password: String,
        session: URLSession = WebDAVObjectStore.makeSession(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.password = password
        self.session = session
        self.clock = clock
    }

    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    // MARK: - SyncObjectStore

    public func head(_ path: String) async throws -> ObjectInfo? {
        let url = try objectURL(path)
        let response = try await send(method: "HEAD", url: url, body: nil, condition: .none)
        switch response.status {
        case 404: return nil
        case 405, 501:
            // Some minimal WebDAV servers refuse HEAD; GET is a safe fallback.
            let fallback = try await send(method: "GET", url: url, body: nil, condition: .none)
            if fallback.status == 404 { return nil }
            return ObjectInfo(etag: fallback.etag, size: fallback.data.count)
        default:
            return ObjectInfo(etag: response.etag, size: response.contentLength ?? response.data.count)
        }
    }

    public func read(_ path: String) async throws -> StoredObject? {
        let url = try objectURL(path)
        let response = try await send(method: "GET", url: url, body: nil, condition: .none)
        guard response.status != 404 else { return nil }
        return StoredObject(data: response.data, etag: response.etag)
    }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> ObjectInfo {
        let url = try objectURL(path)
        do {
            let response = try await send(method: "PUT", url: url, body: data, condition: condition)
            if response.status == 412 {
                throw TransportError.preconditionFailed("WebDAV 条件写入失败：\(path)")
            }
            return ObjectInfo(etag: response.etag, size: data.count)
        } catch let error as TransportError {
            guard case .server(let status, _, _) = error, status == 400 || status == 501 else { throw error }
            // The server rejects conditional headers. `.ifAbsent` still has a
            // safe fallback; conditional manifest writes are guarded by the
            // transport's read-back revision check.
            switch condition {
            case .none:
                let response = try await send(method: "PUT", url: url, body: data, condition: .none)
                return ObjectInfo(etag: response.etag, size: data.count)
            case .ifAbsent:
                if try await head(path) != nil {
                    throw TransportError.preconditionFailed("对象已存在：\(path)")
                }
                let response = try await send(method: "PUT", url: url, body: data, condition: .none)
                return ObjectInfo(etag: response.etag, size: data.count)
            case .ifMatch:
                throw TransportError.preconditionFailed("服务器不支持条件写入：\(path)")
            }
        }
    }

    // MARK: - URLs

    public func objectURL(_ path: String) throws -> URL {
        guard var components = URLComponents(string: configuration.baseURL) else {
            throw TransportError.invalidConfiguration("WebDAV 地址无效")
        }
        let key = [configuration.normalizedPrefix, path]
            .filter { !$0.isEmpty }
            .joined(separator: "/")
        let encoded = key.split(separator: "/", omittingEmptySubsequences: false)
            .map { S3Signer.encodeItem(String($0)) }
            .joined(separator: "/")
        var basePath = components.percentEncodedPath
        while basePath.hasSuffix("/") { basePath.removeLast() }
        components.percentEncodedPath = basePath + "/" + encoded
        guard let url = components.url else {
            throw TransportError.invalidConfiguration("WebDAV 对象地址无效")
        }
        return url
    }

    // MARK: - HTTP

    private struct Response {
        var status: Int
        var data: Data
        var etag: String?
        var contentLength: Int?
    }

    private func send(
        method: String,
        url: URL,
        body: Data?,
        condition: WriteCondition
    ) async throws -> Response {
        var attempt = 0
        while true {
            attempt += 1
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue("Veyora/1.0", forHTTPHeaderField: "User-Agent")
            request.setValue("Basic " + Data("\(configuration.username):\(password)".utf8).base64EncodedString(),
                             forHTTPHeaderField: "Authorization")
            switch condition {
            case .none:
                break
            case .ifAbsent:
                request.setValue("*", forHTTPHeaderField: "If-None-Match")
            case .ifMatch(let etag):
                request.setValue(etag.hasPrefix("\"") ? etag : "\"\(etag)\"", forHTTPHeaderField: "If-Match")
            }
            if let body {
                request.httpBody = body
                request.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
            }

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError {
                if Self.isRetryable(error) && attempt < 3 {
                    try await Self.backoff(attempt)
                    continue
                }
                throw Self.map(error)
            }
            guard let http = response as? HTTPURLResponse else {
                throw TransportError.unexpected("缺少 HTTP 响应")
            }
            let etag = http.value(forHTTPHeaderField: "ETag")
            let length = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init)
            if (http.statusCode == 429 || http.statusCode >= 500) && attempt < 3 {
                try await Self.backoff(attempt)
                continue
            }
            switch http.statusCode {
            case 200, 201, 204, 206:
                return Response(status: http.statusCode, data: data, etag: etag, contentLength: length)
            case 401, 403:
                throw TransportError.unauthorized
            case 404, 405:
                // 405 is returned to `head`, which retries with GET.
                return Response(status: http.statusCode, data: data, etag: etag, contentLength: length)
            case 412:
                return Response(status: 412, data: data, etag: etag, contentLength: length)
            case 400, 501:
                throw TransportError.server(
                    status: http.statusCode,
                    code: "conditional_unsupported",
                    message: String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                )
            default:
                throw TransportError.server(
                    status: http.statusCode,
                    code: "webdav_error",
                    message: String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                )
            }
        }
    }

    private static func isRetryable(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
             .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    private static func map(_ error: URLError) -> TransportError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .timedOut, .dnsLookupFailed, .secureConnectionFailed:
            return .offline
        default:
            return .unexpected(error.localizedDescription)
        }
    }

    private static func backoff(_ attempt: Int) async throws {
        let base = 400 * Int(pow(3.0, Double(attempt - 1)))
        try await Task.sleep(for: .milliseconds(base + Int.random(in: 0...150)))
    }
}
