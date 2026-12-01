import XCTest
@testable import VeyoraCore

final class FileManifestTests: XCTestCase {
    private struct Vectors: Decodable {
        let manifestChecksum: String
        let manifestPath: String
    }

    private func fixtureManifest() throws -> FileManifest {
        try Fixtures.decode(FileManifest.self, "file-sync/manifest.json")
    }

    func testFixtureManifestVerifiesWithSharedChecksum() throws {
        let manifest = try fixtureManifest()
        XCTAssertNoThrow(try manifest.verify())
        let vectors = try Fixtures.decode(Vectors.self, "file-sync/vectors.json")
        XCTAssertEqual(manifest.checksum, vectors.manifestChecksum)
        XCTAssertEqual(vectors.manifestPath, FileSyncPaths.manifest)
        XCTAssertEqual(manifest.cursor["11111111-1111-4111-8111-111111111111"], 3)
        XCTAssertEqual(manifest.operationCount, 3)
        XCTAssertEqual(manifest.devices.count, 2)
        XCTAssertEqual(manifest.latestSnapshot?.upTo["22222222-2222-4222-8222-222222222222"], 1)
    }

    func testTamperedManifestFailsIntegrity() throws {
        let tampered = try Fixtures.decode(FileManifest.self, "file-sync/manifest.tampered.json")
        XCTAssertThrowsError(try tampered.verify()) { error in
            guard case .integrity = (error as? FileManifestError) else {
                return XCTFail("expected integrity failure, got \(error)")
            }
        }
    }

    func testCanonicalObjectRoundTripsAndKeepsUnknownFields() throws {
        var manifest = try fixtureManifest()
        manifest.extra["futureIndex"] = .object([
            "devices": .array([.string("11111111-1111-4111-8111-111111111111")]),
            "revision": .number(9),
        ])
        try manifest.seal()
        let encoded = try manifest.encodedObject()
        let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(text.hasPrefix("{\"checksum\":\""), "canonical keys are sorted: \(text.prefix(40))")
        XCTAssertTrue(text.contains("\"futureIndex\":{\"devices\":[\"11111111-1111-4111-8111-111111111111\"],\"revision\":9}"))
        // Escaping rules: raw UTF-8, no HTML escaping, no escaped slashes.
        XCTAssertTrue(text.contains("\"displayName\":\"Pixel <&> \\\"/\\\" 🎮\""))

        let decoded = try VeyoraJSON.decoder().decode(FileManifest.self, from: encoded)
        XCTAssertEqual(decoded.extra, manifest.extra)
        XCTAssertEqual(decoded.checksum, manifest.checksum)
        XCTAssertNoThrow(try decoded.verify())
    }

    func testFreshManifestSealsAndVerifies() throws {
        let now = try XCTUnwrap(VeyoraJSON.parse("2026-02-01T09:00:00Z"))
        var manifest = FileManifest.fresh(prefix: "veyora-sync", now: now)
        manifest.upsert(
            device: Device(deviceId: "11111111-1111-4111-8111-111111111111", displayName: "Mac & <mini>", platform: "macos"),
            now: now
        )
        try manifest.seal()
        XCTAssertNoThrow(try manifest.verify())
        XCTAssertEqual(try manifest.computeChecksum(), manifest.checksum)
    }

    func testSnapshotFixtureDecodesWithTombstones() throws {
        let snapshot = try Fixtures.decode(SyncSnapshot.self, "file-sync/snapshot.json")
        XCTAssertEqual(snapshot.schemaVersion, 1)
        XCTAssertEqual(snapshot.cursor["11111111-1111-4111-8111-111111111111"], 3)
        XCTAssertEqual(snapshot.games.count, 1)
        XCTAssertEqual(snapshot.sessions.count, 2)
        XCTAssertEqual(snapshot.sessions.filter { $0.deletedAt != nil }.count, 1)
        XCTAssertEqual(snapshot.games.first?.fieldVersions["status"]?.counter, 2)
        XCTAssertEqual(snapshot.maxCounter, 4)

        // Re-encoding and decoding must be stable for the wire format.
        let data = try snapshot.encoded()
        let reopened = try SyncSnapshot.decode(data)
        XCTAssertEqual(reopened, snapshot)
    }

    func testCanonicalStringEscaping() {
        XCTAssertEqual(SyncCanonicalValue.string("a/b").serialized, "\"a/b\"")
        XCTAssertEqual(SyncCanonicalValue.string("a<b&c>").serialized, "\"a<b&c>\"")
        XCTAssertEqual(SyncCanonicalValue.string("q\"b\\s").serialized, "\"q\\\"b\\\\s\"")
        XCTAssertEqual(SyncCanonicalValue.string("line\nbreak").serialized, "\"line\\nbreak\"")
        XCTAssertEqual(SyncCanonicalValue.string("\u{01}").serialized, "\"\\u0001\"")
        XCTAssertEqual(SyncCanonicalValue.string("世界🎮").serialized, "\"世界🎮\"")
        XCTAssertEqual(
            SyncCanonicalValue.object(["b": .integer(1), "a": .string("x")]).serialized,
            "{\"a\":\"x\",\"b\":1}"
        )
    }
}
