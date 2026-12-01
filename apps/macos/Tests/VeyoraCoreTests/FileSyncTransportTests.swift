import XCTest
@testable import VeyoraCore

final class FileSyncTransportTests: XCTestCase {
    private let deviceA = "11111111-1111-4111-8111-111111111111"
    private let deviceB = "22222222-2222-4222-8222-222222222222"
    private let passphrase = "correct horse battery staple"

    private func makeTransport(
        store: InMemoryObjectStore,
        deviceId: String = "",
        passphrase: String? = nil,
        snapshotProvider: (@Sendable () async throws -> SyncSnapshot)? = nil,
        chunkSize: Int = 500,
        snapshotInterval: Int = 20
    ) -> FileSyncTransport {
        _ = deviceId
        return FileSyncTransport(
            store: store,
            configuration: FileSyncConfiguration(
                prefix: "veyora-sync",
                passphrase: passphrase ?? self.passphrase,
                chunkSize: chunkSize,
                snapshotInterval: snapshotInterval
            ),
            snapshotProvider: snapshotProvider
        )
    }

    private func gameOperation(
        device: String,
        sequence: UInt64,
        title: String,
        entityId: String = UUID().uuidString.lowercased()
    ) -> ChangeOperation {
        ChangeOperation(
            deviceId: device,
            sequence: sequence,
            entityType: .game,
            entityId: entityId,
            operation: .create,
            payload: [
                "title": .string(title),
                "source": .string("local"),
                "status": .string("backlog"),
                "platformNames": .array([.string("Steam")]),
            ],
            fieldVersions: [
                "title": VersionStamp(deviceId: device, counter: sequence),
                "source": VersionStamp(deviceId: device, counter: sequence),
                "status": VersionStamp(deviceId: device, counter: sequence),
                "platformNames": VersionStamp(deviceId: device, counter: sequence),
            ],
            createdAt: Date()
        )
    }

    private func push(
        _ transport: FileSyncTransport,
        deviceId: String,
        operations: [ChangeOperation]
    ) async throws -> PushResponse {
        try await transport.push(
            PushRequest(
                deviceId: deviceId,
                operations: operations,
                device: Device(deviceId: deviceId, displayName: "Device \(deviceId.prefix(4))", platform: "macos")
            )
        )
    }

    func testPushThenPullAcrossDevices() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let b = makeTransport(store: store)

        let ops = [
            gameOperation(device: deviceA, sequence: 1, title: "Hades"),
            gameOperation(device: deviceA, sequence: 2, title: "Celeste"),
        ]
        let pushed = try await push(a, deviceId: deviceA, operations: ops)
        XCTAssertEqual(Set(pushed.accepted.map(\.opId)), Set(ops.map(\.opId)))
        XCTAssertEqual(pushed.cursor[deviceA], 2)

        let pulled = try await b.pull(PullRequest(deviceId: deviceB, cursor: [:], limit: 500))
        XCTAssertEqual(pulled.operations.map(\.sequence), [1, 2])
        XCTAssertEqual(pulled.cursor[deviceA], 2)
        XCTAssertFalse(pulled.hasMore)
        XCTAssertEqual(pulled.devices.map(\.deviceId), [deviceA])
    }

    func testOwnOperationsAreExcludedUnlessRequested() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        _ = try await push(a, deviceId: deviceA, operations: [
            gameOperation(device: deviceA, sequence: 1, title: "Hades")
        ])

        let own = try await a.pull(PullRequest(deviceId: deviceA, cursor: [:]))
        XCTAssertEqual(own.operations.count, 0)

        let included = try await a.pull(PullRequest(deviceId: deviceA, cursor: [:], includeOwn: true))
        XCTAssertEqual(included.operations.count, 1)
    }

    func testPushIsIdempotent() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let ops = [gameOperation(device: deviceA, sequence: 1, title: "Hades")]

        let first = try await push(a, deviceId: deviceA, operations: ops)
        XCTAssertEqual(first.accepted.count, 1)

        let second = try await push(a, deviceId: deviceA, operations: ops)
        XCTAssertEqual(second.accepted.count, 0)
        XCTAssertEqual(second.duplicates, ops.map(\.opId))
    }

    func testPagingFollowsCursorAndHasMore() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let b = makeTransport(store: store)
        let ops = (1...5).map { gameOperation(device: deviceA, sequence: UInt64($0), title: "Game \($0)") }
        _ = try await push(a, deviceId: deviceA, operations: ops)

        var cursor: SyncCursor = [:]
        var received: [ChangeOperation] = []
        for _ in 0..<10 {
            let response = try await b.pull(PullRequest(deviceId: deviceB, cursor: cursor, limit: 2))
            received.append(contentsOf: response.operations)
            cursor = cursor.merged(with: response.cursor)
            if !response.hasMore { break }
        }
        XCTAssertEqual(received.count, 5)
        XCTAssertEqual(received.map(\.sequence), [1, 2, 3, 4, 5])
        XCTAssertEqual(cursor[deviceA], 5)
    }

    func testConcurrentPushesKeepBothChunks() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let b = makeTransport(store: store)

        async let first = push(a, deviceId: deviceA, operations: [
            gameOperation(device: deviceA, sequence: 1, title: "Hades")
        ])
        async let second = push(b, deviceId: deviceB, operations: [
            gameOperation(device: deviceB, sequence: 1, title: "Celeste")
        ])
        _ = try await (first, second)

        let status = try await a.status()
        XCTAssertEqual(status.cursor[deviceA], 1)
        XCTAssertEqual(status.cursor[deviceB], 1)
        XCTAssertEqual(status.operationCount, 2)
        XCTAssertEqual(status.devices.map(\.deviceId).sorted(), [deviceA, deviceB].sorted())
    }

    func testPremiumChunksSurviveLostManifest() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let ops = [gameOperation(device: deviceA, sequence: 1, title: "Hades")]
        _ = try await push(a, deviceId: deviceA, operations: ops)

        await store.remove(FileSyncPaths.manifest)
        let manifestAfterRemoval = await store.object(at: FileSyncPaths.manifest)
        XCTAssertNil(manifestAfterRemoval)

        let retried = try await push(a, deviceId: deviceA, operations: ops)
        XCTAssertEqual(retried.accepted.count, 1)
        let status = try await a.status()
        XCTAssertEqual(status.cursor[deviceA], 1)
        XCTAssertEqual(status.operationCount, 1)
    }

    func testWrongPassphraseReportsDecryptionFailure() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        _ = try await push(a, deviceId: deviceA, operations: [
            gameOperation(device: deviceA, sequence: 1, title: "Hades")
        ])

        let wrong = makeTransport(store: store, passphrase: "not the passphrase")
        do {
            _ = try await wrong.pull(PullRequest(deviceId: deviceB, cursor: [:]))
            XCTFail("expected decryptionFailed")
        } catch let error as TransportError {
            XCTAssertEqual(error, .decryptionFailed)
        }
    }

    func testCorruptedChunkIsRejected() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let b = makeTransport(store: store)
        _ = try await push(a, deviceId: deviceA, operations: [
            gameOperation(device: deviceA, sequence: 1, title: "Hades")
        ])
        let path = FileSyncPaths.chunk(deviceId: deviceA, start: 1, end: 1)
        await store.corrupt(path)

        do {
            _ = try await b.pull(PullRequest(deviceId: deviceB, cursor: [:]))
            XCTFail("expected decryption failure")
        } catch let error as TransportError {
            XCTAssertEqual(error, .decryptionFailed)
        }
    }

    func testChunkThatDecryptsButFailsShaIsReportedAsIntegrity() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let b = makeTransport(store: store)
        _ = try await push(a, deviceId: deviceA, operations: [
            gameOperation(device: deviceA, sequence: 1, title: "Hades")
        ])

        // Replace the chunk with a validly-encrypted but different payload, so
        // decryption succeeds and the manifest sha is what catches the swap.
        let path = FileSyncPaths.chunk(deviceId: deviceA, start: 1, end: 1)
        let replacement = FileChangeBatch(
            deviceId: deviceA,
            operations: [gameOperation(device: deviceA, sequence: 1, title: "Tampered")]
        )
        let object = try SyncCrypto.encrypt(
            try replacement.encoded(),
            passphrase: passphrase,
            prefix: "veyora-sync",
            path: path
        )
        _ = try await store.write(path, data: object, condition: .none)

        do {
            _ = try await b.pull(PullRequest(deviceId: deviceB, cursor: [:]))
            XCTFail("expected integrity failure")
        } catch let error as TransportError {
            guard case .integrity = error else {
                return XCTFail("expected integrity, got \(error)")
            }
        }
    }

    func testSnapshotIsWrittenAndCanBootstrapANewDevice() async throws {
        let store = InMemoryObjectStore()
        let snapshotGame = Game(title: "Snapshot Game", platformNames: ["Steam"], status: .completed)
        let provider: @Sendable () async throws -> SyncSnapshot = {
            SyncSnapshot(
                snapshotId: UUID().uuidString.lowercased(),
                createdAt: VeyoraJSON.format(Date()),
                deviceId: "11111111-1111-4111-8111-111111111111",
                cursor: [self.deviceA: 1],
                games: [snapshotGame],
                sessions: []
            )
        }
        let a = makeTransport(store: store, snapshotProvider: provider, snapshotInterval: 1)
        _ = try await push(a, deviceId: deviceA, operations: [
            gameOperation(device: deviceA, sequence: 1, title: "Hades")
        ])

        let manifest = try VeyoraJSON.decoder().decode(
            FileManifest.self,
            from: try await Self.decryptedManifest(store: store, passphrase: passphrase)
        )
        XCTAssertEqual(manifest.snapshots.count, 1)

        let b = makeTransport(store: store)
        let snapshot = try await b.latestSnapshot()
        XCTAssertEqual(snapshot?.games.first?.title, "Snapshot Game")
        XCTAssertEqual(snapshot?.cursor[deviceA], 1)

        // A bootstrapped device starts from the snapshot cursor and gets nothing.
        let pulled = try await b.pull(PullRequest(deviceId: deviceB, cursor: [deviceA: 1]))
        XCTAssertEqual(pulled.operations.count, 0)
        XCTAssertFalse(pulled.hasMore)
    }

    func testChunkSizeSplitsRanges() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store, chunkSize: 100)
        let ops = (1...250).map { gameOperation(device: deviceA, sequence: UInt64($0), title: "Game \($0)") }
        let response = try await push(a, deviceId: deviceA, operations: ops)
        XCTAssertEqual(response.accepted.count, 250)

        let paths = await store.allPaths().filter { $0.hasPrefix("changes/") }
        XCTAssertEqual(paths.count, 3)
        XCTAssertTrue(paths.contains(FileSyncPaths.chunk(deviceId: deviceA, start: 1, end: 100)))
        XCTAssertTrue(paths.contains(FileSyncPaths.chunk(deviceId: deviceA, start: 101, end: 200)))
        XCTAssertTrue(paths.contains(FileSyncPaths.chunk(deviceId: deviceA, start: 201, end: 250)))
    }

    func testOfflineWriteKeepsOperationsPendingForRetry() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let ops = [gameOperation(device: deviceA, sequence: 1, title: "Hades")]

        await store.scheduleFailures(1, .offline)
        do {
            _ = try await push(a, deviceId: deviceA, operations: ops)
            XCTFail("expected the first write to fail offline")
        } catch let error as TransportError {
            XCTAssertEqual(error, .offline)
        }
        let written = await store.allPaths()
        XCTAssertTrue(written.isEmpty, "a failed upload must not leave a half-written index")

        // The next attempt resumes from scratch and succeeds.
        let retried = try await push(a, deviceId: deviceA, operations: ops)
        XCTAssertEqual(retried.accepted.count, 1)
        let peer = makeTransport(store: store)
        let pulled = try await peer.pull(PullRequest(deviceId: deviceB, cursor: [:]))
        XCTAssertEqual(pulled.operations.count, 1)
        XCTAssertEqual(pulled.operations.first?.sequence, 1)
    }

    func testHealthCreatesManifestOnEmptyRemote() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let health = try await a.health()
        XCTAssertEqual(health.status, "ok")
        let manifest = await store.object(at: FileSyncPaths.manifest)
        XCTAssertNotNil(manifest)
    }

    func testForeignDeviceOperationsAreRejected() async throws {
        let store = InMemoryObjectStore()
        let a = makeTransport(store: store)
        let response = try await push(a, deviceId: deviceA, operations: [
            gameOperation(device: deviceB, sequence: 1, title: "Spoofed")
        ])
        XCTAssertEqual(response.accepted.count, 0)
        XCTAssertEqual(response.rejected.first?.code, "validation_failed")
    }

    // MARK: - Helpers

    private static func decryptedManifest(store: InMemoryObjectStore, passphrase: String) async throws -> Data {
        guard let object = await store.object(at: FileSyncPaths.manifest) else {
            throw TransportError.notFound("manifest")
        }
        return try SyncCrypto.decrypt(
            object,
            passphrase: passphrase,
            prefix: "veyora-sync",
            path: FileSyncPaths.manifest
        )
    }
}
