import XCTest
@testable import VeyoraCore

private struct DashboardDatasetFile: Decodable {
    let games: [Game]
    let sessions: [PlaySession]
}

private struct DashboardExpectedFile: Decodable {
    let today: String
}

final class StatsDashboardTests: XCTestCase {
    private var dataset: StatsDataset!
    private var today: CivilDate!

    override func setUpWithError() throws {
        let file = try Fixtures.decode(DashboardDatasetFile.self, "stats/dataset.json")
        dataset = StatsDataset(games: file.games, sessions: file.sessions)
        let expected = try Fixtures.decode(DashboardExpectedFile.self, "stats/expected.json")
        today = try XCTUnwrap(CivilDate(expected.today))
    }

    func testDashboardReusesTheSameNumbersAsIndividualFunctions() throws {
        let dashboard = Statistics.dashboard(dataset, preset: .last30, granularity: .day, today: today)
        XCTAssertEqual(dashboard.summary, Statistics.summarize(dataset))
        XCTAssertEqual(dashboard.ranking, Statistics.ranking(dataset))
        XCTAssertEqual(dashboard.platforms, Statistics.platformRanking(dataset))
        XCTAssertEqual(dashboard.statuses, Statistics.statusDistribution(dataset))
        XCTAssertEqual(dashboard.tagGroups, Statistics.groupByTag(dataset))
        XCTAssertEqual(dashboard.genreGroups, Statistics.groupByGenre(dataset))
        XCTAssertEqual(dashboard.yearGroups, Statistics.groupByReleaseYear(dataset))
        XCTAssertEqual(dashboard.streaks, Statistics.streaks(dataset, today: today))

        let period = Statistics.periodTotals(dataset, range: dashboard.range)
        XCTAssertEqual(dashboard.period, period)
        XCTAssertEqual(dashboard.rangeHasSessions, period.sessions > 0)
        XCTAssertEqual(dashboard.emptyState, Statistics.emptyState(dataset))
    }

    func testComparisonIsOnlyProvidedForBoundedRanges() throws {
        let bounded = Statistics.dashboard(dataset, preset: .last30, today: today)
        let comparison = try XCTUnwrap(bounded.comparison)
        XCTAssertEqual(
            comparison.current,
            Statistics.periodTotals(dataset, range: bounded.range)
        )
        XCTAssertEqual(comparison.previous.sessions >= 0, true)

        let all = Statistics.dashboard(dataset, preset: .all, today: today)
        XCTAssertNil(all.comparison)
        XCTAssertNotNil(all.range.from)
        XCTAssertNotNil(all.range.to)
    }

    func testHugeRangeCoarsensTheTrendWithAWarning() throws {
        let oldSession = PlaySession(
            gameId: dataset.games.first!.id,
            playedOn: today.adding(days: -900),
            durationSeconds: 600,
            createdAt: Date(),
            updatedAt: Date()
        )
        var large = dataset!
        large.sessions.append(oldSession)

        let dashboard = Statistics.dashboard(large, preset: .all, granularity: .day, today: today)
        XCTAssertEqual(dashboard.effectiveGranularity, .week)
        XCTAssertTrue(dashboard.warnings.contains { $0.contains("按周") })
        XCTAssertLessThan(dashboard.trend.count, 300)
    }

    func testHeatmapShowsTheSameWindowForNarrowRanges() {
        let recent = Statistics.dashboard(dataset, preset: .last30, today: today)
        XCTAssertGreaterThanOrEqual(recent.heatmap.weeks.count, 53)
        XCTAssertLessThanOrEqual(recent.heatmap.end, today.adding(days: 7))
    }

    func testHeatmapIsCappedToTheLast53Weeks() throws {
        let oldSession = PlaySession(
            gameId: dataset.games.first!.id,
            playedOn: today.adding(days: -500),
            durationSeconds: 600,
            createdAt: Date(),
            updatedAt: Date()
        )
        var large = dataset!
        large.sessions.append(oldSession)

        let dashboard = Statistics.dashboard(large, preset: .all, today: today)
        // The grid is padded to whole weeks, so allow up to six days on each side.
        XCTAssertGreaterThanOrEqual(dashboard.heatmap.start, today.adding(days: -378))
        XCTAssertLessThanOrEqual(dashboard.heatmap.end, today.adding(days: 7))
        XCTAssertLessThanOrEqual(dashboard.heatmap.weeks.count, 54)
    }

    func testBacklogUsesMonthlyBucketsForLongRanges() {
        let dashboard = Statistics.dashboard(dataset, preset: .thisYear, today: today)
        // The fixture year is longer than 180 days.
        XCTAssertFalse(dashboard.backlog.isEmpty)
        XCTAssertLessThanOrEqual(dashboard.backlog.count, 13)
    }

    func testEmptyAndImportedOnlyStates() {
        let empty = Statistics.dashboard(StatsDataset(), preset: .last30, today: today)
        XCTAssertTrue(empty.emptyState.noGames)
        XCTAssertFalse(empty.rangeHasSessions)

        let importedGame = Game(
            source: .steam,
            sourceGameId: "1",
            title: "Imported",
            status: .backlog,
            importedPlaytimeSeconds: 7200
        )
        let importedOnly = Statistics.dashboard(
            StatsDataset(games: [importedGame], sessions: []),
            preset: .last30,
            today: today
        )
        XCTAssertTrue(importedOnly.emptyState.onlyImported)
        XCTAssertFalse(importedOnly.emptyState.canShowDateStats)
        XCTAssertFalse(importedOnly.rangeHasSessions)
        XCTAssertEqual(importedOnly.summary.totalImportedSeconds, 7200)
    }

    func testPresetLabelsAndRanges() {
        XCTAssertEqual(StatsRangePreset.last7.range(today: today).dayCount, 7)
        XCTAssertEqual(StatsRangePreset.last30.range(today: today).dayCount, 30)
        XCTAssertEqual(StatsRangePreset.thisMonth.range(today: today).from, today.startOfMonth)
        XCTAssertEqual(StatsRangePreset.thisYear.range(today: today).from, today.startOfYear)
        XCTAssertTrue(StatsRangePreset.all.range(today: today).dayCount == nil)
        XCTAssertEqual(StatsRangePreset.allCases.map(\.label).count, 6)
    }
}
