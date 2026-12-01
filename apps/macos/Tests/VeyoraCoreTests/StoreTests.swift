import XCTest
@testable import VeyoraCore

final class StoreTests: XCTestCase {
    private var store: VeyoraStore!
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "veyora-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try VeyoraStore(path: directory.appending(path: "veyora.db").path(percentEncoded: false))
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func draft(_ title: String = "Hades", status: GameStatus = .playing) -> GameDraft {
        GameDraft(title: title, platformNames: ["Steam"], status: status)
    }

    func testSchemaAndDeviceIdentityAreStable() throws {
        XCTAssertEqual(store.schemaVersion, Migrations.latestVersion)
        let deviceID = store.device.deviceId
        XCTAssertTrue(Validators.isCanonicalUUID(deviceID))

        store = try VeyoraStore(path: directory.appending(path: "veyora.db").path(percentEncoded: false))
        XCTAssertEqual(store.device.deviceId, deviceID, "device id must survive restarts")
    }

    func testOpeningNewerSchemaIsRefused() throws {
        try store.database.setUserVersion(99)
        XCTAssertThrowsError(try VeyoraStore(path: directory.appending(path: "veyora.db").path(percentEncoded: false))) { error in
            XCTAssertTrue(String(describing: error).contains("99"))
        }
    }

    func testCreateGameWritesRowAndOperation() throws {
        let game = try store.createGame(draft())
        XCTAssertEqual(game.title, "Hades")
        XCTAssertEqual(game.normalizedTitle, "hades")
        XCTAssertEqual(try store.games().count, 1)

        let pending = try store.pendingOperations()
        XCTAssertEqual(pending.count, 1)
        let op = try XCTUnwrap(pending.first)
        XCTAssertEqual(op.operation, .create)
        XCTAssertEqual(op.entityId, game.id)
        XCTAssertEqual(op.sequence, 1)
        XCTAssertEqual(op.payload["title"], .string("Hades"))
        XCTAssertEqual(op.payload["platformNames"], .array([.string("Steam")]))
        XCTAssertEqual(op.fieldVersions["title"]?.counter, 1)
        XCTAssertEqual(try store.pendingOperationCount(), 1)
    }

    func testUpdateOnlyEnqueuesChangedFields() throws {
        let game = try store.createGame(draft())
        let updated = try store.updateGame(id: game.id) { game in
            game.rating = 8.5
            game.status = .completed
            game.completedAt = CivilDate("2026-02-01")
        }
        XCTAssertEqual(updated.rating, 8.5)
        XCTAssertEqual(updated.status, .completed)

        let pending = try store.pendingOperations()
        XCTAssertEqual(pending.count, 2)
        let update = try XCTUnwrap(pending.last)
        XCTAssertEqual(update.operation, .update)
        XCTAssertEqual(Set(update.payload.keys), ["rating", "status", "completedAt"])
        XCTAssertEqual(update.payload["rating"], .number(8.5))
        XCTAssertEqual(update.fieldVersions["rating"]?.counter, 2)

        // A no-op update must not create an operation.
        _ = try store.updateGame(id: game.id) { $0.rating = 8.5 }
        XCTAssertEqual(try store.pendingOperationCount(), 2)
    }

    func testDeleteAndRestoreUseTombstones() throws {
        let game = try store.createGame(draft())
        try store.deleteGame(id: game.id)
        XCTAssertTrue(try store.games().isEmpty)
        XCTAssertEqual(try store.games(includeDeleted: true).count, 1)

        let pending = try store.pendingOperations()
        let delete = try XCTUnwrap(pending.last)
        XCTAssertEqual(delete.operation, .delete)
        XCTAssertTrue(delete.payload.isEmpty)
        XCTAssertEqual(delete.sequence, 2)

        try store.restoreGame(id: game.id)
        XCTAssertEqual(try store.games().count, 1)
        let restore = try XCTUnwrap(try store.pendingOperations().last)
        XCTAssertEqual(restore.operation, .update)
        XCTAssertEqual(restore.payload["deletedAt"], .null)
    }

    func testSessionValidationAndOutbox() throws {
        let game = try store.createGame(draft())
        let session = try store.createSession(SessionDraft(
            gameId: game.id,
            playedOn: CivilDate("2026-02-01")!,
            durationSeconds: 3600,
            platformName: "  Steam ",
            note: "第一次"
        ))
        XCTAssertEqual(session.platformName, "Steam")
        XCTAssertEqual(try store.sessions(gameID: game.id).count, 1)

        XCTAssertThrowsError(try store.createSession(SessionDraft(
            gameId: game.id,
            playedOn: CivilDate("2026-02-01")!,
            durationSeconds: 0
        )))

        try store.deleteSession(id: session.id)
        XCTAssertTrue(try store.sessions(gameID: game.id).isEmpty)
        XCTAssertEqual(try store.sessions(gameID: game.id, includeDeleted: true).count, 1)
    }

    func testApplyRemoteMergesAndAdvancesCursor() throws {
        let game = try store.createGame(draft("Hades", status: .playing))
        let remoteDevice = "99999999-9999-4999-8999-999999999999"
        let op = ChangeOperation(
            deviceId: remoteDevice,
            sequence: 3,
            entityType: .game,
            entityId: game.id,
            operation: .update,
            payload: ["rating": .number(9.0)],
            fieldVersions: ["rating": VersionStamp(deviceId: remoteDevice, counter: 3)],
            createdAt: Date()
        )
        let outcome = try XCTUnwrap(try store.applyRemote(op))
        XCTAssertEqual(outcome.changedFields, ["rating"])
        XCTAssertEqual(try store.game(id: game.id)?.rating, 9.0)
        XCTAssertEqual(store.cursor.sequence(for: remoteDevice), 3)

        // Idempotent replay.
        XCTAssertNil(try store.applyRemote(op))

        // The local clock must move past the observed counter so the next local
        // write wins over what we have already seen.
        let next = try store.updateGame(id: game.id) { $0.title = "Hades II" }
        XCTAssertEqual(next.fieldVersions["title"]?.counter, 4)
    }

    func testApplyRemoteSurvivesUnknownFields() throws {
        let game = try store.createGame(draft())
        let remoteDevice = "99999999-9999-4999-8999-999999999999"
        let op = ChangeOperation(
            deviceId: remoteDevice,
            sequence: 5,
            entityType: .game,
            entityId: game.id,
            operation: .update,
            payload: ["futureFlag": .bool(true), "rating": .number(7.5)],
            fieldVersions: [
                "futureFlag": VersionStamp(deviceId: remoteDevice, counter: 5),
                "rating": VersionStamp(deviceId: remoteDevice, counter: 5),
            ],
            createdAt: Date()
        )
        _ = try store.applyRemote(op)
        let row = try store.database.query(
            "SELECT extra_fields FROM games WHERE id = ?", [.text(game.id)]
        ).first
        let extras = VeyoraStore.decodeExtraFields(row?.string("extra_fields"))
        XCTAssertEqual(extras["futureFlag"], .bool(true))

        // A local edit must not drop the unknown field.
        _ = try store.updateGame(id: game.id) { $0.title = "Hades II" }
        let after = try store.database.query(
            "SELECT extra_fields FROM games WHERE id = ?", [.text(game.id)]
        ).first
        XCTAssertEqual(VeyoraStore.decodeExtraFields(after?.string("extra_fields"))["futureFlag"], .bool(true))
    }

    func testConcurrentFieldEditCreatesConflict() throws {
        let game = try store.createGame(draft("Hades"))
        let remoteDevice = "99999999-9999-4999-8999-999999999999"

        // Both devices edited the title at counter 1 (the create used counter 1).
        let op = ChangeOperation(
            deviceId: remoteDevice,
            sequence: 1,
            entityType: .game,
            entityId: game.id,
            operation: .update,
            payload: ["title": .string("Hades (Remote)")],
            fieldVersions: ["title": VersionStamp(deviceId: remoteDevice, counter: 1)],
            createdAt: Date()
        )
        let outcome = try XCTUnwrap(try store.applyRemote(op))
        XCTAssertEqual(outcome.conflicts.count, 1)
        XCTAssertEqual(try store.conflicts().count, 1)

        // The fixed tie-break is the lexicographically larger device id, so the
        // expected winner depends on the randomly generated local device id.
        let remoteWins = remoteDevice > store.device.deviceId
        let conflict = try XCTUnwrap(try store.conflicts().first)
        XCTAssertEqual(conflict.field, "title")
        XCTAssertEqual(conflict.winner, remoteWins ? "remote" : "local")
        XCTAssertEqual(try store.game(id: game.id)?.title, remoteWins ? "Hades (Remote)" : "Hades")

        try store.resolveConflict(id: conflict.id, resolution: .keptRemote)
        XCTAssertEqual(try store.game(id: game.id)?.title, "Hades (Remote)")
        XCTAssertEqual(try store.conflicts(unresolvedOnly: true).count, 0)
        if !remoteWins {
            XCTAssertEqual(try XCTUnwrap(try store.pendingOperations().last).payload["title"], .string("Hades (Remote)"))
        }
    }

    func testMarkUploadedClearsQueue() throws {
        _ = try store.createGame(draft())
        let ops = try store.pendingOperations()
        try store.markUploaded(opIds: ops.map(\.opId))
        XCTAssertEqual(try store.pendingOperationCount(), 0)
    }

    func testSettingsAndDeviceRename() throws {
        try store.setDeviceName("书房 Mac")
        XCTAssertEqual(store.device.displayName, "书房 Mac")
        XCTAssertEqual(try store.database.query("SELECT display_name FROM devices").first?.string("display_name"), "书房 Mac")
        XCTAssertThrowsError(try store.setDeviceName("  "))

        try store.setSetting("sync.serverURL", "http://127.0.0.1:8787")
        XCTAssertEqual(store.serverURL, "http://127.0.0.1:8787")
        XCTAssertTrue(store.isSyncConfigured)
        try store.setSetting("sync.serverURL", nil)
        XCTAssertFalse(store.isSyncConfigured)
    }
}
