import XCTest
@testable import VeyoraCore

private struct StatsDatasetFile: Decodable {
    let games: [Game]
    let sessions: [PlaySession]
}

private struct StatsExpectation: Decodable {
    struct Summary: Decodable {
        let gameCount: Int
        let sessionCount: Int
        let deletedSessionCount: Int
        let orphanSessions: Int
        let totalLocalSeconds: Int64
        let totalImportedSeconds: Int64
        let totalSeconds: Int64
        let averageSessionSeconds: Int64
        let longestSessionSeconds: Int64
        let firstPlayedOn: String
        let lastPlayedOn: String
        let activeDays: Int
        let completedCount: Int
        let completionRate: Double
        let backlogCount: Int
        let playingCount: Int
    }

    struct Range: Decodable {
        let from: String
        let to: String
    }

    struct Point: Decodable {
        let key: String
        let seconds: Int64
        let sessions: Int
        let gameCount: Int
    }

    struct Trend: Decodable {
        let range: Range
        let points: [Point]
    }

    struct Heatmap: Decodable {
        let range: Range
        let start: String
        let end: String
        let maxSeconds: Int64
        let totalSeconds: Int64
        let days: [String: Int64]
    }

    struct Streaks: Decodable {
        let current: Int
        let currentStart: String
        let longest: Int
        let longestStart: String
        let longestEnd: String
    }

    struct Rank: Decodable {
        let gameId: String
        let totalSeconds: Int64
    }

    struct Platform: Decodable {
        let platform: String
        let localSeconds: Int64
        let importedSeconds: Int64
        let totalSeconds: Int64
        let sessions: Int
        let games: Int
    }

    struct Group: Decodable {
        let key: String
        let seconds: Int64
        let gameCount: Int?
    }

    struct Status: Decodable {
        let status: String
        let count: Int
    }

    struct Period: Decodable {
        let from: String
        let to: String
        let localSeconds: Int64
        let importedSeconds: Int64
        let totalSeconds: Int64
        let sessions: Int
        let activeDays: Int
        let gamesPlayed: Int
        let completed: Int
        let added: Int
    }

    struct Comparison: Decodable {
        let current: Period
        let previous: Period
        let secondsDelta: Int64
        let sessionsDelta: Int
        let secondsChange: Double
        let sessionsChange: Double
    }

    struct Backlog: Decodable {
        struct Point: Decodable {
            let date: String
            let backlog: Int
            let completed: Int
        }
        let range: Range
        let points: [Point]
    }

    struct EmptyState: Decodable {
        let noGames: Bool
        let noSessions: Bool
        let onlyImported: Bool
        let canShowDateStats: Bool
    }

    let today: String
    let summary: Summary
    let trendDay: Trend
    let trendMonth: Trend
    let heatmap: Heatmap
    let streaks: Streaks
    let ranking: [Rank]
    let recentlyPlayed: [String]
    let platformRanking: [Platform]
    let tagGroups: [Group]
    let genreGroups: [Group]
    let releaseYearGroups: [Group]
    let statusDistribution: [Status]
    let periodComparison: Comparison
    let backlogSeries: Backlog
    let emptyState: EmptyState
}

final class StatsFixtureTests: XCTestCase {
    private var dataset: StatsDataset!
    private var expected: StatsExpectation!
    private var today: CivilDate!

    override func setUpWithError() throws {
        let file = try Fixtures.decode(StatsDatasetFile.self, "stats/dataset.json")
        dataset = StatsDataset(games: file.games, sessions: file.sessions)
        expected = try Fixtures.decode(StatsExpectation.self, "stats/expected.json")
        today = try XCTUnwrap(CivilDate(expected.today))
    }

    func testSummaryMatchesFixture() {
        let summary = Statistics.summarize(dataset)
        XCTAssertEqual(summary.gameCount, expected.summary.gameCount)
        XCTAssertEqual(summary.sessionCount, expected.summary.sessionCount)
        XCTAssertEqual(summary.deletedSessionCount, expected.summary.deletedSessionCount)
        XCTAssertEqual(summary.orphanSessions, expected.summary.orphanSessions)
        XCTAssertEqual(summary.totalLocalSeconds, expected.summary.totalLocalSeconds)
        XCTAssertEqual(summary.totalImportedSeconds, expected.summary.totalImportedSeconds)
        XCTAssertEqual(summary.totalSeconds, expected.summary.totalSeconds)
        XCTAssertEqual(summary.averageSessionSeconds, expected.summary.averageSessionSeconds)
        XCTAssertEqual(summary.longestSessionSeconds, expected.summary.longestSessionSeconds)
        XCTAssertEqual(summary.firstPlayedOn?.description, expected.summary.firstPlayedOn)
        XCTAssertEqual(summary.lastPlayedOn?.description, expected.summary.lastPlayedOn)
        XCTAssertEqual(summary.activeDays, expected.summary.activeDays)
        XCTAssertEqual(summary.completedCount, expected.summary.completedCount)
        XCTAssertEqual(summary.completionRate, expected.summary.completionRate, accuracy: 1e-9)
        XCTAssertEqual(summary.backlogCount, expected.summary.backlogCount)
        XCTAssertEqual(summary.playingCount, expected.summary.playingCount)
    }

    func testTrendsMatchFixture() throws {
        try assertTrend(expected.trendDay, granularity: .day, label: "day")
        try assertTrend(expected.trendMonth, granularity: .month, label: "month")
    }

    private func assertTrend(_ expectation: StatsExpectation.Trend, granularity: StatsGranularity, label: String) throws {
        let range = CivilDateRange(
            from: try XCTUnwrap(CivilDate(expectation.range.from)),
            to: try XCTUnwrap(CivilDate(expectation.range.to))
        )
        let buckets = try Statistics.trend(dataset, granularity: granularity, range: range, today: today)
        XCTAssertEqual(buckets.count, expectation.points.count, "\(label) bucket count")
        for (bucket, point) in zip(buckets, expectation.points) {
            XCTAssertEqual(bucket.key, point.key, "\(label) key")
            XCTAssertEqual(bucket.seconds, point.seconds, "\(label) seconds")
            XCTAssertEqual(bucket.sessions, point.sessions, "\(label) sessions")
            XCTAssertEqual(bucket.gameCount, point.gameCount, "\(label) games")
        }
    }

    func testHeatmapAndStreaks() throws {
        let range = CivilDateRange(
            from: try XCTUnwrap(CivilDate(expected.heatmap.range.from)),
            to: try XCTUnwrap(CivilDate(expected.heatmap.range.to))
        )
        let heatmap = try Statistics.heatmap(dataset, range: range, today: today)
        XCTAssertEqual(heatmap.start.description, expected.heatmap.start)
        XCTAssertEqual(heatmap.end.description, expected.heatmap.end)
        XCTAssertEqual(heatmap.maxSeconds, expected.heatmap.maxSeconds)
        XCTAssertEqual(heatmap.totalSeconds, expected.heatmap.totalSeconds)
        XCTAssertEqual(heatmap.weeks.count, Int((heatmap.end.unixDay - heatmap.start.unixDay) / 7) + 1)
        var seen: [String: Int64] = [:]
        for week in heatmap.weeks {
            XCTAssertEqual(week.count, 7)
            for day in week { seen[day.date.description] = day.seconds }
        }
        for (date, seconds) in expected.heatmap.days {
            XCTAssertEqual(seen[date], seconds, "heatmap \(date)")
        }

        let streaks = Statistics.streaks(dataset, today: today)
        XCTAssertEqual(streaks.current, expected.streaks.current)
        XCTAssertEqual(streaks.longest, expected.streaks.longest)
        XCTAssertEqual(streaks.currentStart?.description, expected.streaks.currentStart)
        XCTAssertEqual(streaks.longestStart?.description, expected.streaks.longestStart)
        XCTAssertEqual(streaks.longestEnd?.description, expected.streaks.longestEnd)
    }

    func testRankingsAndGroups() throws {
        let ranking = Statistics.ranking(dataset)
        XCTAssertEqual(ranking.count, expected.ranking.count)
        for (actual, want) in zip(ranking, expected.ranking) {
            XCTAssertEqual(actual.gameId, want.gameId)
            XCTAssertEqual(actual.totalSeconds, want.totalSeconds)
        }

        let recent = Statistics.recentlyPlayed(dataset).map(\.gameId)
        XCTAssertEqual(recent, expected.recentlyPlayed)

        let platforms = Statistics.platformRanking(dataset)
        XCTAssertEqual(platforms.count, expected.platformRanking.count)
        for (actual, want) in zip(platforms, expected.platformRanking) {
            XCTAssertEqual(actual.platform, want.platform)
            XCTAssertEqual(actual.localSeconds, want.localSeconds)
            XCTAssertEqual(actual.importedSeconds, want.importedSeconds)
            XCTAssertEqual(actual.totalSeconds, want.totalSeconds)
            XCTAssertEqual(actual.sessions, want.sessions)
            XCTAssertEqual(actual.games, want.games)
        }

        assertGroups(Statistics.groupByTag(dataset), expected.tagGroups, "tags")
        assertGroups(Statistics.groupByGenre(dataset), expected.genreGroups, "genres")
        assertGroups(Statistics.groupByReleaseYear(dataset), expected.releaseYearGroups, "years")

        let statuses = Statistics.statusDistribution(dataset)
        XCTAssertEqual(statuses.count, expected.statusDistribution.count)
        for (actual, want) in zip(statuses, expected.statusDistribution) {
            XCTAssertEqual(actual.status.rawValue, want.status)
            XCTAssertEqual(actual.count, want.count)
        }
    }

    private func assertGroups(_ actual: [StatsGroup], _ expectedGroups: [StatsExpectation.Group], _ label: String) {
        XCTAssertEqual(actual.count, expectedGroups.count, "\(label) count")
        for (group, want) in zip(actual, expectedGroups) {
            XCTAssertEqual(group.key, want.key, "\(label) key")
            XCTAssertEqual(group.seconds, want.seconds, "\(label) seconds")
            if let wantGameCount = want.gameCount, wantGameCount != 0 {
                XCTAssertEqual(group.gameCount, wantGameCount, "\(label) gameCount")
            }
        }
    }

    func testPeriodComparison() throws {
        let current = CivilDateRange(
            from: try XCTUnwrap(CivilDate(expected.periodComparison.current.from)),
            to: try XCTUnwrap(CivilDate(expected.periodComparison.current.to))
        )
        let previous = CivilDateRange(
            from: try XCTUnwrap(CivilDate(expected.periodComparison.previous.from)),
            to: try XCTUnwrap(CivilDate(expected.periodComparison.previous.to))
        )
        let comparison = Statistics.comparePeriods(dataset, current: current, previous: previous)
        assertPeriod(comparison.current, expected.periodComparison.current, "current")
        assertPeriod(comparison.previous, expected.periodComparison.previous, "previous")
        XCTAssertEqual(comparison.secondsDelta, expected.periodComparison.secondsDelta)
        XCTAssertEqual(comparison.sessionsDelta, expected.periodComparison.sessionsDelta)
        XCTAssertEqual(comparison.secondsChange, expected.periodComparison.secondsChange, accuracy: 1e-9)
        XCTAssertEqual(comparison.sessionsChange, expected.periodComparison.sessionsChange, accuracy: 1e-9)

        let computedPrevious = try Statistics.previousPeriod(current)
        XCTAssertEqual(computedPrevious.from?.description, previous.from?.description)
        XCTAssertEqual(computedPrevious.to?.description, previous.to?.description)
    }

    private func assertPeriod(_ actual: PeriodTotals, _ want: StatsExpectation.Period, _ label: String) {
        XCTAssertEqual(actual.localSeconds, want.localSeconds, "\(label) local")
        XCTAssertEqual(actual.importedSeconds, want.importedSeconds, "\(label) imported")
        XCTAssertEqual(actual.totalSeconds, want.totalSeconds, "\(label) total")
        XCTAssertEqual(actual.sessions, want.sessions, "\(label) sessions")
        XCTAssertEqual(actual.activeDays, want.activeDays, "\(label) activeDays")
        XCTAssertEqual(actual.gamesPlayed, want.gamesPlayed, "\(label) gamesPlayed")
        XCTAssertEqual(actual.completed, want.completed, "\(label) completed")
        XCTAssertEqual(actual.added, want.added, "\(label) added")
    }

    func testBacklogSeries() throws {
        let range = CivilDateRange(
            from: try XCTUnwrap(CivilDate(expected.backlogSeries.range.from)),
            to: try XCTUnwrap(CivilDate(expected.backlogSeries.range.to))
        )
        let points = try Statistics.backlogSeries(dataset, granularity: .month, range: range, today: today)
        XCTAssertEqual(points.count, expected.backlogSeries.points.count)
        for (point, want) in zip(points, expected.backlogSeries.points) {
            XCTAssertEqual(point.date.description, want.date)
            XCTAssertEqual(point.backlog, want.backlog)
            XCTAssertEqual(point.completed, want.completed)
        }
    }

    func testEmptyState() {
        let empty = Statistics.emptyState(StatsDataset())
        XCTAssertTrue(empty.noGames)
        XCTAssertTrue(empty.noSessions)
        XCTAssertFalse(empty.canShowDateStats)

        let importedOnly = Statistics.emptyState(StatsDataset(games: dataset.games.filter { $0.importedPlaytimeSeconds > 0 }))
        XCTAssertFalse(importedOnly.noGames)
        XCTAssertTrue(importedOnly.noSessions)
        XCTAssertTrue(importedOnly.onlyImported)

        let state = Statistics.emptyState(dataset)
        XCTAssertEqual(state.noGames, expected.emptyState.noGames)
        XCTAssertEqual(state.noSessions, expected.emptyState.noSessions)
        XCTAssertEqual(state.onlyImported, expected.emptyState.onlyImported)
        XCTAssertEqual(state.canShowDateStats, expected.emptyState.canShowDateStats)
    }
}
