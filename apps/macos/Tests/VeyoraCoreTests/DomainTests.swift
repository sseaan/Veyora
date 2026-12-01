import XCTest
@testable import VeyoraCore

final class DomainTests: XCTestCase {
    func testCivilDateParsingAndArithmetic() throws {
        let date = try XCTUnwrap(CivilDate("2026-02-28"))
        XCTAssertEqual(date.description, "2026-02-28")
        XCTAssertEqual(date.adding(days: 1).description, "2026-03-01")
        XCTAssertEqual(date.adding(months: 1).description, "2026-03-28")
        XCTAssertEqual(CivilDate("2026-01-31")!.adding(months: 1).description, "2026-02-28")
        XCTAssertEqual(CivilDate("2026-01-31")!.adding(months: 2).description, "2026-03-31")
        XCTAssertEqual(CivilDate("2026-01-03")!.startOfWeek(firstWeekday: 2).description, "2025-12-29")
        XCTAssertEqual(CivilDate("2026-02-01")!.monthKey, "2026-02")
        XCTAssertEqual(CivilDate("2026-02-15")!.lastDayOfMonth.description, "2026-02-28")
        XCTAssertTrue(CivilDate("2026-01-05")! < CivilDate("2026-01-06")!)
        XCTAssertNil(CivilDate("2026-02-30"))
        XCTAssertNil(CivilDate("2026-13-01"))
        XCTAssertNil(CivilDate("2026-2-1"))
        XCTAssertNil(CivilDate(""))
    }

    func testCivilDateCodableRoundTrip() throws {
        struct Wrapper: Codable, Equatable { var day: CivilDate? }
        let original = Wrapper(day: CivilDate("2026-01-05"))
        let data = try VeyoraJSON.encoder().encode(original)
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"day":"2026-01-05"}"#)
        let decoded = try VeyoraJSON.decoder().decode(Wrapper.self, from: data)
        XCTAssertEqual(decoded, original)

        XCTAssertThrowsError(try VeyoraJSON.decoder().decode(Wrapper.self, from: Data(#"{"day":16800}"#.utf8)))
    }

    func testVersionStampOrdering() {
        let a2 = VersionStamp(deviceId: "11111111-1111-4111-8111-111111111111", counter: 2)
        let b2 = VersionStamp(deviceId: "22222222-2222-4222-8222-222222222222", counter: 2)
        let a3 = VersionStamp(deviceId: a2.deviceId, counter: 3)

        XCTAssertLessThan(a2, b2)
        XCTAssertGreaterThan(a3, b2)
        XCTAssertTrue(VersionStamp.concurrent(a2, b2))
        XCTAssertFalse(VersionStamp.concurrent(a2, a3))
        XCTAssertEqual(VersionStamp.compare(a2, a2), 0)
    }

    func testLogicalClockObservesRemoteStamps() {
        let clock = LogicalClock(deviceId: "11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(clock.tick().counter, 1)
        clock.observe(VersionStamp(deviceId: "22222222-2222-4222-8222-222222222222", counter: 9))
        XCTAssertEqual(clock.tick().counter, 10)
    }

    func testNormalizeTitle() {
        XCTAssertEqual(NormalizeTitle.apply("  Hades  "), "hades")
        XCTAssertEqual(NormalizeTitle.apply("HADES\t II"), "hades ii")
        XCTAssertEqual(NormalizeTitle.apply("Outer\u{3000}Wilds"), "outer wilds")
        XCTAssertEqual(NormalizeTitle.apply(""), "")
    }

    func testDomainFixturesRoundTrip() throws {
        for name in ["game.steam.imported.json", "game.local.completed.json"] {
            let game = try Fixtures.decode(Game.self, "domain/\(name)")
            XCTAssertEqual(game.normalizedTitle, NormalizeTitle.apply(game.title))
            XCTAssertTrue(GameValidator.validate(game).isEmpty, "\(name): \(GameValidator.validate(game))")
            let roundTripped = try VeyoraJSON.decoder().decode(
                Game.self, from: VeyoraJSON.encoder().encode(game)
            )
            XCTAssertEqual(roundTripped, game)
        }
        for name in ["play-session.basic.json", "play-session.timed.json"] {
            let session = try Fixtures.decode(PlaySession.self, "domain/\(name)")
            XCTAssertTrue(SessionValidator.validate(session).isEmpty)
            let roundTripped = try VeyoraJSON.decoder().decode(
                PlaySession.self, from: VeyoraJSON.encoder().encode(session)
            )
            XCTAssertEqual(roundTripped, session)
        }
    }

    func testGameValidationRejectsBadRecords() {
        var game = Game(title: "Hades", platformNames: ["Steam"], status: .playing)
        XCTAssertTrue(GameValidator.validate(game).isEmpty)

        game.title = "   "
        XCTAssertFalse(GameValidator.validate(game).isEmpty)

        game = Game(title: "Hades", platformNames: ["Steam"], rating: 8.3)
        XCTAssertTrue(GameValidator.validate(game).contains { $0.field == "rating" })

        game = Game(title: "Hades", platformNames: ["Steam"], status: .completed)
        XCTAssertTrue(GameValidator.validate(game).contains { $0.field == "completedAt" })

        game = Game(source: .steam, sourceGameId: nil, title: "Hades", platformNames: ["Steam"])
        XCTAssertTrue(GameValidator.validate(game).contains { $0.field == "sourceGameId" })

        game = Game(title: "Hades", platformNames: ["Steam"], importedPlaytimeSeconds: 60)
        XCTAssertTrue(GameValidator.validate(game).contains { $0.field == "importedPlaytimeSeconds" })
    }

    func testSessionValidation() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var session = PlaySession(
            gameId: UUID().uuidString.lowercased(),
            playedOn: CivilDate("2026-01-05")!,
            durationSeconds: 3600
        )
        XCTAssertTrue(SessionValidator.validate(session).isEmpty)

        session.durationSeconds = 0
        XCTAssertTrue(SessionValidator.validate(session).contains { $0.field == "durationSeconds" })

        session = PlaySession(gameId: session.gameId, playedOn: CivilDate("2026-01-05")!, durationSeconds: 600)
        session.startedAt = start
        session.endedAt = start
        XCTAssertTrue(SessionValidator.validate(session).contains { $0.field == "endedAt" })

        session = PlaySession(gameId: session.gameId, playedOn: CivilDate("2026-01-05")!, durationSeconds: 600)
        session.endedAt = start
        XCTAssertTrue(SessionValidator.validate(session).contains { $0.field == "startedAt" })
    }

    func testJSONValueKeepsIntegers() throws {
        let value = JSONValue.object(["seconds": .number(3600), "rating": .number(8.5), "name": .string("Hades")])
        let data = try VeyoraJSON.encoder().encode(value)
        let text = String(data: data, encoding: .utf8)!
        XCTAssertTrue(text.contains("\"seconds\":3600"), text)
        XCTAssertTrue(text.contains("\"rating\":8.5"), text)
        let decoded = try VeyoraJSON.decoder().decode(JSONValue.self, from: data)
        XCTAssertEqual(decoded, value)
    }

    func testEntityRecordTypedRoundTrip() throws {
        let game = Game(
            title: "Hades",
            platformNames: ["Steam"],
            status: .playing,
            rating: 8.5,
            tags: ["roguelike"],
            notes: "好游戏"
        )
        let record = EntityRecord(game: game)
        let decoded = try record.game()
        XCTAssertEqual(decoded.title, "Hades")
        XCTAssertEqual(decoded.rating, 8.5)
        XCTAssertEqual(decoded.notes, "好游戏")
        XCTAssertEqual(decoded.fieldVersions, game.fieldVersions)

        let session = PlaySession(
            gameId: game.id,
            playedOn: CivilDate("2026-01-05")!,
            durationSeconds: 1800,
            note: "第一次"
        )
        let sessionRecord = EntityRecord(session: session)
        XCTAssertEqual(try sessionRecord.session().durationSeconds, 1800)
    }
}
