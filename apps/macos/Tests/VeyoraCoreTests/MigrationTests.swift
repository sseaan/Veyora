import XCTest
@testable import VeyoraCore

/// Upgrade behaviour: a database written by phase 3/4 (schema v1) must open,
/// keep every record, and gain the v2 artwork/Steam columns. A database written
/// by a newer client must be refused instead of silently reopened.
final class MigrationTests: XCTestCase {
    private let device = "11111111-1111-4111-8111-111111111111"
    private let gameID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private let sessionID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private let opID = "0f4b9a52-1c0e-4a6c-9d1f-3a0b0d5b1a11"

    private func writeLegacyDatabase(at path: String) throws {
        let legacy = try SQLiteDatabase(path: path)
        for statement in Migrations.all[0] {
            try legacy.execute(statement)
        }
        try legacy.setUserVersion(1)

        try legacy.execute(
            """
            INSERT INTO games (
                id, source, source_game_id, title, normalized_title, cover_url,
                platform_names, status, rating, tags, genres, release_year,
                started_at, completed_at, notes, imported_playtime_seconds,
                created_at, updated_at, deleted_at, field_versions, extra_fields
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(gameID), .text("local"), .null, .text("Hades"), .text("hades"),
                .text("https://cdn.example.com/hades.jpg"),
                .text("[\"Steam\"]"), .text("playing"), .double(9.0),
                .text("[\"roguelike\"]"), .text("[\"Action\"]"), .int(2020),
                .text("2026-01-01"), .null, .text("第一印象"),
                .int64(0), .text("2026-01-01T09:00:00Z"), .text("2026-01-02T09:00:00Z"),
                .null, .text("{\"title\":{\"deviceId\":\"\(device)\",\"counter\":1}}"), .text("{}"),
            ]
        )
        try legacy.execute(
            """
            INSERT INTO play_sessions (
                id, game_id, played_on, started_at, ended_at, duration_seconds,
                platform_name, note, created_at, updated_at, deleted_at,
                field_versions, extra_fields
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(sessionID), .text(gameID), .text("2026-01-05"), .null, .null,
                .int64(3600), .text("Steam"), .text("第一次通关"),
                .text("2026-01-05T20:00:00Z"), .text("2026-01-05T20:00:00Z"),
                .null, .text("{}"), .text("{}"),
            ]
        )
        try legacy.execute(
            """
            INSERT INTO change_operations (
                op_id, device_id, sequence, entity_type, entity_id, operation,
                payload, field_versions, created_at, uploaded_at, reject_reason
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(opID), .text(device), .int64(1), .text("game"), .text(gameID),
                .text("create"), .text("{\"title\":\"Hades\"}"),
                .text("{\"title\":{\"deviceId\":\"\(device)\",\"counter\":1}}"),
                .text("2026-01-01T09:00:00Z"), .null, .null,
            ]
        )
        try legacy.execute("INSERT INTO settings (key, value) VALUES ('device.id', ?)", [.text(device)])
        try legacy.execute("INSERT INTO settings (key, value) VALUES ('device.name', '老 Mac')")
        try legacy.execute("INSERT INTO settings (key, value) VALUES ('local.sequence', '1')")
        try legacy.execute(
            "INSERT INTO settings (key, value) VALUES ('sync.cursor', ?)",
            [.text("{\"\(device)\":5}")]
        )
    }

    func testLegacyV1DatabaseKeepsRecordsAndGainsV2Columns() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "veyora-migrate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "veyora.db").path(percentEncoded: false)

        try writeLegacyDatabase(at: path)

        let store = try VeyoraStore(path: path)
        XCTAssertEqual(store.schemaVersion, Migrations.latestVersion)
        XCTAssertGreaterThanOrEqual(Migrations.latestVersion, 2)

        // Old records survive untouched.
        let game = try XCTUnwrap(try store.game(id: gameID))
        XCTAssertEqual(game.title, "Hades")
        XCTAssertEqual(game.status, .playing)
        XCTAssertEqual(game.rating, 9.0)
        XCTAssertEqual(game.notes, "第一印象")
        XCTAssertEqual(game.coverURL, "https://cdn.example.com/hades.jpg")
        XCTAssertNil(game.coverArtURL)
        XCTAssertNil(game.heroArtURL)
        XCTAssertNil(game.artworkAttribution)

        XCTAssertEqual(try store.sessions(gameID: gameID).count, 1)
        XCTAssertEqual(try store.sessions(gameID: gameID).first?.durationSeconds, 3600)
        XCTAssertEqual(try store.pendingOperationCount(), 1)
        XCTAssertEqual(store.cursor[device], 5)
        XCTAssertEqual(store.device.displayName, "老 Mac")

        // The new local markers start empty and are writable after the upgrade.
        XCTAssertNil(try store.steamTitleAtImport(gameID: gameID))
        XCTAssertNil(try store.steamMetadataFetchedAt(gameID: gameID))
        try store.setSteamTitleAtImport(gameID: gameID, title: "Hades")
        try store.markSteamMetadataFetched(gameID: gameID)
        XCTAssertEqual(try store.steamTitleAtImport(gameID: gameID), "Hades")
        XCTAssertNotNil(try store.steamMetadataFetchedAt(gameID: gameID))

        // Artwork overrides are ordinary synced fields now.
        _ = try store.updateGame(id: gameID) {
            $0.coverArtURL = "https://cdn2.steamgriddb.com/grid/abc.png"
            $0.artworkAttribution = "SteamGridDB"
        }
        XCTAssertEqual(
            try store.game(id: gameID)?.coverArtURL,
            "https://cdn2.steamgriddb.com/grid/abc.png"
        )
        XCTAssertEqual(try store.game(id: gameID)?.artworkAttribution, "SteamGridDB")
        XCTAssertEqual(try store.pendingOperationCount(), 2)
    }

    func testDatabaseFromANewerClientIsRefused() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "veyora-newer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "veyora.db").path(percentEncoded: false)

        do {
            let database = try SQLiteDatabase(path: path)
            try Migrations.migrate(database)
            try database.setUserVersion(Int32(Migrations.latestVersion + 1))
        }

        XCTAssertThrowsError(try VeyoraStore(path: path)) { error in
            XCTAssertTrue(
                "\(error)".contains("高于") || "\(error)".contains("newer"),
                "unexpected error: \(error)"
            )
        }
    }
}
