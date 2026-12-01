import XCTest
@testable import VeyoraCore

/// Parity with `/tests/fixtures/steam`, plus end-to-end import through a stubbed
/// Steam HTTP API. No test ever uses a real API key.
@MainActor
final class SteamImportTests: XCTestCase {
    private var store: VeyoraStore!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "veyora-steam-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try VeyoraStore(path: directory.appending(path: "veyora.db").path(percentEncoded: false))
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 500) }
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Fixtures

    struct DecisionFixture: Decodable {
        struct Existing: Decodable {
            let id: String
            let title: String
            let titleAtImport: String
            let coverURL: String
            let platformNames: [String]
            let importedPlaytimeSeconds: Int64
            let deleted: Bool
        }
        struct Imported: Decodable {
            let appId: String
            let title: String
            let coverURL: String
            let platformNames: [String]
            let playtimeSeconds: Int64
        }
        struct Expected: Decodable {
            let action: String
            let reason: String?
            let setTitle: Bool
            let setCover: Bool
            let setPlaytime: Bool
            let setPlatforms: Bool
            let title: String?
            let platformNames: [String]?
        }
        struct Case: Decodable {
            let name: String
            let existing: Existing?
            let imported: Imported
            let expected: Expected
        }
        let cases: [Case]
    }

    func testDecisionFixtureParity() throws {
        let fixture = try Fixtures.decode(DecisionFixture.self, "steam/decisions.json")
        XCTAssertFalse(fixture.cases.isEmpty)
        for testCase in fixture.cases {
            let existing = testCase.existing.map {
                SteamExistingState(
                    gameID: $0.id,
                    title: $0.title,
                    titleAtImport: $0.titleAtImport.isEmpty ? nil : $0.titleAtImport,
                    coverURL: $0.coverURL.isEmpty ? nil : $0.coverURL,
                    platformNames: $0.platformNames,
                    importedPlaytimeSeconds: $0.importedPlaytimeSeconds,
                    deleted: $0.deleted
                )
            }
            let imported = SteamImported(
                appID: testCase.imported.appId,
                title: testCase.imported.title,
                titleFallback: false,
                coverURL: testCase.imported.coverURL,
                platformNames: testCase.imported.platformNames,
                playtimeSeconds: testCase.imported.playtimeSeconds,
                recentTwoWeeksSeconds: 0
            )
            let decision = SteamMapping.decide(existing: existing, imported: imported)
            XCTAssertEqual(decision.action.rawValue, testCase.expected.action, testCase.name)
            XCTAssertEqual(decision.reason ?? "", testCase.expected.reason ?? "", testCase.name)
            XCTAssertEqual(decision.setTitle, testCase.expected.setTitle, testCase.name)
            XCTAssertEqual(decision.setCover, testCase.expected.setCover, testCase.name)
            XCTAssertEqual(decision.setPlaytime, testCase.expected.setPlaytime, testCase.name)
            XCTAssertEqual(decision.setPlatforms, testCase.expected.setPlatforms, testCase.name)
            if let title = testCase.expected.title {
                XCTAssertEqual(decision.title, title, testCase.name)
            }
            if let platforms = testCase.expected.platformNames {
                XCTAssertEqual(decision.platformNames, platforms, testCase.name)
            }
        }
    }

    struct MetadataFixture: Decodable {
        struct Case: Decodable {
            let name: String
            let appId: String
            let details: JSONValue
            let existingGenres: [String]
            let existingYear: Int?
            let existingCover: String
            let expectedGenres: [String]
            let expectedYear: Int?
            let expectedCover: String
            let expectedChanged: Bool
        }
        let cases: [Case]
    }

    func testMetadataFixtureParity() throws {
        let fixture = try Fixtures.decode(MetadataFixture.self, "steam/metadata.json")
        for testCase in fixture.cases {
            // The build-time fixture stores raw JSON in a wrapper keyed by app id.
            let wrapper = try JSONValue.object([testCase.appId: testCase.details])
            let raw = try VeyoraJSON.encoder().encode(wrapper)
            let envelope = try JSONDecoder().decode([String: SteamDetailsEntry].self, from: raw)
            guard let details = envelope[testCase.appId]?.data else {
                XCTFail("\(testCase.name): no details")
                continue
            }
            let meta = SteamMapping.metadata(from: details)
            let update = SteamMapping.mergeMetadata(
                existingGenres: testCase.existingGenres,
                existingYear: testCase.existingYear,
                existingCover: testCase.existingCover,
                meta: meta
            )
            let genres = update.genres ?? testCase.existingGenres
            let year = update.releaseYear.map { $0 } ?? testCase.existingYear
            let cover = update.coverURL ?? testCase.existingCover
            XCTAssertEqual(genres, testCase.expectedGenres, testCase.name)
            XCTAssertEqual(year, testCase.expectedYear, testCase.name)
            XCTAssertEqual(cover, testCase.expectedCover, testCase.name)
            XCTAssertEqual(update.changed, testCase.expectedChanged, testCase.name)
        }
    }

    /// Mirrors the fixture envelope so the raw JSON can be decoded without
    /// relying on the internal wire types.
    struct SteamDetailsEntry: Decodable {
        let success: Bool
        let data: SteamAppDetails?
    }

    func testMappingAndValidation() {
        let imported = SteamMapping.imported(from: SteamOwnedGame(appID: 1145360, name: " Hades ", playtimeForever: 1234, playtimeTwoWeeks: 60))
        XCTAssertEqual(imported.title, "Hades")
        XCTAssertEqual(imported.playtimeSeconds, 74040)
        XCTAssertEqual(imported.recentTwoWeeksSeconds, 3600)
        XCTAssertEqual(imported.coverURL, "https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/header.jpg")

        let fallback = SteamMapping.imported(from: SteamOwnedGame(appID: 391540))
        XCTAssertEqual(fallback.title, "App 391540")
        XCTAssertTrue(fallback.titleFallback)

        XCTAssertTrue(SteamClient.isValidSteamID("76561198000000001"))
        XCTAssertFalse(SteamClient.isValidSteamID("7656119800000000"))
        XCTAssertFalse(SteamClient.isValidSteamID("7656119800000000x"))
        XCTAssertTrue(SteamClient.isValidAPIKey(String(repeating: "a", count: 32)))
        XCTAssertFalse(SteamClient.isValidAPIKey("short"))

        XCTAssertEqual(SteamMapping.releaseYear(from: "17 Sep, 2020"), 2020)
        XCTAssertEqual(SteamMapping.releaseYear(from: "2015 年 9 月 15 日"), 2015)
        XCTAssertNil(SteamMapping.releaseYear(from: "Coming soon"))
        XCTAssertNil(SteamMapping.releaseYear(from: "14 Feb, 1899"))
    }

    func testInvalidKeyDoesNotTouchTheLibrary() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 401) }
        let service = makeService()
        do {
            _ = try await service.preview(steamID: "76561198000000001", apiKey: String(repeating: "a", count: 32))
            XCTFail("expected invalidKey")
        } catch let error as SteamError {
            XCTAssertEqual(error, .invalidKey)
        }
        XCTAssertEqual(try store.games().count, 0)
        XCTAssertEqual(try store.pendingOperationCount(), 0)
    }

    func testPrivateProfileDoesNotTouchTheLibrary() async throws {
        let player = try Fixtures.data("steam/player-summary.json")
        StubURLProtocol.reset { request in
            if (request.url?.path ?? "").hasPrefix("/ISteamUser/GetPlayerSummaries/v2") {
                return StubURLProtocol.Stub(status: 200, body: player)
            }
            return StubURLProtocol.Stub(status: 200, body: Data(#"{"response":{}}"#.utf8))
        }
        let service = makeService()
        do {
            _ = try await service.preview(steamID: "76561198000000001", apiKey: String(repeating: "a", count: 32))
            XCTFail("expected privateProfile")
        } catch let error as SteamError {
            XCTAssertEqual(error, .privateProfile)
        }
        XCTAssertEqual(try store.games().count, 0)
        XCTAssertEqual(try store.pendingOperationCount(), 0)
    }

    // MARK: - Stubbed HTTP

    private func steamSession() -> URLSession {
        StubURLProtocol.makeSession()
    }

    private func stubSteamAPI() {
        let owned = try! Fixtures.data("steam/owned-games.json")
        let player = try! Fixtures.data("steam/player-summary.json")
        let details = try! Fixtures.data("steam/appdetails.json")
        StubURLProtocol.reset { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/ISteamUser/GetPlayerSummaries/v2") {
                return StubURLProtocol.Stub(status: 200, body: player)
            }
            if path.hasPrefix("/IPlayerService/GetOwnedGames/v1") {
                return StubURLProtocol.Stub(status: 200, body: owned)
            }
            if path.hasPrefix("/api/appdetails") {
                return StubURLProtocol.Stub(status: 200, body: details)
            }
            return StubURLProtocol.Stub(status: 404)
        }
    }

    func testClientParsesProfileAndLibrary() async throws {
        stubSteamAPI()
        let client = SteamClient(apiKey: String(repeating: "a", count: 32), session: steamSession())
        let profile = try await client.profile(steamID: "76561198000000001")
        XCTAssertEqual(profile.personaName, "Sean")
        let games = try await client.ownedGames(steamID: "76561198000000001")
        XCTAssertEqual(games.count, 4)
        XCTAssertEqual(games.first?.appID, 1145360)
    }

    func testPrivateProfileIsDistinguished() async throws {
        StubURLProtocol.reset { _ in
            StubURLProtocol.Stub(status: 200, body: Data(#"{"response":{}}"#.utf8))
        }
        let client = SteamClient(apiKey: String(repeating: "a", count: 32), session: steamSession())
        do {
            _ = try await client.ownedGames(steamID: "76561198000000001")
            XCTFail("expected privateProfile")
        } catch let error as SteamError {
            XCTAssertEqual(error, .privateProfile)
        }
    }

    func testInvalidKeyIsReported() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 401) }
        let client = SteamClient(apiKey: String(repeating: "a", count: 32), session: steamSession())
        do {
            _ = try await client.profile(steamID: "76561198000000001")
            XCTFail("expected invalidKey")
        } catch let error as SteamError {
            XCTAssertEqual(error, .invalidKey)
        }
    }

    func testAppDetailsUnavailable() async throws {
        StubURLProtocol.reset { _ in
            StubURLProtocol.Stub(status: 200, body: Data(#"{"999999":{"success":false}}"#.utf8))
        }
        let client = SteamClient(apiKey: String(repeating: "a", count: 32), session: steamSession())
        let details = try await client.appDetails(appID: "999999")
        XCTAssertNil(details)
    }

    // MARK: - End-to-end preview / apply

    private func makeService() -> SteamImportService {
        let session = steamSession()
        let key = String(repeating: "a", count: 32)
        return SteamImportService(store: store) { _ in
            SteamClient(apiKey: key, session: session)
        }
    }

    func testPreviewDoesNotWriteAndApplyCreatesGames() async throws {
        stubSteamAPI()
        let service = makeService()
        let preview = try await service.preview(steamID: "76561198000000001", apiKey: String(repeating: "a", count: 32))

        XCTAssertEqual(preview.added, 4)
        XCTAssertEqual(try store.games().count, 0, "preview must not write")
        XCTAssertTrue(preview.warnings.contains { $0.contains("逐次会话") })

        let report = try service.apply(preview)
        XCTAssertEqual(report.added, 4)
        XCTAssertEqual(report.failed.count, 0)
        let games = try store.games()
        XCTAssertEqual(games.count, 4)
        XCTAssertTrue(games.allSatisfy { $0.source == .steam })
        XCTAssertTrue(games.allSatisfy { $0.status == .backlog })
        let hades = try store.gameBySteamId("1145360")
        XCTAssertEqual(hades?.title, "Hades")
        XCTAssertEqual(hades?.importedPlaytimeSeconds, 74040)
        XCTAssertNotNil(store.setting("steam.lastReport"))
        XCTAssertEqual(try store.pendingOperationCount(), 4)
    }

    func testReimportIsIdempotentAndProtectsUserEdits() async throws {
        stubSteamAPI()
        let service = makeService()
        let preview = try await service.preview(steamID: "76561198000000001", apiKey: String(repeating: "a", count: 32))
        _ = try service.apply(preview)

        // Rename one game as the user, then re-import.
        let hades = try XCTUnwrap(try store.gameBySteamId("1145360"))
        _ = try store.updateGame(id: hades.id) { $0.title = "冥界狂想曲" }

        let second = try await service.preview(steamID: "76561198000000001", apiKey: String(repeating: "a", count: 32))
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.unchanged, 4)
        let secondReport = try service.apply(second)
        XCTAssertEqual(secondReport.added, 0)
        XCTAssertEqual(secondReport.updated, 0)
        XCTAssertEqual(try store.game(id: hades.id)?.title, "冥界狂想曲")
    }

    func testDeletedGameIsSkipped() async throws {
        stubSteamAPI()
        let service = makeService()
        let preview = try await service.preview(steamID: "76561198000000001", apiKey: String(repeating: "a", count: 32))
        _ = try service.apply(preview)
        let hades = try XCTUnwrap(try store.gameBySteamId("1145360"))
        try store.deleteGame(id: hades.id)

        let second = try await service.preview(steamID: "76561198000000001", apiKey: String(repeating: "a", count: 32))
        XCTAssertEqual(second.skipped, 1)
        let report = try service.apply(second)
        XCTAssertEqual(report.skipped.count, 1)
        XCTAssertEqual(report.skipped.first?.reason, "deleted_locally")
        XCTAssertNotNil(try store.game(id: hades.id)?.deletedAt)
        XCTAssertTrue(second.warnings.contains { $0.contains("已删除") })
    }

    func testMetadataRefreshUpdatesSteamOwnedFieldsOnly() async throws {
        stubSteamAPI()
        let service = makeService()
        let preview = try await service.preview(steamID: "76561198000000001", apiKey: String(repeating: "a", count: 32))
        _ = try service.apply(preview)
        let hades = try XCTUnwrap(try store.gameBySteamId("1145360"))
        _ = try store.updateGame(id: hades.id) {
            $0.notes = "用户备注"
            $0.rating = 9
        }

        let details = try await service.refreshMetadata(
            gameID: hades.id,
            apiKey: String(repeating: "a", count: 32),
            force: true
        )
        XCTAssertNotNil(details)
        let refreshed = try XCTUnwrap(try store.game(id: hades.id))
        XCTAssertEqual(refreshed.genres, ["Action", "Adventure"])
        XCTAssertEqual(refreshed.releaseYear, 2020)
        XCTAssertEqual(refreshed.notes, "用户备注")
        XCTAssertEqual(refreshed.rating, 9)
        XCTAssertNotNil(try store.steamMetadataFetchedAt(gameID: hades.id))
    }

    func testArtworkSelectionIsSyncedAndResettable() throws {
        let game = try store.createGame(GameDraft(title: "Hades", platformNames: ["Steam"]))
        let artwork = ArtworkService(store: store)
        let image = SGDBImage(
            id: 4242,
            url: "https://cdn2.steamgriddb.com/grid/abc.png",
            thumb: "https://cdn2.steamgriddb.com/grid/abc/thumb.png",
            author: SGDBAuthor(name: "someartist", steam64: nil)
        )
        try artwork.apply(gameID: game.id, kind: .grid, image: image)
        var updated = try XCTUnwrap(try store.game(id: game.id))
        XCTAssertEqual(updated.coverArtURL, image.url)
        XCTAssertEqual(updated.artworkAttribution, "SteamGridDB · someartist")
        XCTAssertEqual(updated.artworkSourceURL, "https://steamgriddb.com/grid/4242")
        XCTAssertEqual(updated.portraitCoverURL, image.url)

        try artwork.reset(gameID: game.id)
        updated = try XCTUnwrap(try store.game(id: game.id))
        XCTAssertNil(updated.coverArtURL)
        XCTAssertNil(updated.artworkAttribution)
        XCTAssertNil(updated.portraitCoverURL)
    }
}

// MARK: - SGDB stubs

final class SteamGridDBClientTests: XCTestCase {
    private func client() -> SteamGridDBClient {
        SteamGridDBClient(apiKey: "sgdb-key", session: StubURLProtocol.makeSession())
    }

    func testGameIDAndGridsAreParsed() async throws {
        let grids = Data(#"""
        {"success":true,"data":[{"id":11,"url":"https://cdn2.steamgriddb.com/grid/a.png","thumb":"https://cdn2.steamgriddb.com/grid/a/thumb.png","width":600,"height":900,"style":"alternate","mime":"image/png","author":{"name":"artist"}}]}
        """#.utf8)
        StubURLProtocol.reset { request in
            switch request.url?.path ?? "" {
            case "/api/v2/games/steam/1145360":
                return StubURLProtocol.Stub(status: 200, body: Data(#"{"success":true,"data":{"id":1234}}"#.utf8))
            case "/api/v2/grids/game/1234":
                return StubURLProtocol.Stub(status: 200, body: grids)
            default:
                return StubURLProtocol.Stub(status: 404)
            }
        }

        let images = try await client().images(steamAppID: "1145360", kind: .grid, forceRefresh: true)
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images.first?.id, 11)
        XCTAssertEqual(images.first?.author?.name, "artist")
        XCTAssertEqual(SteamGridDBClient.attribution(for: images[0]), "SteamGridDB · artist")
        XCTAssertEqual(SteamGridDBClient.sourceURL(for: images[0], kind: .grid), "https://steamgriddb.com/grid/11")
    }

    func testRequestHeadersCarryBearerToken() async throws {
        StubURLProtocol.reset { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sgdb-key")
            if (request.url?.path ?? "").hasPrefix("/api/v2/heroes/") {
                return StubURLProtocol.Stub(status: 200, body: Data(#"{"success":true,"data":[]}"#.utf8))
            }
            return StubURLProtocol.Stub(status: 200, body: Data(#"{"success":true,"data":{"id":7}}"#.utf8))
        }
        _ = try await client().images(steamAppID: "1", kind: .hero, forceRefresh: true)
        XCTAssertFalse(StubURLProtocol.requests.isEmpty)
    }

    func testInvalidKeyAndEmptyResults() async throws {
        StubURLProtocol.reset { _ in StubURLProtocol.Stub(status: 401) }
        do {
            _ = try await client().images(steamAppID: "1", kind: .grid, forceRefresh: true)
            XCTFail("expected invalidKey")
        } catch let error as SGDBError {
            XCTAssertEqual(error, .invalidKey)
        }

        StubURLProtocol.reset { request in
            if (request.url?.path ?? "").hasPrefix("/api/v2/games/") {
                return StubURLProtocol.Stub(status: 200, body: Data(#"{"success":true,"data":{"id":1}}"#.utf8))
            }
            return StubURLProtocol.Stub(status: 200, body: Data(#"{"success":false,"errors":["none"]}"#.utf8))
        }
        let empty = try await client().images(steamAppID: "2", kind: .hero, forceRefresh: true)
        XCTAssertTrue(empty.isEmpty)
    }
}
