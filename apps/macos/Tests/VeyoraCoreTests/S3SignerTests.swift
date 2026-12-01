import XCTest
@testable import VeyoraCore

final class S3SignerTests: XCTestCase {
    /// AWS S3 SigV4 example: `GET /test.txt` with a `Range` header, as published
    /// in the S3 API documentation. Pins canonicalization, the signed-header
    /// set and the derived key against an independent implementation.
    func testAWSS3SignatureV4Example() throws {
        let signer = S3Signer(
            accessKeyId: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            region: "us-east-1",
            service: "s3"
        )
        let date = try XCTUnwrap(VeyoraJSON.parse("2013-05-24T00:00:00Z"))
        let url = try XCTUnwrap(URL(string: "https://examplebucket.s3.amazonaws.com/test.txt"))
        let emptyHash = Data().sha256Hex

        let headers = signer.authorizationHeaders(
            method: "GET",
            url: url,
            payloadHash: emptyHash,
            date: date,
            extraHeaders: ["range": "bytes=0-9"]
        )
        XCTAssertEqual(headers["x-amz-date"], "20130524T000000Z")
        XCTAssertEqual(headers["x-amz-content-sha256"], emptyHash)
        let authorization = try XCTUnwrap(headers["Authorization"])
        XCTAssertEqual(
            authorization,
            "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, "
                + "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
                + "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
        )
    }

    func testSigningKeyMatchesPublishedVector() {
        let key = S3Signer.signingKey(
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            dateStamp: "20150830",
            region: "us-east-1",
            service: "service"
        )
        XCTAssertEqual(key.hexString, "938127b5336810ddb6a5d6af445fcac9e371f9ed418ed386b022aed82901be75")
    }

    func testCanonicalQueryIsSortedAndEncoded() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/b?z=1&a=2&a=1&sp=hello%20world"))
        XCTAssertEqual(
            S3Signer.canonicalQuery(url),
            "a=1&a=2&sp=hello%20world&z=1"
        )
        XCTAssertEqual(S3Signer.canonicalQuery(try XCTUnwrap(URL(string: "https://example.com/b"))), "")
    }

    func testHostHeaderOmitsDefaultPorts() throws {
        XCTAssertEqual(S3Signer.hostHeader(try XCTUnwrap(URL(string: "https://example.com/x"))), "example.com")
        XCTAssertEqual(S3Signer.hostHeader(try XCTUnwrap(URL(string: "https://example.com:8443/x"))), "example.com:8443")
        XCTAssertEqual(S3Signer.hostHeader(try XCTUnwrap(URL(string: "http://example.com:80/x"))), "example.com")
    }

    func testObjectURLStyleSelection() throws {
        let aws = S3Configuration(
            endpoint: "https://s3.us-east-1.amazonaws.com",
            bucket: "veyora-bucket",
            region: "us-east-1",
            prefix: "veyora-sync",
            accessKeyId: "AKIA"
        )
        let awsStore = S3ObjectStore(configuration: aws, secretAccessKey: "secret")
        XCTAssertEqual(
            try awsStore.objectURL(FileSyncPaths.manifest).absoluteString,
            "https://veyora-bucket.s3.us-east-1.amazonaws.com/veyora-sync/manifest.v1.enc"
        )

        let minio = S3Configuration(
            endpoint: "https://minio.local:9000",
            bucket: "veyora",
            prefix: "/veyora-sync/",
            accessKeyId: "minio"
        )
        let minioStore = S3ObjectStore(configuration: minio, secretAccessKey: "secret")
        XCTAssertEqual(
            try minioStore.objectURL("changes/a/0000000001-0000000002.json.enc").absoluteString,
            "https://minio.local:9000/veyora/veyora-sync/changes/a/0000000001-0000000002.json.enc"
        )

        var forced = minio
        forced.pathStyle = false
        let virtual = S3ObjectStore(configuration: forced, secretAccessKey: "secret")
        XCTAssertEqual(
            try virtual.objectURL(FileSyncPaths.manifest).absoluteString,
            "https://veyora.minio.local:9000/veyora-sync/manifest.v1.enc"
        )
    }

    func testConfigurationValidation() {
        var configuration = S3Configuration(
            endpoint: "https://minio.local:9000",
            bucket: "  ",
            accessKeyId: "key"
        )
        XCTAssertThrowsError(try configuration.validated())

        configuration.bucket = "veyora"
        configuration.prefix = "/prefix//nested/"
        let validated = try? configuration.validated()
        XCTAssertEqual(validated?.prefix, "prefix/nested")
        XCTAssertEqual(validated?.region, "us-east-1")
    }

    func testWebDAVObjectURLJoinsPrefixOnce() throws {
        let configuration = WebDAVConfiguration(
            baseURL: "https://dav.example.com/remote.php/dav/files/me/Veyora/",
            prefix: "/veyora-sync/",
            username: "me"
        )
        let store = WebDAVObjectStore(configuration: configuration, password: "secret")
        XCTAssertEqual(
            try store.objectURL(FileSyncPaths.manifest).absoluteString,
            "https://dav.example.com/remote.php/dav/files/me/Veyora/veyora-sync/manifest.v1.enc"
        )
    }
}
