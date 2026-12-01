import Foundation

// MARK: - Mapping (pure, mirrors internal/steam)

public struct SteamImported: Sendable, Equatable {
    public var appID: String
    public var title: String
    public var titleFallback: Bool
    public var coverURL: String
    public var platformNames: [String]
    public var playtimeSeconds: Int64
    public var recentTwoWeeksSeconds: Int64

    public init(
        appID: String,
        title: String,
        titleFallback: Bool,
        coverURL: String,
        platformNames: [String],
        playtimeSeconds: Int64,
        recentTwoWeeksSeconds: Int64
    ) {
        self.appID = appID
        self.title = title
        self.titleFallback = titleFallback
        self.coverURL = coverURL
        self.platformNames = platformNames
        self.playtimeSeconds = playtimeSeconds
        self.recentTwoWeeksSeconds = recentTwoWeeksSeconds
    }
}

public struct SteamExistingState: Sendable, Equatable {
    public var gameID: String
    public var title: String
    public var titleAtImport: String?
    public var coverURL: String?
    public var platformNames: [String]
    public var importedPlaytimeSeconds: Int64
    public var deleted: Bool

    public init(
        gameID: String,
        title: String,
        titleAtImport: String? = nil,
        coverURL: String? = nil,
        platformNames: [String] = [],
        importedPlaytimeSeconds: Int64 = 0,
        deleted: Bool = false
    ) {
        self.gameID = gameID
        self.title = title
        self.titleAtImport = titleAtImport
        self.coverURL = coverURL
        self.platformNames = platformNames
        self.importedPlaytimeSeconds = importedPlaytimeSeconds
        self.deleted = deleted
    }
}

public enum SteamAction: String, Codable, Sendable {
    case create
    case update
    case unchanged
    case skip
}

public struct SteamDecision: Sendable, Equatable {
    public var action: SteamAction
    public var reason: String?
    public var gameID: String?
    public var title: String?
    public var setTitle = false
    public var coverURL: String?
    public var setCover = false
    public var platformNames: [String] = []
    public var setPlatforms = false
    public var importedPlaytimeSeconds: Int64 = 0
    public var setPlaytime = false

    public var hasFieldChanges: Bool { setTitle || setCover || setPlatforms || setPlaytime }
}

public enum SteamMapping {
    public static let cdn = "https://cdn.cloudflare.steamstatic.com/steam/apps"
    public static let platform = "Steam"

    public static func coverURL(appID: Int) -> String {
        "\(cdn)/\(appID)/header.jpg"
    }

    public static func imported(from game: SteamOwnedGame) -> SteamImported {
        let rawTitle = (game.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = rawTitle.isEmpty
        return SteamImported(
            appID: String(game.appID),
            title: fallback ? "App \(game.appID)" : rawTitle,
            titleFallback: fallback,
            coverURL: coverURL(appID: game.appID),
            platformNames: [platform],
            playtimeSeconds: Int64(max(0, game.playtimeForever)) * 60,
            recentTwoWeeksSeconds: Int64(max(0, game.playtimeTwoWeeks ?? 0)) * 60
        )
    }

    /// Mirrors `steam.Decide`: import-owned fields only, and the title is
    /// refreshed only when the last import wrote it and nobody edited it since.
    public static func decide(existing: SteamExistingState?, imported: SteamImported) -> SteamDecision {
        guard let existing else {
            var decision = SteamDecision(action: .create)
            decision.title = imported.title
            decision.setTitle = true
            decision.coverURL = imported.coverURL
            decision.setCover = true
            decision.platformNames = imported.platformNames
            decision.setPlatforms = true
            decision.importedPlaytimeSeconds = imported.playtimeSeconds
            decision.setPlaytime = true
            return decision
        }
        if existing.deleted {
            return SteamDecision(action: .skip, reason: "deleted_locally", gameID: existing.gameID)
        }

        var decision = SteamDecision(action: .unchanged, reason: "no_changes", gameID: existing.gameID)
        if let marker = existing.titleAtImport, !marker.isEmpty,
           existing.title == marker, imported.title != existing.title {
            decision.title = imported.title
            decision.setTitle = true
        }
        if !imported.coverURL.isEmpty, imported.coverURL != (existing.coverURL ?? "") {
            decision.coverURL = imported.coverURL
            decision.setCover = true
        }
        if imported.playtimeSeconds != existing.importedPlaytimeSeconds {
            decision.importedPlaytimeSeconds = imported.playtimeSeconds
            decision.setPlaytime = true
        }
        if !existing.platformNames.contains(where: { $0.caseInsensitiveCompare(platform) == .orderedSame }) {
            decision.platformNames = dedupe([platform] + existing.platformNames)
            decision.setPlatforms = true
        }
        if decision.hasFieldChanges {
            decision.action = .update
            decision.reason = nil
        }
        return decision
    }

    public static func releaseYear(from date: String) -> Int? {
        // Works for "17 Sep, 2020" and "2015 年 9 月 15 日".
        let pattern = try? NSRegularExpression(pattern: "(19[5-9]\\d|20\\d{2}|21\\d{2}|2200)")
        let range = NSRange(date.startIndex..<date.endIndex, in: date)
        guard let match = pattern?.firstMatch(in: date, range: range),
              let matchRange = Range(match.range, in: date),
              let year = Int(date[matchRange]),
              (1950...2200).contains(year)
        else { return nil }
        return year
    }

    public struct Metadata: Sendable, Equatable {
        public var genres: [String]
        public var releaseYear: Int?
        public var coverURL: String
        public var type: String?

        public init(genres: [String] = [], releaseYear: Int? = nil, coverURL: String = "", type: String? = nil) {
            self.genres = genres
            self.releaseYear = releaseYear
            self.coverURL = coverURL
            self.type = type
        }
    }

    public static func metadata(from details: SteamAppDetails) -> Metadata {
        let genres = dedupe((details.genres ?? []).map(\.description))
        return Metadata(
            genres: genres,
            releaseYear: details.releaseDate.map { releaseYear(from: $0.date) } ?? nil,
            coverURL: (details.headerImage ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            type: details.type
        )
    }

    public struct MetadataUpdate: Sendable, Equatable {
        public var genres: [String]?
        public var releaseYear: Int??
        public var coverURL: String?
        public var changed: Bool
    }

    public static func mergeMetadata(
        existingGenres: [String],
        existingYear: Int?,
        existingCover: String?,
        meta: Metadata
    ) -> MetadataUpdate {
        var genres: [String]?
        if !meta.genres.isEmpty, dedupe(existingGenres) != meta.genres {
            genres = meta.genres
        }
        var releaseYear: Int??
        if let year = meta.releaseYear, existingYear != year {
            releaseYear = .some(year)
        }
        var cover: String?
        if !meta.coverURL.isEmpty, meta.coverURL != (existingCover ?? "") {
            cover = meta.coverURL
        }
        return MetadataUpdate(
            genres: genres,
            releaseYear: releaseYear,
            coverURL: cover,
            changed: genres != nil || releaseYear != nil || cover != nil
        )
    }

    static func dedupe(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}

// MARK: - Preview / report

public struct SteamImportCandidate: Identifiable, Sendable, Equatable {
    public var id: String { imported.appID }
    public var imported: SteamImported
    public var decision: SteamDecision
    public var title: String { imported.title }
    public var action: SteamAction { decision.action }
    public var reason: String? { decision.reason }
    public var appID: String { imported.appID }
    public var playtimeSeconds: Int64 { imported.playtimeSeconds }
    public var recentTwoWeeksSeconds: Int64 { imported.recentTwoWeeksSeconds }
    public var titleFallback: Bool { imported.titleFallback }
}

public struct SteamImportPreview: Sendable, Equatable {
    public var profile: SteamProfile
    public var candidates: [SteamImportCandidate]
    public var warnings: [String]

    public init(profile: SteamProfile, candidates: [SteamImportCandidate], warnings: [String]) {
        self.profile = profile
        self.candidates = candidates
        self.warnings = warnings
    }

    public var added: Int { candidates.filter { $0.action == .create }.count }
    public var updated: Int { candidates.filter { $0.action == .update }.count }
    public var unchanged: Int { candidates.filter { $0.action == .unchanged }.count }
    public var skipped: Int { candidates.filter { $0.action == .skip }.count }
    public var totalImportedSeconds: Int64 { candidates.reduce(0) { $0 + $1.playtimeSeconds } }

    public var isEmpty: Bool { candidates.isEmpty }
}

public struct SteamImportIssue: Codable, Sendable, Equatable {
    public var appId: String
    public var title: String?
    public var reason: String
    public var retryable: Bool

    public init(appId: String, title: String? = nil, reason: String, retryable: Bool = false) {
        self.appId = appId
        self.title = title
        self.reason = reason
        self.retryable = retryable
    }
}

public struct SteamImportReport: Codable, Sendable, Equatable {
    public var startedAt: String
    public var finishedAt: String
    public var added: Int
    public var updated: Int
    public var unchanged: Int
    public var skipped: [SteamImportIssue]
    public var failed: [SteamImportIssue]
    public var totalImportedSeconds: Int64

    public init(
        startedAt: String,
        finishedAt: String,
        added: Int,
        updated: Int,
        unchanged: Int,
        skipped: [SteamImportIssue],
        failed: [SteamImportIssue],
        totalImportedSeconds: Int64
    ) {
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.added = added
        self.updated = updated
        self.unchanged = unchanged
        self.skipped = skipped
        self.failed = failed
        self.totalImportedSeconds = totalImportedSeconds
    }

    public var summary: String {
        "新增 \(added) · 更新 \(updated) · 无变化 \(unchanged) · 跳过 \(skipped.count) · 失败 \(failed.count)"
    }
}

// MARK: - Service

/// Builds a no-write preview and then applies it through the normal store APIs,
/// so every imported field change is a regular change operation.
@MainActor
public final class SteamImportService {
    private let store: VeyoraStore
    /// Tests replace this to talk to a stubbed URLSession.
    public var clientFactory: @Sendable (String) -> SteamClient

    public init(store: VeyoraStore, clientFactory: @escaping @Sendable (String) -> SteamClient = { SteamClient(apiKey: $0) }) {
        self.store = store
        self.clientFactory = clientFactory
    }

    public func preview(steamID: String, apiKey: String) async throws -> SteamImportPreview {
        let client = clientFactory(apiKey)
        let profile = try await client.profile(steamID: steamID)
        let owned = try await client.ownedGames(steamID: steamID)
        let sorted = owned.sorted {
            if $0.playtimeForever != $1.playtimeForever { return $0.playtimeForever > $1.playtimeForever }
            return ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending
        }

        var candidates: [SteamImportCandidate] = []
        var fallbackCount = 0
        var deletedCount = 0
        for game in sorted {
            let imported = SteamMapping.imported(from: game)
            if imported.titleFallback { fallbackCount += 1 }
            let existingGame = try store.gameBySteamId(imported.appID)
            let existing = try existingGame.map { game in
                SteamExistingState(
                    gameID: game.id,
                    title: game.title,
                    titleAtImport: try store.steamTitleAtImport(gameID: game.id),
                    coverURL: game.coverURL,
                    platformNames: game.platformNames,
                    importedPlaytimeSeconds: game.importedPlaytimeSeconds,
                    deleted: game.deletedAt != nil
                )
            }
            let decision = SteamMapping.decide(existing: existing, imported: imported)
            if decision.action == .skip { deletedCount += 1 }
            candidates.append(SteamImportCandidate(imported: imported, decision: decision))
        }

        var warnings: [String] = []
        if owned.isEmpty {
            warnings.append("这个账号没有可导入的游戏。")
        }
        if fallbackCount > 0 {
            warnings.append("\(fallbackCount) 个游戏没有名称，已用 App <id> 占位。")
        }
        if deletedCount > 0 {
            warnings.append("\(deletedCount) 个游戏在本地已删除，导入不会复活它们。")
        }
        warnings.append("Steam 不提供历史逐次会话：累计时长会单独计入总览，不生成播放日期。")
        return SteamImportPreview(profile: profile, candidates: candidates, warnings: warnings)
    }

    public func apply(_ preview: SteamImportPreview) throws -> SteamImportReport {
        let startedAt = VeyoraJSON.format(Date())
        var added = 0
        var updated = 0
        var unchanged = 0
        var skipped: [SteamImportIssue] = []
        var failed: [SteamImportIssue] = []
        var totalSeconds: Int64 = 0

        for candidate in preview.candidates {
            totalSeconds += candidate.playtimeSeconds
            let imported = candidate.imported
            do {
                let existingGame = try store.gameBySteamId(imported.appID)
                let existing = try existingGame.map { game in
                    SteamExistingState(
                        gameID: game.id,
                        title: game.title,
                        titleAtImport: try store.steamTitleAtImport(gameID: game.id),
                        coverURL: game.coverURL,
                        platformNames: game.platformNames,
                        importedPlaytimeSeconds: game.importedPlaytimeSeconds,
                        deleted: game.deletedAt != nil
                    )
                }
                let decision = SteamMapping.decide(existing: existing, imported: imported)

                switch decision.action {
                case .create:
                    let created = try store.createGame(
                        GameDraft(
                            title: imported.title,
                            source: .steam,
                            sourceGameId: imported.appID,
                            coverURL: imported.coverURL,
                            platformNames: imported.platformNames,
                            status: .backlog,
                            importedPlaytimeSeconds: imported.playtimeSeconds
                        )
                    )
                    try store.setSteamTitleAtImport(gameID: created.id, title: imported.title)
                    added += 1

                case .update:
                    guard let gameID = decision.gameID else { break }
                    _ = try store.updateGame(id: gameID) { game in
                        if decision.setTitle, let title = decision.title { game.title = title }
                        if decision.setCover, let cover = decision.coverURL { game.coverURL = cover }
                        if decision.setPlatforms { game.platformNames = decision.platformNames }
                        if decision.setPlaytime { game.importedPlaytimeSeconds = decision.importedPlaytimeSeconds }
                    }
                    if decision.setTitle {
                        try store.setSteamTitleAtImport(gameID: gameID, title: imported.title)
                    } else if existing?.title == imported.title {
                        // The local title happens to match Steam's: arm future
                        // refreshes without touching the title now.
                        try store.setSteamTitleAtImport(gameID: gameID, title: imported.title)
                    }
                    updated += 1

                case .skip:
                    skipped.append(SteamImportIssue(
                        appId: imported.appID,
                        title: imported.title,
                        reason: decision.reason ?? "skipped",
                        retryable: false
                    ))

                case .unchanged:
                    if existing?.title == imported.title,
                       (existing?.titleAtImport ?? "").isEmpty,
                       let gameID = existing?.gameID {
                        try store.setSteamTitleAtImport(gameID: gameID, title: imported.title)
                    }
                    unchanged += 1
                }
            } catch let failure as ValidationFailure {
                failed.append(SteamImportIssue(
                    appId: imported.appID,
                    title: imported.title,
                    reason: failure.localizedDescription,
                    retryable: false
                ))
            } catch {
                failed.append(SteamImportIssue(
                    appId: imported.appID,
                    title: imported.title,
                    reason: error.localizedDescription,
                    retryable: true
                ))
            }
        }

        let report = SteamImportReport(
            startedAt: startedAt,
            finishedAt: VeyoraJSON.format(Date()),
            added: added,
            updated: updated,
            unchanged: unchanged,
            skipped: skipped,
            failed: failed,
            totalImportedSeconds: totalSeconds
        )
        if let data = try? VeyoraJSON.encoder().encode(report),
           let text = String(data: data, encoding: .utf8) {
            try? store.setSetting("steam.lastReport", text)
        }
        return report
    }

    // MARK: On-demand metadata

    /// Fetches store metadata for one imported game. `force` skips the 7-day
    /// cache; a `nil` result means "not a Steam game" or "still fresh".
    public func refreshMetadata(gameID: String, apiKey: String, force: Bool = false) async throws -> SteamAppDetails? {
        guard let game = try store.game(id: gameID),
              game.source == .steam,
              let appID = game.sourceGameId,
              !appID.isEmpty,
              appID.allSatisfy(\.isNumber)
        else { return nil }
        if !force, let fetchedAt = try store.steamMetadataFetchedAt(gameID: gameID),
           Date().timeIntervalSince(fetchedAt) < 7 * 24 * 3600 {
            return nil
        }

        let client = clientFactory(apiKey)
        guard let details = try await client.appDetails(appID: appID) else {
            throw SteamError.detailsUnavailable
        }
        let meta = SteamMapping.metadata(from: details)
        let update = SteamMapping.mergeMetadata(
            existingGenres: game.genres,
            existingYear: game.releaseYear,
            existingCover: game.coverURL,
            meta: meta
        )
        if update.changed {
            _ = try store.updateGame(id: gameID) { game in
                if let genres = update.genres { game.genres = genres }
                if let releaseYear = update.releaseYear { game.releaseYear = releaseYear }
                if let cover = update.coverURL { game.coverURL = cover }
            }
        }
        try store.markSteamMetadataFetched(gameID: gameID)
        return details
    }
}
