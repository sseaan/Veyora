import Foundation

/// Dashboard statistics, ported from `internal/stats` so both clients agree on
/// every number. Rules:
/// - only manually recorded sessions feed date-aware metrics;
/// - imported platform playtime is reported separately and never invents a date;
/// - deleted records and orphaned sessions are excluded.
public enum StatsGranularity: String, CaseIterable, Sendable {
    case day, week, month, year
}

public struct StatsSummary: Sendable, Equatable {
    public var gameCount = 0
    public var deletedGameCount = 0
    public var sessionCount = 0
    public var deletedSessionCount = 0
    public var orphanSessions = 0
    public var totalLocalSeconds: Int64 = 0
    public var totalImportedSeconds: Int64 = 0
    public var totalSeconds: Int64 = 0
    public var averageSessionSeconds: Int64 = 0
    public var longestSessionSeconds: Int64 = 0
    public var firstPlayedOn: CivilDate?
    public var lastPlayedOn: CivilDate?
    public var activeDays = 0
    public var completedCount = 0
    public var completionRate: Double = 0
    public var backlogCount = 0
    public var playingCount = 0
    public var pausedCount = 0
    public var droppedCount = 0
}

public struct StatsBucket: Sendable, Equatable {
    public var key: String
    public var start: CivilDate
    public var end: CivilDate
    public var seconds: Int64
    public var sessions: Int
    public var gameIds: [String]
    public var gameCount: Int
}

public struct HeatmapDay: Sendable, Equatable {
    public var date: CivilDate
    public var seconds: Int64 = 0
    public var sessions: Int = 0
}

public struct StatsHeatmap: Sendable, Equatable {
    public var start: CivilDate
    public var end: CivilDate
    public var weeks: [[HeatmapDay]]
    public var maxSeconds: Int64
    public var totalSeconds: Int64
}

public struct StatsStreaks: Sendable, Equatable {
    public var current = 0
    public var currentStart: CivilDate?
    public var longest = 0
    public var longestStart: CivilDate?
    public var longestEnd: CivilDate?
}

public struct GamePlaySummary: Sendable, Identifiable, Equatable {
    public var gameId: String
    public var title: String
    public var status: GameStatus
    public var importedSeconds: Int64
    public var localSeconds: Int64
    public var totalSeconds: Int64
    public var sessionCount: Int
    public var lastPlayedOn: CivilDate?
    public var platforms: [String]
    public var tags: [String]
    public var genres: [String]
    public var releaseYear: Int?

    public var id: String { gameId }
}

public struct PlatformTotal: Sendable, Identifiable, Equatable {
    public var platform: String
    public var localSeconds: Int64
    public var importedSeconds: Int64
    public var totalSeconds: Int64
    public var sessions: Int
    public var games: Int

    public var id: String { platform }
}

public struct StatsGroup: Sendable, Identifiable, Equatable {
    public var key: String
    public var seconds: Int64
    public var importedSeconds: Int64
    public var localSeconds: Int64
    public var sessions: Int
    public var gameCount: Int

    public var id: String { key }
}

public struct StatusGroup: Sendable, Identifiable, Equatable {
    public var status: GameStatus
    public var count: Int
    public var sessions: Int
    public var seconds: Int64

    public var id: String { status.rawValue }
}

public struct PeriodTotals: Sendable, Equatable {
    public var from: CivilDate
    public var to: CivilDate
    public var localSeconds: Int64 = 0
    public var importedSeconds: Int64 = 0
    public var totalSeconds: Int64 = 0
    public var sessions = 0
    public var activeDays = 0
    public var gamesPlayed = 0
    public var completed = 0
    public var added = 0
}

public struct PeriodComparison: Sendable, Equatable {
    public var current: PeriodTotals
    public var previous: PeriodTotals
    public var secondsDelta: Int64
    public var sessionsDelta: Int
    public var secondsChange: Double
    public var sessionsChange: Double
}

public struct BacklogPoint: Sendable, Equatable {
    public var date: CivilDate
    public var backlog: Int
    public var completed: Int
}

public struct StatsEmptyState: Sendable, Equatable {
    public var noGames: Bool
    public var noSessions: Bool
    public var onlyImported: Bool
    public var canShowDateStats: Bool
}

public struct StatsDataset: Sendable {
    public var games: [Game]
    public var sessions: [PlaySession]

    public init(games: [Game] = [], sessions: [PlaySession] = []) {
        self.games = games
        self.sessions = sessions
    }
}

// MARK: - Internal view

private struct StatsView {
    var games: [String: Game] = [:]
    var sessions: [PlaySession] = []
    var sessionsByGame: [String: [PlaySession]] = [:]
    var orphanSessions = 0
    var deletedSessions = 0

    init(dataset: StatsDataset) {
        for game in dataset.games where !game.isDeleted {
            games[game.id] = game
        }
        for session in dataset.sessions {
            if session.isDeleted {
                deletedSessions += 1
                continue
            }
            guard games[session.gameId] != nil else {
                orphanSessions += 1
                continue
            }
            sessions.append(session)
            sessionsByGame[session.gameId, default: []].append(session)
        }
        sessions.sort {
            if $0.playedOn != $1.playedOn { return $0.playedOn < $1.playedOn }
            return $0.id < $1.id
        }
    }
}

public enum Statistics {
    public static let unknownPlatform = "Unspecified"

    // MARK: - Summary

    public static func summarize(_ dataset: StatsDataset) -> StatsSummary {
        let view = StatsView(dataset: dataset)
        var summary = StatsSummary(
            gameCount: view.games.count,
            sessionCount: view.sessions.count,
            deletedSessionCount: view.deletedSessions,
            orphanSessions: view.orphanSessions
        )
        var days = Set<CivilDate>()
        for game in view.games.values {
            summary.totalImportedSeconds += game.importedPlaytimeSeconds
            switch game.status {
            case .completed: summary.completedCount += 1
            case .backlog: summary.backlogCount += 1
            case .playing: summary.playingCount += 1
            case .paused: summary.pausedCount += 1
            case .dropped: summary.droppedCount += 1
            }
        }
        for session in view.sessions {
            summary.totalLocalSeconds += session.durationSeconds
            summary.longestSessionSeconds = max(summary.longestSessionSeconds, session.durationSeconds)
            days.insert(session.playedOn)
            if summary.firstPlayedOn == nil || session.playedOn < summary.firstPlayedOn! {
                summary.firstPlayedOn = session.playedOn
            }
            if summary.lastPlayedOn == nil || session.playedOn > summary.lastPlayedOn! {
                summary.lastPlayedOn = session.playedOn
            }
        }
        summary.totalSeconds = summary.totalLocalSeconds + summary.totalImportedSeconds
        if summary.sessionCount > 0 {
            summary.averageSessionSeconds = summary.totalLocalSeconds / Int64(summary.sessionCount)
        }
        summary.activeDays = days.count
        if summary.gameCount > 0 {
            summary.completionRate = Double(summary.completedCount) / Double(summary.gameCount)
        }
        return summary
    }

    // MARK: - Trends

    public static func trend(
        _ dataset: StatsDataset,
        granularity: StatsGranularity,
        range: CivilDateRange,
        today: CivilDate,
        firstWeekday: Int = 2
    ) throws -> [StatsBucket] {
        let view = StatsView(dataset: dataset)
        let resolved = resolveRange(view, range, today)
        guard let from = resolved.from, let to = resolved.to else { return [] }
        guard from <= to else { throw StatsError.invalidRange }
        if let days = resolved.dayCount, days > 4000 { throw StatsError.rangeTooLarge }

        struct Agg {
            var seconds: Int64 = 0
            var sessions = 0
            var games = Set<String>()
        }
        var buckets: [String: Agg] = [:]
        var starts: [String: CivilDate] = [:]
        var ends: [String: CivilDate] = [:]
        var order: [String] = []

        func keys(for day: CivilDate) -> (String, CivilDate, CivilDate) {
            switch granularity {
            case .day:
                return (day.description, day, day)
            case .week:
                let start = day.startOfWeek(firstWeekday: firstWeekday)
                return (start.description, start, start.adding(days: 6))
            case .month:
                return (day.monthKey, day.startOfMonth, day.lastDayOfMonth)
            case .year:
                return (String(format: "%04d", day.year), day.startOfYear, CivilDate(year: day.year, month: 12, day: 31) ?? day)
            }
        }

        var cursor = bucketStart(from, granularity, firstWeekday)
        while cursor <= to {
            let (key, start, end) = keys(for: cursor)
            if buckets[key] == nil {
                buckets[key] = Agg()
                starts[key] = start
                ends[key] = end
                order.append(key)
            }
            cursor = nextBucket(cursor, granularity)
        }

        for session in view.sessions where resolved.contains(session.playedOn) {
            let (key, start, end) = keys(for: session.playedOn)
            var agg = buckets[key] ?? Agg()
            agg.seconds += session.durationSeconds
            agg.sessions += 1
            agg.games.insert(session.gameId)
            buckets[key] = agg
            if starts[key] == nil {
                starts[key] = start
                ends[key] = end
                order.append(key)
            }
        }

        return order.sorted { (starts[$0] ?? from) < (starts[$1] ?? from) }.map { key in
            let agg = buckets[key] ?? Agg()
            return StatsBucket(
                key: key,
                start: starts[key] ?? from,
                end: ends[key] ?? to,
                seconds: agg.seconds,
                sessions: agg.sessions,
                gameIds: agg.games.sorted(),
                gameCount: agg.games.count
            )
        }
    }

    private static func bucketStart(_ date: CivilDate, _ granularity: StatsGranularity, _ firstWeekday: Int) -> CivilDate {
        switch granularity {
        case .day: return date
        case .week: return date.startOfWeek(firstWeekday: firstWeekday)
        case .month: return date.startOfMonth
        case .year: return date.startOfYear
        }
    }

    private static func nextBucket(_ date: CivilDate, _ granularity: StatsGranularity) -> CivilDate {
        switch granularity {
        case .day: return date.adding(days: 1)
        case .week: return date.adding(days: 7)
        case .month: return date.adding(months: 1)
        case .year: return CivilDate(year: date.year + 1, month: 1, day: 1) ?? date
        }
    }

    // MARK: - Heatmap & streaks

    public static func heatmap(
        _ dataset: StatsDataset,
        range: CivilDateRange,
        today: CivilDate,
        firstWeekday: Int = 2
    ) throws -> StatsHeatmap {
        guard let from = range.from, let to = range.to else { throw StatsError.unboundedRange }
        guard from <= to else { throw StatsError.invalidRange }
        if let days = range.dayCount, days > 1500 { throw StatsError.rangeTooLarge }

        let view = StatsView(dataset: dataset)
        var byDay: [CivilDate: (seconds: Int64, sessions: Int)] = [:]
        for session in view.sessions where range.contains(session.playedOn) {
            var entry = byDay[session.playedOn] ?? (0, 0)
            entry.seconds += session.durationSeconds
            entry.sessions += 1
            byDay[session.playedOn] = entry
        }
        let start = from.startOfWeek(firstWeekday: firstWeekday)
        let end = to.startOfWeek(firstWeekday: firstWeekday).adding(days: 6)
        var weeks: [[HeatmapDay]] = []
        var total: Int64 = 0
        var maxSeconds: Int64 = 0
        var cursor = start
        while cursor <= end {
            var week: [HeatmapDay] = []
            for offset in 0..<7 {
                let day = cursor.adding(days: offset)
                let entry = byDay[day] ?? (0, 0)
                week.append(HeatmapDay(date: day, seconds: entry.seconds, sessions: entry.sessions))
                total += entry.seconds
                maxSeconds = max(maxSeconds, entry.seconds)
            }
            weeks.append(week)
            cursor = cursor.adding(days: 7)
        }
        return StatsHeatmap(start: start, end: end, weeks: weeks, maxSeconds: maxSeconds, totalSeconds: total)
    }

    public static func streaks(_ dataset: StatsDataset, today: CivilDate) -> StatsStreaks {
        let view = StatsView(dataset: dataset)
        var days = Set<Int64>()
        for session in view.sessions { days.insert(session.playedOn.unixDay) }
        var result = StatsStreaks()
        guard !days.isEmpty else { return result }
        let sorted = days.sorted()

        var runStart = sorted[0]
        var previous = sorted[0]
        func consider(_ start: Int64, _ end: Int64) {
            let length = Int(end - start) + 1
            if length > result.longest {
                result.longest = length
                result.longestStart = CivilDate.from(unixDay: start)
                result.longestEnd = CivilDate.from(unixDay: end)
            }
        }
        for day in sorted.dropFirst() {
            if day == previous + 1 {
                previous = day
                continue
            }
            consider(runStart, previous)
            runStart = day
            previous = day
        }
        consider(runStart, previous)

        let todayDay = today.unixDay
        var anchor = todayDay
        if !days.contains(anchor) {
            anchor = todayDay - 1
            if !days.contains(anchor) { return result }
        }
        var current = 0
        var day = anchor
        while days.contains(day) {
            current += 1
            day -= 1
        }
        result.current = current
        result.currentStart = CivilDate.from(unixDay: anchor - Int64(current) + 1)
        return result
    }

    // MARK: - Game summaries

    public static func gameSummaries(_ dataset: StatsDataset) -> [GamePlaySummary] {
        let view = StatsView(dataset: dataset)
        var summaries: [GamePlaySummary] = []
        for game in view.games.values {
            var summary = GamePlaySummary(
                gameId: game.id,
                title: game.title,
                status: game.status,
                importedSeconds: game.importedPlaytimeSeconds,
                localSeconds: 0,
                totalSeconds: 0,
                sessionCount: 0,
                lastPlayedOn: nil,
                platforms: game.platformNames,
                tags: game.tags,
                genres: game.genres,
                releaseYear: game.releaseYear
            )
            for session in view.sessionsByGame[game.id] ?? [] {
                summary.localSeconds += session.durationSeconds
                summary.sessionCount += 1
                if summary.lastPlayedOn == nil || session.playedOn > summary.lastPlayedOn! {
                    summary.lastPlayedOn = session.playedOn
                }
            }
            summary.totalSeconds = summary.localSeconds + summary.importedSeconds
            summaries.append(summary)
        }
        return summaries.sorted {
            if $0.totalSeconds != $1.totalSeconds { return $0.totalSeconds > $1.totalSeconds }
            if $0.title != $1.title { return $0.title < $1.title }
            return $0.gameId < $1.gameId
        }
    }

    public static func ranking(_ dataset: StatsDataset, limit: Int = 0) -> [GamePlaySummary] {
        let all = gameSummaries(dataset)
        return limit > 0 ? Array(all.prefix(limit)) : all
    }

    public static func recentlyPlayed(_ dataset: StatsDataset, limit: Int = 0) -> [GamePlaySummary] {
        var played = gameSummaries(dataset).filter { $0.lastPlayedOn != nil }
        played.sort {
            if $0.lastPlayedOn != $1.lastPlayedOn { return $0.lastPlayedOn! > $1.lastPlayedOn! }
            return $0.title < $1.title
        }
        return limit > 0 ? Array(played.prefix(limit)) : played
    }

    public static func platformRanking(_ dataset: StatsDataset) -> [PlatformTotal] {
        let view = StatsView(dataset: dataset)
        var totals: [String: PlatformTotal] = [:]
        var gamesByPlatform: [String: Set<String>] = [:]

        func total(_ name: String) -> PlatformTotal {
            let key = name.isEmpty ? unknownPlatform : name
            if var existing = totals[key] { return existing }
            let value = PlatformTotal(platform: key, localSeconds: 0, importedSeconds: 0, totalSeconds: 0, sessions: 0, games: 0)
            totals[key] = value
            gamesByPlatform[key] = []
            return value
        }

        for game in view.games.values where game.importedPlaytimeSeconds > 0 {
            let key = game.primaryPlatform.flatMap { $0.isEmpty ? nil : $0 } ?? unknownPlatform
            var entry = total(key)
            entry.importedSeconds += game.importedPlaytimeSeconds
            totals[key] = entry
            gamesByPlatform[key, default: []].insert(game.id)
        }
        for session in view.sessions {
            let name = session.platformName ?? view.games[session.gameId]?.primaryPlatform ?? ""
            let key = name.isEmpty ? unknownPlatform : name
            var entry = total(key)
            entry.localSeconds += session.durationSeconds
            entry.sessions += 1
            totals[key] = entry
            gamesByPlatform[key, default: []].insert(session.gameId)
        }
        return totals.values.map { entry in
            var copy = entry
            copy.totalSeconds = copy.localSeconds + copy.importedSeconds
            copy.games = gamesByPlatform[entry.platform]?.count ?? 0
            return copy
        }
        .sorted {
            if $0.totalSeconds != $1.totalSeconds { return $0.totalSeconds > $1.totalSeconds }
            return $0.platform < $1.platform
        }
    }

    // MARK: - Groups

    public static func groupByTag(_ dataset: StatsDataset) -> [StatsGroup] {
        group(dataset) { $0.tags }
    }

    public static func groupByGenre(_ dataset: StatsDataset) -> [StatsGroup] {
        group(dataset) { $0.genres }
    }

    public static func groupByReleaseYear(_ dataset: StatsDataset) -> [StatsGroup] {
        let view = StatsView(dataset: dataset)
        var totals: [String: StatsGroup] = [:]
        for game in view.games.values {
            guard let year = game.releaseYear else { continue }
            let key = String(year)
            var entry = totals[key] ?? StatsGroup(key: key, seconds: 0, importedSeconds: 0, localSeconds: 0, sessions: 0, gameCount: 0)
            entry.gameCount += 1
            entry.importedSeconds += game.importedPlaytimeSeconds
            for session in view.sessionsByGame[game.id] ?? [] {
                entry.localSeconds += session.durationSeconds
                entry.sessions += 1
            }
            entry.seconds = entry.localSeconds + entry.importedSeconds
            totals[key] = entry
        }
        return totals.values.sorted {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            return $0.key < $1.key
        }
    }

    private static func group(_ dataset: StatsDataset, by fields: (Game) -> [String]) -> [StatsGroup] {
        let view = StatsView(dataset: dataset)
        var totals: [String: StatsGroup] = [:]
        for game in view.games.values {
            for key in fields(game) {
                var entry = totals[key] ?? StatsGroup(key: key, seconds: 0, importedSeconds: 0, localSeconds: 0, sessions: 0, gameCount: 0)
                entry.gameCount += 1
                entry.importedSeconds += game.importedPlaytimeSeconds
                for session in view.sessionsByGame[game.id] ?? [] {
                    entry.localSeconds += session.durationSeconds
                    entry.sessions += 1
                }
                entry.seconds = entry.localSeconds + entry.importedSeconds
                totals[key] = entry
            }
        }
        return totals.values.sorted {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            return $0.key < $1.key
        }
    }

    public static func statusDistribution(_ dataset: StatsDataset) -> [StatusGroup] {
        let view = StatsView(dataset: dataset)
        var byStatus: [GameStatus: StatusGroup] = [:]
        for status in GameStatus.allCases {
            byStatus[status] = StatusGroup(status: status, count: 0, sessions: 0, seconds: 0)
        }
        for game in view.games.values {
            guard var entry = byStatus[game.status] else { continue }
            entry.count += 1
            entry.seconds += game.importedPlaytimeSeconds
            for session in view.sessionsByGame[game.id] ?? [] {
                entry.sessions += 1
                entry.seconds += session.durationSeconds
            }
            byStatus[game.status] = entry
        }
        return GameStatus.allCases.compactMap { byStatus[$0] }
    }

    // MARK: - Periods

    public static func periodTotals(_ dataset: StatsDataset, range: CivilDateRange) -> PeriodTotals {
        let view = StatsView(dataset: dataset)
        var totals = PeriodTotals(from: range.from ?? CivilDate.from(unixDay: 0), to: range.to ?? CivilDate.from(unixDay: 0))
        var days = Set<CivilDate>()
        var played = Set<String>()
        for game in view.games.values {
            let created = CivilDate(date: game.createdAt, calendar: utcCalendar)
            if range.contains(created) {
                totals.added += 1
                totals.importedSeconds += game.importedPlaytimeSeconds
            }
            if game.status == .completed, let completed = game.completedAt, range.contains(completed) {
                totals.completed += 1
            }
        }
        for session in view.sessions where range.contains(session.playedOn) {
            totals.localSeconds += session.durationSeconds
            totals.sessions += 1
            days.insert(session.playedOn)
            played.insert(session.gameId)
        }
        totals.totalSeconds = totals.localSeconds + totals.importedSeconds
        totals.activeDays = days.count
        totals.gamesPlayed = played.count
        return totals
    }

    public static func comparePeriods(_ dataset: StatsDataset, current: CivilDateRange, previous: CivilDateRange) -> PeriodComparison {
        let currentTotals = periodTotals(dataset, range: current)
        let previousTotals = periodTotals(dataset, range: previous)
        let secondsDelta = currentTotals.totalSeconds - previousTotals.totalSeconds
        let sessionsDelta = currentTotals.sessions - previousTotals.sessions
        return PeriodComparison(
            current: currentTotals,
            previous: previousTotals,
            secondsDelta: secondsDelta,
            sessionsDelta: sessionsDelta,
            secondsChange: previousTotals.totalSeconds > 0 ? Double(secondsDelta) / Double(previousTotals.totalSeconds) : 0,
            sessionsChange: previousTotals.sessions > 0 ? Double(sessionsDelta) / Double(previousTotals.sessions) : 0
        )
    }

    /// A full calendar month compares with the previous calendar month; a full
    /// calendar year with the previous year; anything else with the equally long
    /// range immediately before it.
    public static func previousPeriod(_ range: CivilDateRange) throws -> CivilDateRange {
        guard let from = range.from, let to = range.to else { throw StatsError.unboundedRange }
        if from == from.startOfMonth, to == from.lastDayOfMonth {
            let start = from.adding(months: -1)
            return CivilDateRange(from: start, to: start.lastDayOfMonth)
        }
        if from == from.startOfYear, to == (CivilDate(year: from.year, month: 12, day: 31) ?? from) {
            let start = CivilDate(year: from.year - 1, month: 1, day: 1)!
            return CivilDateRange(from: start, to: CivilDate(year: start.year, month: 12, day: 31))
        }
        let length = from.days(until: to) + 1
        let end = from.adding(days: -1)
        return CivilDateRange(from: end.adding(days: -(length - 1)), to: end)
    }

    public static func backlogSeries(
        _ dataset: StatsDataset,
        granularity: StatsGranularity,
        range: CivilDateRange,
        today: CivilDate,
        firstWeekday: Int = 2
    ) throws -> [BacklogPoint] {
        let view = StatsView(dataset: dataset)
        let resolved = resolveRange(view, range, today)
        guard let from = resolved.from, let to = resolved.to, from <= to else { throw StatsError.invalidRange }
        if let days = resolved.dayCount, days > 4000 { throw StatsError.rangeTooLarge }

        var points: [BacklogPoint] = []
        var cursor = bucketStart(from, granularity, firstWeekday)
        while cursor <= to {
            var reference = cursor
            switch granularity {
            case .day: reference = cursor
            case .week: reference = cursor.adding(days: 6)
            case .month: reference = cursor.lastDayOfMonth
            case .year: reference = CivilDate(year: cursor.year, month: 12, day: 31) ?? cursor
            }
            if reference > to { reference = to }
            var point = BacklogPoint(date: reference, backlog: 0, completed: 0)
            for game in view.games.values {
                let created = CivilDate(date: game.createdAt, calendar: utcCalendar)
                if created > reference { continue }
                if game.status != .backlog { continue }
                if let started = game.startedAt, started <= reference { continue }
                if let completed = game.completedAt, completed <= reference { continue }
                point.backlog += 1
            }
            for game in view.games.values {
                if let completed = game.completedAt, completed <= reference { point.completed += 1 }
            }
            points.append(point)
            cursor = nextBucket(cursor, granularity)
        }
        return points
    }

    public static func emptyState(_ dataset: StatsDataset) -> StatsEmptyState {
        let view = StatsView(dataset: dataset)
        var state = StatsEmptyState(
            noGames: view.games.isEmpty,
            noSessions: view.sessions.isEmpty,
            onlyImported: false,
            canShowDateStats: false
        )
        if state.noGames { return state }
        state.onlyImported = state.noSessions
        state.canShowDateStats = !state.noSessions
        return state
    }

    // MARK: - Named periods

    public static func range(for period: String, today: CivilDate) throws -> CivilDateRange {
        switch period {
        case "last7": return CivilDateRange(from: today.adding(days: -6), to: today)
        case "last30": return CivilDateRange(from: today.adding(days: -29), to: today)
        case "last90": return CivilDateRange(from: today.adding(days: -89), to: today)
        case "thisMonth": return CivilDateRange(from: today.startOfMonth, to: today.lastDayOfMonth)
        case "lastMonth":
            let start = today.startOfMonth.adding(months: -1)
            return CivilDateRange(from: start, to: start.lastDayOfMonth)
        case "thisYear":
            return CivilDateRange(from: today.startOfYear, to: CivilDate(year: today.year, month: 12, day: 31))
        case "lastYear":
            let start = CivilDate(year: today.year - 1, month: 1, day: 1)!
            return CivilDateRange(from: start, to: CivilDate(year: start.year, month: 12, day: 31))
        case "all":
            return CivilDateRange()
        default:
            throw StatsError.unknownPeriod(period)
        }
    }

    // MARK: - Helpers

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static func resolveRange(_ view: StatsView, _ range: CivilDateRange, _ today: CivilDate) -> CivilDateRange {
        var resolved = range
        if resolved.from == nil {
            resolved.from = view.sessions.map(\.playedOn).min() ?? today.adding(days: -29)
        }
        if resolved.to == nil {
            resolved.to = view.sessions.map(\.playedOn).max() ?? today
        }
        return resolved
    }
}

public enum StatsError: Error, LocalizedError, Sendable, Equatable {
    case invalidRange
    case unboundedRange
    case rangeTooLarge
    case unknownPeriod(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRange: return "结束日期早于开始日期"
        case .unboundedRange: return "该统计需要明确的时间范围"
        case .rangeTooLarge: return "时间范围过大，请缩小范围"
        case .unknownPeriod(let value): return "未知的时间范围 \(value)"
        }
    }
}

// MARK: - Dashboard

/// Range presets shared by both clients.
public enum StatsRangePreset: String, CaseIterable, Sendable {
    case last7, last30, last90, thisMonth, thisYear, all

    public var label: String {
        switch self {
        case .last7: return "近 7 天"
        case .last30: return "近 30 天"
        case .last90: return "近 90 天"
        case .thisMonth: return "本月"
        case .thisYear: return "今年"
        case .all: return "全部"
        }
    }

    public func range(today: CivilDate) -> CivilDateRange {
        (try? Statistics.range(for: rawValue, today: today)) ?? CivilDateRange()
    }
}

/// Everything the dashboard shows, computed once per range/granularity change so
/// the view never recomputes statistics on every render.
public struct StatsDashboard: Sendable, Equatable {
    public var preset: StatsRangePreset
    public var range: CivilDateRange
    public var granularity: StatsGranularity
    /// Granularity actually used for the trend (auto-coarsened on huge ranges).
    public var effectiveGranularity: StatsGranularity
    public var summary: StatsSummary
    public var period: PeriodTotals
    public var comparison: PeriodComparison?
    public var trend: [StatsBucket]
    public var heatmap: StatsHeatmap
    public var streaks: StatsStreaks
    public var ranking: [GamePlaySummary]
    public var platforms: [PlatformTotal]
    public var statuses: [StatusGroup]
    public var tagGroups: [StatsGroup]
    public var genreGroups: [StatsGroup]
    public var yearGroups: [StatsGroup]
    public var backlog: [BacklogPoint]
    public var emptyState: StatsEmptyState
    public var warnings: [String]

    public var rangeHasSessions: Bool { period.sessions > 0 }
    public var hasAnyPlaytime: Bool { summary.totalSeconds > 0 }
}

public extension Statistics {
    /// Builds the whole dashboard. Range caps are applied with a readable
    /// warning instead of an error, so the UI never fails to render.
    static func dashboard(
        _ dataset: StatsDataset,
        preset: StatsRangePreset = .last30,
        granularity: StatsGranularity = .day,
        today: CivilDate,
        firstWeekday: Int = 2
    ) -> StatsDashboard {
        var warnings: [String] = []
        var range = preset.range(today: today)
        let view = StatsView(dataset: dataset)
        if range.from == nil {
            range.from = view.sessions.first?.playedOn ?? today.adding(days: -29)
        }
        if range.to == nil {
            range.to = today
        }

        // Trend: coarsen and clamp so a huge "all" range cannot freeze the chart.
        var effective = granularity
        var trendRange = range
        let dayCount = max(1, trendRange.dayCount ?? 1)
        if effective == .day && dayCount > 120 {
            effective = .week
            warnings.append("范围较大，趋势已按周显示。")
        }
        if effective == .week && dayCount > 3000 {
            effective = .month
            warnings.append("范围很大，趋势已按月显示。")
        }
        if dayCount > 4000, let to = trendRange.to {
            trendRange.from = to.adding(days: -3999)
            warnings.append("趋势最多显示 4000 天，已截断。")
        }

        let trend = (try? trend(dataset, granularity: effective, range: trendRange, today: today, firstWeekday: firstWeekday)) ?? []

        // Heatmap: last 53 weeks, bounded by the selected range and today.
        let heatmapEnd = min(range.to ?? today, today)
        let heatmapStart = maxOf(
            heatmapEnd.adding(days: -370),
            range.from ?? heatmapEnd.adding(days: -370)
        )
        let heatmap = (try? self.heatmap(
            dataset,
            range: CivilDateRange(from: heatmapStart, to: heatmapEnd),
            today: today,
            firstWeekday: firstWeekday
        )) ?? StatsHeatmap(
            start: heatmapStart,
            end: heatmapEnd,
            weeks: [],
            maxSeconds: 0,
            totalSeconds: 0
        )

        let period = periodTotals(dataset, range: range)
        var comparison: PeriodComparison?
        if preset != .all, range.isBounded, let previous = try? previousPeriod(range) {
            comparison = comparePeriods(dataset, current: range, previous: previous)
        }

        let backlogGranularity: StatsGranularity = dayCount > 180 ? .month : .week
        let backlog = (try? backlogSeries(
            dataset,
            granularity: backlogGranularity,
            range: range,
            today: today,
            firstWeekday: firstWeekday
        )) ?? []

        return StatsDashboard(
            preset: preset,
            range: range,
            granularity: granularity,
            effectiveGranularity: effective,
            summary: summarize(dataset),
            period: period,
            comparison: comparison,
            trend: trend,
            heatmap: heatmap,
            streaks: streaks(dataset, today: today),
            ranking: ranking(dataset),
            platforms: platformRanking(dataset),
            statuses: statusDistribution(dataset),
            tagGroups: groupByTag(dataset),
            genreGroups: groupByGenre(dataset),
            yearGroups: groupByReleaseYear(dataset),
            backlog: backlog,
            emptyState: emptyState(dataset),
            warnings: warnings
        )
    }

    private static func maxOf(_ left: CivilDate, _ right: CivilDate) -> CivilDate {
        left >= right ? left : right
    }
}
