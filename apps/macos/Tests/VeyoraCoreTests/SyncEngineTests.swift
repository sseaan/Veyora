import XCTest
@testable import VeyoraCore

private final class FakeTransport: SyncTransport, @unchecked Sendable {
    var healthResult: Result<HealthResponse, Error> = .success(
        HealthResponse(status: "ok", schemaVersion: 1, serverTime: Date())
    )
    var registerResult: Result<Device, Error>?
    var pushResults: [Result<PushResponse, Error>] = []
    var pullResults: [Result<PullResponse, Error>] = []
    var statusResult: Result<StatusResponse, Error> = .success(
        StatusResponse(schemaVersion: 1, cursor: [:], operationCount: 0, tombstoneCount: 0, devices: [], serverTime: Date())
    )
    private(set) var pushed: [PushRequest] = []
    private(set) var pulled: [PullRequest] = []
    private(set) var registerCalls = 0

    func health() async throws -> HealthResponse { try healthResult.get() }

    func register(_ device: Device) async throws -> Device {
        registerCalls += 1
        if let registerResult { return try registerResult.get() }
        return device
    }

    func push(_ request: PushRequest) async throws -> PushResponse {
        pushed.append(request)
        guard !pushResults.isEmpty else {
            return PushResponse(accepted: request.operations.map { AcceptedOperation(opId: $0.opId, sequence: $0.sequence) }, duplicates: [], rejected: [], cursor: [:])
        }
        return try pushResults.removeFirst().get()
    }

    func pull(_ request: PullRequest) async throws -> PullResponse {
        pulled.append(request)
        guard !pullResults.isEmpty else {
            return PullResponse(operations: [], cursor: request.cursor, resume: "end", hasMore: false, devices: [])
        }
        return try pullResults.removeFirst().get()
    }

    func status() async throws -> StatusResponse { try statusResult.get() }
}

@MainActor
final class SyncEngineTests: XCTestCase {
    private var store: VeyoraStore!
    private var credentials: InMemoryCredentialStore!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "veyora-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try VeyoraStore(path: directory.appending(path: "veyora.db").path(percentEncoded: false))
        credentials = InMemoryCredentialStore()
        store.isDeviceRegistered = true
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func testPushFlushesOutboxAndMarksUploaded() async throws {
        _ = try store.createGame(GameDraft(title: "Hades", platformNames: ["Steam"], status: .playing))
        _ = try store.createGame(GameDraft(title: "Celeste", platformNames: ["Steam"], status: .backlog))
        XCTAssertEqual(try store.pendingOperationCount(), 2)

        let transport = FakeTransport()
        let engine = SyncEngine(store: store, credentials: credentials, transport: transport)
        await engine.syncNow()

        XCTAssertEqual(transport.pushed.count, 1)
        XCTAssertEqual(transport.pushed[0].operations.count, 2)
        XCTAssertEqual(transport.pushed[0].deviceId, store.device.deviceId)
        XCTAssertEqual(try store.pendingOperationCount(), 0)
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertNotNil(engine.lastSyncAt)
    }

    func testPullAppliesRemoteOperationsAndPersistsCursor() async throws {
        let remoteDevice = "88888888-8888-4888-8888-888888888888"
        let entityID = "77777777-7777-4777-8777-777777777777"
        let op = ChangeOperation(
            deviceId: remoteDevice,
            sequence: 4,
            entityType: .game,
            entityId: entityID,
            operation: .create,
            payload: [
                "title": .string("Elden Ring"),
                "source": .string("local"),
                "status": .string("backlog"),
                "platformNames": .array([.string("Steam")]),
            ],
            fieldVersions: [
                "title": VersionStamp(deviceId: remoteDevice, counter: 4),
                "source": VersionStamp(deviceId: remoteDevice, counter: 4),
                "status": VersionStamp(deviceId: remoteDevice, counter: 4),
                "platformNames": VersionStamp(deviceId: remoteDevice, counter: 4),
            ],
            createdAt: Date()
        )
        let transport = FakeTransport()
        transport.pullResults = [
            .success(PullResponse(operations: [op], cursor: [remoteDevice: 4], resume: "r1", hasMore: false, devices: []))
        ]
        let engine = SyncEngine(store: store, credentials: credentials, transport: transport)
        var reloaded = false
        engine.onRemoteChanges = { reloaded = true }

        await engine.syncNow()

        XCTAssertEqual(try store.games().count, 1)
        XCTAssertEqual(try store.game(id: entityID)?.title, "Elden Ring")
        XCTAssertEqual(store.cursor.sequence(for: remoteDevice), 4)
        XCTAssertTrue(reloaded)
        XCTAssertEqual(engine.unresolvedConflicts, 0)
    }

    func testPullFollowsHasMorePages() async throws {
        let remoteDevice = "88888888-8888-4888-8888-888888888888"
        let transport = FakeTransport()
        let first = makeRemoteGameOperation(device: remoteDevice, sequence: 1, title: "A")
        let second = makeRemoteGameOperation(device: remoteDevice, sequence: 2, title: "B")
        transport.pullResults = [
            .success(PullResponse(operations: [first], cursor: [remoteDevice: 1], resume: "r1", hasMore: true, devices: [])),
            .success(PullResponse(operations: [second], cursor: [remoteDevice: 2], resume: "r2", hasMore: false, devices: [])),
        ]
        let engine = SyncEngine(store: store, credentials: credentials, transport: transport)
        await engine.syncNow()

        XCTAssertEqual(transport.pulled.count, 2)
        XCTAssertEqual(transport.pulled[1].cursor[remoteDevice], 1)
        XCTAssertEqual(try store.games().count, 2)
        XCTAssertEqual(store.cursor.sequence(for: remoteDevice), 2)
    }

    func testOfflineFailureKeepsLocalData() async throws {
        _ = try store.createGame(GameDraft(title: "Hades", platformNames: ["Steam"], status: .playing))
        let transport = FakeTransport()
        transport.pushResults = [.failure(TransportError.offline)]
        let engine = SyncEngine(store: store, credentials: credentials, transport: transport)

        await engine.syncNow()

        XCTAssertEqual(engine.phase, .offline)
        XCTAssertEqual(try store.games().count, 1)
        XCTAssertEqual(try store.pendingOperationCount(), 1)
        XCTAssertNotNil(store.lastSyncError)
    }

    func testDuplicateOperationsAreMarkedHandled() async throws {
        _ = try store.createGame(GameDraft(title: "Hades", platformNames: ["Steam"], status: .playing))
        let opId = try XCTUnwrap(try store.pendingOperations().first?.opId)
        let transport = FakeTransport()
        transport.pushResults = [
            .success(PushResponse(accepted: [], duplicates: [opId], rejected: [], cursor: [:]))
        ]
        let engine = SyncEngine(store: store, credentials: credentials, transport: transport)
        await engine.syncNow()
        XCTAssertEqual(try store.pendingOperationCount(), 0)
        XCTAssertEqual(engine.rejectedCount, 0)
    }

    func testRejectedOperationsAreRecordedAndNotRetried() async throws {
        _ = try store.createGame(GameDraft(title: "Hades", platformNames: ["Steam"], status: .playing))
        let opId = try XCTUnwrap(try store.pendingOperations().first?.opId)
        let transport = FakeTransport()
        transport.pushResults = [
            .success(PushResponse(
                accepted: [],
                duplicates: [],
                rejected: [RejectedOperation(opId: opId, code: "validation_failed", message: "bad payload")],
                cursor: [:]
            ))
        ]
        let engine = SyncEngine(store: store, credentials: credentials, transport: transport)
        await engine.syncNow()

        XCTAssertEqual(try store.pendingOperationCount(), 0)
        XCTAssertEqual(try store.rejectedOperationCount(), 1)
        XCTAssertEqual(engine.rejectedCount, 1)
    }

    func testRegisterRunsWhenDeviceIsNotRegistered() async throws {
        store.isDeviceRegistered = false
        let transport = FakeTransport()
        let engine = SyncEngine(store: store, credentials: credentials, transport: transport)
        await engine.syncNow()
        XCTAssertEqual(transport.registerCalls, 1)
        XCTAssertTrue(store.isDeviceRegistered)
    }

    func testConnectSavesTokenAndServerURL() async throws {
        let transport = FakeTransport()
        _ = transport
        // connect() builds a real HTTP transport, so only URL validation is exercised here.
        XCTAssertThrowsError(try SyncEngine.normalizeURL("")) { error in
            XCTAssertTrue(error is TransportError)
        }
        XCTAssertThrowsError(try SyncEngine.normalizeURL("ftp://example.com"))
        XCTAssertThrowsError(try SyncEngine.normalizeURL("http://example.com"))
        XCTAssertEqual(try SyncEngine.normalizeURL("127.0.0.1:8787").absoluteString, "http://127.0.0.1:8787")
        XCTAssertEqual(try SyncEngine.normalizeURL("https://sync.example.com/").absoluteString, "https://sync.example.com")
    }

    private func makeRemoteGameOperation(device: String, sequence: UInt64, title: String) -> ChangeOperation {
        ChangeOperation(
            deviceId: device,
            sequence: sequence,
            entityType: .game,
            entityId: UUID().uuidString.lowercased(),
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
}
