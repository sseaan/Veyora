import XCTest
@testable import VeyoraCore

/// Opt-in integration test against a real `veyora-server`.
///
///     VEYORA_TEST_SERVER_URL=http://127.0.0.1:18788 \
///     VEYORA_TEST_SERVER_TOKEN=vey_… \
///     swift test --filter LiveServerTests
///
/// It is skipped in normal runs so the suite has no external dependencies.
final class LiveServerTests: XCTestCase {
    func testRealServerRoundTrip() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["VEYORA_TEST_SERVER_URL"],
              let token = environment["VEYORA_TEST_SERVER_TOKEN"],
              let url = URL(string: rawURL)
        else {
            throw XCTSkip("set VEYORA_TEST_SERVER_URL and VEYORA_TEST_SERVER_TOKEN to run")
        }

        let transport = HTTPTransport(baseURL: url, token: token)
        let health = try await transport.health()
        XCTAssertEqual(health.status, "ok")
        XCTAssertEqual(health.schemaVersion, SyncSchema.version)

        let device = Device(
            deviceId: UUID().uuidString.lowercased(),
            displayName: "Swift Live Test",
            platform: SyncSchema.platformMacOS
        )
        let registered = try await transport.register(device)
        XCTAssertEqual(registered.deviceId, device.deviceId)

        let gameID = UUID().uuidString.lowercased()
        let stamp = VersionStamp(deviceId: device.deviceId, counter: 1)
        let operation = ChangeOperation(
            deviceId: device.deviceId,
            sequence: 1,
            entityType: .game,
            entityId: gameID,
            operation: .create,
            payload: [
                "title": .string("Hades"),
                "source": .string("local"),
                "status": .string("playing"),
                "platformNames": .array([.string("Steam")]),
                "tags": .array([.string("roguelike")]),
                "rating": .number(8.5),
                "note": .null,
            ],
            fieldVersions: [
                "title": stamp, "source": stamp, "status": stamp,
                "platformNames": stamp, "tags": stamp, "rating": stamp, "note": stamp,
            ],
            createdAt: Date()
        )

        let push = try await transport.push(
            PushRequest(deviceId: device.deviceId, operations: [operation], device: device)
        )
        XCTAssertEqual(push.accepted.map(\.opId), [operation.opId])
        XCTAssertTrue(push.duplicates.isEmpty)

        // Replaying the same batch must be a duplicate, not an error.
        let replay = try await transport.push(
            PushRequest(deviceId: device.deviceId, operations: [operation], device: device)
        )
        XCTAssertEqual(replay.duplicates, [operation.opId])
        XCTAssertTrue(replay.accepted.isEmpty)

        let pull = try await transport.pull(
            PullRequest(deviceId: device.deviceId, cursor: [:], includeOwn: true)
        )
        let pulled = try XCTUnwrap(pull.operations.first { $0.opId == operation.opId })
        XCTAssertEqual(pulled.entityId, gameID)
        XCTAssertEqual(pulled.payload["title"], .string("Hades"))
        XCTAssertEqual(pulled.fieldVersions["rating"], stamp)
        XCTAssertFalse(pull.resume.isEmpty)
        XCTAssertFalse(pull.hasMore)
    }
}
