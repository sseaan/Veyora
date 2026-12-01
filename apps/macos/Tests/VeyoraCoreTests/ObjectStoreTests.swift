import XCTest
@testable import VeyoraCore

/// Intercepts URLSession traffic so the WebDAV/S3 adapters can be tested for the
/// exact headers and status-code mapping without a server.
final class StubURLProtocol: URLProtocol {
    struct Stub {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data = Data()
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> Stub)?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    static func reset(_ handler: @escaping (URLRequest) -> Stub) {
        requests = []
        Self.handler = handler
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let stub = handler(request)
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: stub.status,
                  httpVersion: "HTTP/1.1",
                  headerFields: stub.headers
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !stub.body.isEmpty {
            client?.urlProtocol(self, didLoad: stub.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class WebDAVStoreTests: XCTestCase {
    private func makeStore() -> WebDAVObjectStore {
        WebDAVObjectStore(
            configuration: WebDAVConfiguration(
                baseURL: "https://dav.example.com/veyora",
                prefix: "veyora-sync",
                username: "sean"
            ),
            password: "app-password",
            session: StubURLProtocol.makeSession()
        )
    }

    func testConditionalPutSendsRequestedHeaders() async throws {
        StubURLProtocol.reset { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "*")
            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
            XCTAssertTrue(authorization.hasPrefix("Basic "))
            XCTAssertEqual(
                Data(base64Encoded: String(authorization.dropFirst("Basic ".count)))
                    .map { String(decoding: $0, as: UTF8.self) },
                "sean:app-password"
            )
            return StubURLProtocol.Stub(status: 201, headers: ["ETag": "\"abc\""])
        }

        let info = try await makeStore().write("manifest.v1.enc", data: Data("x".utf8), condition: .ifAbsent)
        XCTAssertEqual(info.etag, "\"abc\"")
        XCTAssertEqual(info.size, 1)
    }

    func testIfMatchSendsQuotedEtag() async throws {
        StubURLProtocol.reset { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"rev-7\"")
            return StubURLProtocol.Stub(status: 201)
        }
        _ = try await makeStore().write("manifest.v1.enc", data: Data(), condition: .ifMatch("rev-7"))
    }

    func testPreconditionFailureIsReported() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 412) }
        do {
            _ = try await makeStore().write("manifest.v1.enc", data: Data(), condition: .ifMatch("old"))
            XCTFail("expected precondition failure")
        } catch let error as TransportError {
            guard case .preconditionFailed = error else {
                return XCTFail("expected preconditionFailed, got \(error)")
            }
        }
    }

    func testUnauthorizedIsReported() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 401) }
        do {
            _ = try await makeStore().read("manifest.v1.enc")
            XCTFail("expected unauthorized")
        } catch let error as TransportError {
            XCTAssertEqual(error, .unauthorized)
        }
    }

    func testMissingObjectReadsAsNil() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 404) }
        let object = try await makeStore().read("manifest.v1.enc")
        XCTAssertNil(object)
    }

    func testHeadFallsBackToGetWhenServerRejectsIt() async throws {
        StubURLProtocol.reset { request in
            if request.httpMethod == "HEAD" {
                return StubURLProtocol.Stub(status: 405)
            }
            return StubURLProtocol.Stub(status: 200, headers: ["ETag": "e1"], body: Data("hello".utf8))
        }
        let info = try await makeStore().head("manifest.v1.enc")
        XCTAssertEqual(info?.size, 5)
        XCTAssertEqual(info?.etag, "e1")
    }

    func testServerErrorIsRetriedOnceAndThenSucceeds() async throws {
        nonisolated(unsafe) var attempts = 0
        StubURLProtocol.reset { _ in
            attempts += 1
            return attempts == 1
                ? StubURLProtocol.Stub(status: 503)
                : StubURLProtocol.Stub(status: 201, headers: ["ETag": "ok"])
        }
        let info = try await makeStore().write("manifest.v1.enc", data: Data("x".utf8), condition: .ifAbsent)
        XCTAssertEqual(info.etag, "ok")
        XCTAssertEqual(attempts, 2)
    }

    func testObjectURLIncludesBaseAndPrefix() throws {
        let store = makeStore()
        XCTAssertEqual(
            try store.objectURL(FileSyncPaths.manifest).absoluteString,
            "https://dav.example.com/veyora/veyora-sync/manifest.v1.enc"
        )
    }
}

final class S3StoreTests: XCTestCase {
    private func makeStore() throws -> S3ObjectStore {
        S3ObjectStore(
            configuration: try S3Configuration(
                endpoint: "https://minio.local:9000",
                bucket: "veyora",
                prefix: "veyora-sync",
                accessKeyId: "AKIAIOSFODNN7EXAMPLE",
                pathStyle: true
            ).validated(),
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            session: StubURLProtocol.makeSession(),
            clock: { VeyoraJSON.parse("2026-02-01T09:00:00Z") ?? Date() }
        )
    }

    func testPutSignsRequestAndSendsCondition() async throws {
        StubURLProtocol.reset { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "*")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-amz-date"), "20260201T090000Z")
            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
            XCTAssertTrue(
                authorization.hasPrefix(
                    "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20260201/us-east-1/s3/aws4_request, "
                        + "SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature="
                ),
                authorization
            )
            return StubURLProtocol.Stub(status: 200, headers: ["ETag": "\"etag-1\""])
        }
        let info = try await makeStore().write("manifest.v1.enc", data: Data("{}".utf8), condition: .ifAbsent)
        XCTAssertEqual(info.etag, "\"etag-1\"")
    }

    func testMissingObjectIsNil() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 404) }
        let object = try await makeStore().read("manifest.v1.enc")
        XCTAssertNil(object)
    }

    func testPreconditionIsReported() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 412) }
        do {
            _ = try await makeStore().write("manifest.v1.enc", data: Data(), condition: .ifMatch("etag"))
            XCTFail("expected precondition failure")
        } catch let error as TransportError {
            guard case .preconditionFailed = error else {
                return XCTFail("expected preconditionFailed, got \(error)")
            }
        }
    }

    func testBadCredentialsMapToUnauthorized() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 403) }
        do {
            _ = try await makeStore().read("manifest.v1.enc")
            XCTFail("expected unauthorized")
        } catch let error as TransportError {
            XCTAssertEqual(error, .unauthorized)
        }
    }
}
