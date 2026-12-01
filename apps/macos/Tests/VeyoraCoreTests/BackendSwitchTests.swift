import XCTest
@testable import VeyoraCore

private final class RecordingTransport: SyncTransport, @unchecked Sendable {
    var healthError: TransportError?
    private(set) var pushed: [PushRequest] = []
    private(set) var pulled: [PullRequest] = []
    private(set) var registerCalls = 0
    var remoteOperations: [ChangeOperation] = []

    func health() async throws -> HealthResponse {
        if let healthError { throw healthError }
        return HealthResponse(status: "ok", schemaVersion: 1, serverTime: Date())
    }

    func register(_ device: Device) async throws -> Device {
        registerCalls += 1
        return device
    }

    func push(_ request: PushRequest) async throws -> PushResponse {
        pushed.append(request)
        return PushResponse(
            accepted: request.operations.map { AcceptedOperation(opId: $0.opId, sequence: $0.sequence) },
            duplicates: [],
            rejected: [],
            cursor: [:]
        )
    }

    func pull(_ request: PullRequest) async throws -> PullResponse {
        pulled.append(request)
        var cursor = request.cursor
        var operations: [ChangeOperation] = []
        for operation in remoteOperations where operation.sequence > cursor.sequence(for: operation.deviceId) {
            operations.append(operation)
            cursor.advance(deviceId: operation.deviceId, sequence: operation.sequence)
        }
        remoteOperations = []
        return PullResponse(operations: operations, cursor: cursor, resume: "", hasMore: false, devices: [])
    }

    func status() async throws -> StatusResponse {
        StatusResponse(schemaVersion: 1, cursor: [:], operationCount: 0, tombstoneCount: 0, devices: [], serverTime: Date())
    }
}

@MainActor
final class BackendSwitchTests: XCTestCase {
    private var store: VeyoraStore!
    private var credentials: InMemoryCredentialStore!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "veyora-backend-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try VeyoraStore(path: directory.appending(path: "veyora.db").path(percentEncoded: false))
        credentials = InMemoryCredentialStore()
    }

    override func tearDown() async throws {
        store = nil
        credentials = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func s3Configuration() -> BackendConfiguration {
        BackendConfiguration(
            kind: .s3,
            s3: S3Configuration(
                endpoint: "https://minio.local:9000",
                bucket: "veyora",
                region: "us-east-1",
                prefix: "veyora-sync",
                accessKeyId: "minio",
                pathStyle: true
            )
        )
    }

    private func webdavConfiguration() -> BackendConfiguration {
        BackendConfiguration(
            kind: .webdav,
            webdav: WebDAVConfiguration(
                baseURL: "https://dav.example.com/veyora",
                prefix: "veyora-sync",
                username: "sean"
            )
        )
    }

    private func makeEngine(transport: RecordingTransport) -> SyncEngine {
        let engine = SyncEngine(store: store, credentials: credentials)
        engine.transportFactory = { _, _ in transport }
        return engine
    }

    func testConnectFileBackendSavesConfigurationAndSecrets() async throws {
        let transport = RecordingTransport()
        let engine = makeEngine(transport: transport)
        XCTAssertFalse(engine.isConfigured)

        try await engine.connect(
            configuration: s3Configuration(),
            secrets: BackendSecrets(s3SecretAccessKey: "secret", passphrase: "correct horse battery"),
            confirmedBackendSwitch: false
        )

        XCTAssertTrue(engine.isConfigured)
        XCTAssertEqual(engine.backend, .s3)
        XCTAssertEqual(store.configuredBackend, .s3)
        XCTAssertEqual(credentials.read(CredentialKeys.s3Secret), "secret")
        XCTAssertEqual(credentials.read(CredentialKeys.passphrase), "correct horse battery")
        XCTAssertEqual(store.loadBackendConfiguration().s3.bucket, "veyora")
        XCTAssertTrue(engine.phase == .idle)
        XCTAssertEqual(transport.registerCalls, 1)
    }

    func testFileBackendRejectsWeakPassphrase() async throws {
        let transport = RecordingTransport()
        let engine = makeEngine(transport: transport)

        do {
            try await engine.connect(
                configuration: s3Configuration(),
                secrets: BackendSecrets(s3SecretAccessKey: "secret", passphrase: "short"),
                confirmedBackendSwitch: false
            )
            XCTFail("expected weak passphrase to be rejected")
        } catch let error as TransportError {
            guard case .invalidConfiguration = error else {
                return XCTFail("expected invalidConfiguration, got \(error)")
            }
        }
        XCTAssertFalse(engine.isConfigured)
        XCTAssertNil(store.configuredBackend)
    }

    func testSwitchingBackendRequiresExplicitConfirmation() async throws {
        let transport = RecordingTransport()
        let engine = makeEngine(transport: transport)
        try await engine.connect(
            configuration: s3Configuration(),
            secrets: BackendSecrets(s3SecretAccessKey: "secret", passphrase: "correct horse battery"),
            confirmedBackendSwitch: false
        )

        do {
            try await engine.connect(
                configuration: webdavConfiguration(),
                secrets: BackendSecrets(webdavPassword: "dav", passphrase: "correct horse battery"),
                confirmedBackendSwitch: false
            )
            XCTFail("expected switching to require confirmation")
        } catch let error as TransportError {
            guard case .validation = error else {
                return XCTFail("expected validation error, got \(error)")
            }
        }
        XCTAssertEqual(engine.backend, .s3)
        XCTAssertEqual(store.configuredBackend, .s3)
        XCTAssertEqual(engine.currentConfiguration.kind, .s3)
    }

    func testConfirmedSwitchKeepsLocalDataAndOutbox() async throws {
        let transport = RecordingTransport()
        let engine = makeEngine(transport: transport)
        try await engine.connect(
            configuration: s3Configuration(),
            secrets: BackendSecrets(s3SecretAccessKey: "secret", passphrase: "correct horse battery"),
            confirmedBackendSwitch: false
        )

        _ = try store.createGame(GameDraft(title: "Hades", platformNames: ["Steam"], status: .playing))
        try store.setCursor(["11111111-1111-4111-8111-111111111111": 7])
        XCTAssertEqual(try store.pendingOperationCount(), 1)

        let plan = engine.switchPlan(to: .webdav)
        XCTAssertTrue(plan.requiresConfirmation)
        XCTAssertEqual(plan.pendingUploads, 1)
        XCTAssertEqual(plan.localGames, 1)
        XCTAssertFalse(plan.warnings.isEmpty)

        try await engine.connect(
            configuration: webdavConfiguration(),
            secrets: BackendSecrets(webdavPassword: "dav", passphrase: "correct horse battery"),
            confirmedBackendSwitch: true
        )

        XCTAssertEqual(engine.backend, .webdav)
        XCTAssertEqual(store.configuredBackend, .webdav)
        XCTAssertEqual(try store.games().count, 1, "switching a backend must never touch local records")
        XCTAssertEqual(store.cursor, [:], "a new backend starts from an empty cursor")
        XCTAssertEqual(try store.pendingOperationCount(), 0, "pending operations were uploaded to the new backend")
        XCTAssertEqual(credentials.read(CredentialKeys.webdavPassword), "dav")
    }

    func testConnectingOneBackendKeepsOtherBackendsSettings() async throws {
        let transport = RecordingTransport()
        let engine = makeEngine(transport: transport)
        try await engine.connect(
            configuration: s3Configuration(),
            secrets: BackendSecrets(s3SecretAccessKey: "secret", passphrase: "correct horse battery"),
            confirmedBackendSwitch: false
        )
        // A fresh WebDAV-only value object, as a form would produce it.
        try await engine.connect(
            configuration: webdavConfiguration(),
            secrets: BackendSecrets(webdavPassword: "dav", passphrase: "correct horse battery"),
            confirmedBackendSwitch: true
        )

        let saved = store.loadBackendConfiguration()
        XCTAssertEqual(saved.kind, .webdav)
        XCTAssertEqual(saved.webdav.baseURL, "https://dav.example.com/veyora")
        XCTAssertEqual(saved.s3.bucket, "veyora", "the S3 form must survive a switch to WebDAV")
        XCTAssertEqual(saved.s3.accessKeyId, "minio")
    }

    func testFailedConnectLeavesConfiguredBackendUntouched() async throws {
        let transport = RecordingTransport()
        let engine = makeEngine(transport: transport)
        try await engine.connect(
            configuration: s3Configuration(),
            secrets: BackendSecrets(s3SecretAccessKey: "secret", passphrase: "correct horse battery"),
            confirmedBackendSwitch: false
        )

        transport.healthError = .unauthorized
        do {
            try await engine.connect(
                configuration: webdavConfiguration(),
                secrets: BackendSecrets(webdavPassword: "dav", passphrase: "correct horse battery"),
                confirmedBackendSwitch: true
            )
            XCTFail("expected health failure")
        } catch let error as TransportError {
            XCTAssertEqual(error, .unauthorized)
        }
        XCTAssertEqual(store.configuredBackend, .s3)
        XCTAssertEqual(engine.backend, .s3)
        XCTAssertNil(credentials.read(CredentialKeys.webdavPassword))
    }

    func testDisconnectClearsSecretsButKeepsLibrary() async throws {
        let transport = RecordingTransport()
        let engine = makeEngine(transport: transport)
        try await engine.connect(
            configuration: s3Configuration(),
            secrets: BackendSecrets(s3SecretAccessKey: "secret", passphrase: "correct horse battery"),
            confirmedBackendSwitch: false
        )
        _ = try store.createGame(GameDraft(title: "Celeste", platformNames: ["Steam"]))

        try engine.disconnect()

        XCTAssertFalse(engine.isConfigured)
        XCTAssertNil(engine.backend)
        XCTAssertNil(store.configuredBackend)
        XCTAssertNil(credentials.read(CredentialKeys.s3Secret))
        XCTAssertNil(credentials.read(CredentialKeys.passphrase))
        XCTAssertEqual(try store.games().count, 1)
        XCTAssertEqual(try store.pendingOperationCount(), 1)
    }

    func testGoBackendStillConnectsWithURLAndToken() async throws {
        let transport = RecordingTransport()
        let engine = makeEngine(transport: transport)
        try await engine.connect(serverURL: "127.0.0.1:8787", token: "vey_token")
        XCTAssertEqual(engine.backend, .selfHosted)
        XCTAssertEqual(store.configuredBackend, .selfHosted)
        XCTAssertEqual(credentials.read(CredentialKeys.goServerToken), "vey_token")
        XCTAssertEqual(store.loadBackendConfiguration().goServerURL, "http://127.0.0.1:8787")
    }

    // MARK: - Snapshot bootstrap through a real file backend

    func testNewDeviceBootstrapsFromEncryptedSnapshot() async throws {
        let remote = InMemoryObjectStore()
        let passphrase = "correct horse battery staple"
        let deviceA = store.device.deviceId
        _ = try store.createGame(
            GameDraft(
                title: "Outer Wilds",
                platformNames: ["Steam"],
                status: .completed,
                completedAt: CivilDate("2026-02-01")
            )
        )

        let transportA = FileSyncTransport(
            store: remote,
            configuration: FileSyncConfiguration(prefix: "veyora-sync", passphrase: passphrase, snapshotInterval: 1),
            snapshotProvider: { [store] in
                // The provider runs after the chunk was uploaded, so the local
                // cursor already covers it.
                let snapshot = try store!.localSnapshot()
                return SyncSnapshot(
                    snapshotId: UUID().uuidString.lowercased(),
                    createdAt: VeyoraJSON.format(Date()),
                    deviceId: deviceA,
                    cursor: snapshot.cursor,
                    games: snapshot.games,
                    sessions: snapshot.sessions
                )
            }
        )
        let engineA = SyncEngine(store: store, credentials: credentials, transport: transportA)
        await engineA.syncNow()
        XCTAssertEqual(try store.pendingOperationCount(), 0)

        // A fresh install pointing at the same bucket.
        let secondDirectory = FileManager.default.temporaryDirectory.appending(path: "veyora-device-b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: secondDirectory) }
        let storeB = try VeyoraStore(path: secondDirectory.appending(path: "veyora.db").path(percentEncoded: false))
        let transportB = FileSyncTransport(
            store: remote,
            configuration: FileSyncConfiguration(prefix: "veyora-sync", passphrase: passphrase)
        )
        let engineB = SyncEngine(store: storeB, credentials: InMemoryCredentialStore(), transport: transportB)
        await engineB.syncNow()

        let games = try storeB.games()
        XCTAssertEqual(games.map(\.title), ["Outer Wilds"])
        XCTAssertEqual(games.first?.status, .completed)
        XCTAssertNotNil(storeB.setting("sync.snapshotImportedAt"))
        XCTAssertEqual(storeB.cursor[deviceA], 1)
    }

    func testWrongPassphraseDoesNotDestroyLocalData() async throws {
        let remote = InMemoryObjectStore()
        let transportA = FileSyncTransport(
            store: remote,
            configuration: FileSyncConfiguration(prefix: "veyora-sync", passphrase: "correct horse battery")
        )
        _ = try store.createGame(GameDraft(title: "Hades", platformNames: ["Steam"]))
        try await transportA.push(
            PushRequest(deviceId: store.device.deviceId, operations: try store.pendingOperations(), device: store.device)
        )

        let wrong = FileSyncTransport(
            store: remote,
            configuration: FileSyncConfiguration(prefix: "veyora-sync", passphrase: "wrong passphrase")
        )
        let engine = SyncEngine(store: store, credentials: credentials, transport: wrong)
        await engine.syncNow()

        guard case .failed(let message) = engine.phase else {
            return XCTFail("expected failure, got \(engine.phase)")
        }
        XCTAssertTrue(message.contains("口令") || message.contains("篡改"), message)
        XCTAssertEqual(try store.games().count, 1)
    }
}
