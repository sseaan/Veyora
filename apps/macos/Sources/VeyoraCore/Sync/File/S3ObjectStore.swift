import CryptoKit
import Foundation

/// S3 connection settings as the user enters them. The secret access key is not
/// part of this type: it lives in the platform secure storage.
public struct S3Configuration: Codable, Sendable, Equatable {
    /// Base endpoint, e.g. `https://s3.us-east-1.amazonaws.com` or `https://minio.local:9000`.
    public var endpoint: String
    public var bucket: String
    public var region: String
    /// Object key prefix inside the bucket.
    public var prefix: String
    public var accessKeyId: String
    /// `nil` chooses virtual-host style for AWS and path style otherwise.
    public var pathStyle: Bool?

    public init(
        endpoint: String,
        bucket: String,
        region: String = "us-east-1",
        prefix: String = "veyora-sync",
        accessKeyId: String,
        pathStyle: Bool? = nil
    ) {
        self.endpoint = endpoint
        self.bucket = bucket
        self.region = region
        self.prefix = prefix
        self.accessKeyId = accessKeyId
        self.pathStyle = pathStyle
    }

    public var normalizedPrefix: String { FileSyncConfiguration.normalizePrefix(prefix) }

    public func validated() throws -> S3Configuration {
        var copy = self
        copy.endpoint = try SyncEndpoint.normalize(endpoint).absoluteString
        copy.bucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.region = region.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.prefix = normalizedPrefix
        copy.accessKeyId = accessKeyId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !copy.bucket.isEmpty else {
            throw TransportError.invalidConfiguration("请填写 S3 bucket")
        }
        guard !copy.accessKeyId.isEmpty else {
            throw TransportError.invalidConfiguration("请填写 S3 Access Key ID")
        }
        if copy.region.isEmpty { copy.region = "us-east-1" }
        return copy
    }
}

/// AWS Signature Version 4 for the S3 subset we use: GET, HEAD, PUT, no query.
public struct S3Signer: Sendable {
    public let accessKeyId: String
    public let secretAccessKey: String
    public let region: String
    public let service: String

    public init(accessKeyId: String, secretAccessKey: String, region: String = "us-east-1", service: String = "s3") {
        self.accessKeyId = accessKeyId
        self.secretAccessKey = secretAccessKey
        self.region = region.isEmpty ? "us-east-1" : region
        self.service = service
    }

    /// Headers to attach to the request. `host` is set by URLSession.
    public func authorizationHeaders(
        method: String,
        url: URL,
        payloadHash: String,
        date: Date,
        extraHeaders: [String: String] = [:]
    ) -> [String: String] {
        let amzDate = Self.amzDateFormatter.string(from: date)
        let dateStamp = Self.dateStampFormatter.string(from: date)
        let host = Self.hostHeader(url)
        var headers = ["host": host, "x-amz-content-sha256": payloadHash, "x-amz-date": amzDate]
        for (key, value) in extraHeaders {
            headers[key.lowercased()] = value
        }
        let sortedKeys = headers.keys.sorted()
        let signedHeaders = sortedKeys.joined(separator: ";")
        let canonicalHeaders = sortedKeys.map { "\($0):\(headers[$0] ?? "")\n" }.joined()
        let canonicalRequest = [
            method,
            Self.canonicalURI(url),
            Self.canonicalQuery(url),
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")

        let scope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            scope,
            Data(canonicalRequest.utf8).sha256Hex,
        ].joined(separator: "\n")
        let key = Self.signingKey(
            secretAccessKey: secretAccessKey,
            dateStamp: dateStamp,
            region: region,
            service: service
        )
        let signature = Self.hexHMAC(key: key, message: stringToSign)
        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKeyId)/\(scope), "
            + "SignedHeaders=\(signedHeaders), Signature=\(signature)"
        return [
            "x-amz-date": amzDate,
            "x-amz-content-sha256": payloadHash,
            "Authorization": authorization,
        ]
    }

    // MARK: - Deterministic pieces (unit tested against the AWS vector)

    public static func signingKey(secretAccessKey: String, dateStamp: String, region: String, service: String) -> Data {
        let initial = Data(("AWS4" + secretAccessKey).utf8)
        var key = hmac(key: initial, message: dateStamp)
        key = hmac(key: key, message: region)
        key = hmac(key: key, message: service)
        return hmac(key: key, message: "aws4_request")
    }

    static func hmac(key: Data, message: String) -> Data {
        let symmetric = SymmetricKey(data: key)
        return Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: symmetric))
    }

    static func hexHMAC(key: Data, message: String) -> String {
        hmac(key: key, message: message).hexString
    }

    /// Sorted, URI-encoded query string (empty for our requests).
    public static func canonicalQuery(_ url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, !items.isEmpty
        else { return "" }
        let encoded = items.map { item -> (String, String) in
            (encodeItem(item.name), encodeItem(item.value ?? ""))
        }
        return encoded.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
    }

    /// The canonical URI is the URL's already-encoded path. Every object key
    /// this client writes is restricted to `[A-Za-z0-9._~/-]`, so there is
    /// nothing left to encode here.
    public static func canonicalURI(_ url: URL) -> String {
        let path = url.path(percentEncoded: true)
        return path.isEmpty ? "/" : path
    }

    static func encodeItem(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    public static func hostHeader(_ url: URL) -> String {
        guard let host = url.host else { return "" }
        let defaultPorts = ["http": 80, "https": 443]
        let scheme = url.scheme?.lowercased() ?? "https"
        if let port = url.port, defaultPorts[scheme] != port {
            return "\(host):\(port)"
        }
        return host
    }

    static let amzDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    static let dateStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()
}

/// S3-compatible object store: conditional writes, SigV4, bounded retries.
public struct S3ObjectStore: SyncObjectStore {
    public let configuration: S3Configuration
    private let signer: S3Signer
    private let session: URLSession
    private let clock: @Sendable () -> Date

    public init(
        configuration: S3Configuration,
        secretAccessKey: String,
        session: URLSession = S3ObjectStore.makeSession(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.signer = S3Signer(
            accessKeyId: configuration.accessKeyId,
            secretAccessKey: secretAccessKey,
            region: configuration.region
        )
        self.session = session
        self.clock = clock
    }

    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    // MARK: - SyncObjectStore

    public func head(_ path: String) async throws -> ObjectInfo? {
        let url = try objectURL(path)
        let response = try await send(method: "HEAD", url: url, body: Data(), condition: .none)
        if response.status == 404 { return nil }
        return ObjectInfo(etag: response.etag, size: response.contentLength)
    }

    public func read(_ path: String) async throws -> StoredObject? {
        let url = try objectURL(path)
        let response = try await send(method: "GET", url: url, body: Data(), condition: .none)
        if response.status == 404 { return nil }
        return StoredObject(data: response.data, etag: response.etag)
    }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> ObjectInfo {
        let url = try objectURL(path)
        let response = try await send(method: "PUT", url: url, body: data, condition: condition)
        if response.status == 412 {
            throw TransportError.preconditionFailed("S3 条件写入失败：\(path)")
        }
        return ObjectInfo(etag: response.etag, size: data.count)
    }

    // MARK: - URLs

    public func objectURL(_ path: String) throws -> URL {
        guard var components = URLComponents(string: configuration.endpoint) else {
            throw TransportError.invalidConfiguration("S3 endpoint 无效")
        }
        let key = [configuration.normalizedPrefix, path]
            .filter { !$0.isEmpty }
            .joined(separator: "/")
        let encodedKey = key.split(separator: "/", omittingEmptySubsequences: false)
            .map { S3Signer.encodeItem(String($0)) }
            .joined(separator: "/")

        let virtualHost = configuration.pathStyle.map { !$0 }
            ?? (components.host?.hasSuffix("amazonaws.com") ?? false)
        if virtualHost {
            guard let host = components.host else {
                throw TransportError.invalidConfiguration("S3 endpoint 缺少主机名")
            }
            components.host = "\(configuration.bucket).\(host)"
            components.percentEncodedPath = "/" + encodedKey
        } else {
            components.percentEncodedPath = "/" + configuration.bucket + "/" + encodedKey
        }
        guard let url = components.url else {
            throw TransportError.invalidConfiguration("S3 对象地址无效")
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
        body: Data,
        condition: WriteCondition
    ) async throws -> Response {
        var attempt = 0
        while true {
            attempt += 1
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            switch condition {
            case .none:
                break
            case .ifAbsent:
                request.setValue("*", forHTTPHeaderField: "If-None-Match")
            case .ifMatch(let etag):
                request.setValue(etag.hasPrefix("\"") ? etag : "\"\(etag)\"", forHTTPHeaderField: "If-Match")
            }
            if method == "PUT" {
                request.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
            }
            let payloadHash = body.isEmpty ? Data().sha256Hex : body.sha256Hex
            for (key, value) in signer.authorizationHeaders(
                method: method,
                url: url,
                payloadHash: payloadHash,
                date: clock()
            ) {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if method == "PUT" { request.httpBody = body }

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
            case 404:
                return Response(status: 404, data: data, etag: etag, contentLength: length)
            case 412:
                return Response(status: 412, data: data, etag: etag, contentLength: length)
            default:
                let message = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                throw TransportError.server(status: http.statusCode, code: "s3_error", message: message)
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
        let jitter = Int.random(in: 0...150)
        try await Task.sleep(for: .milliseconds(base + jitter))
    }
}
