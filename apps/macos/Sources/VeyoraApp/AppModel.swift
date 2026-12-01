import Foundation
import SwiftUI
import VeyoraCore

@MainActor
final class AppModel: ObservableObject {
    // MARK: - Navigation and UI state

    enum Section: String, CaseIterable, Identifiable {
        case library, timeline, stats, settings

        var id: String { rawValue }

        var title: String {
            switch self {
            case .library: return "游戏库"
            case .timeline: return "游玩记录"
            case .stats: return "统计"
            case .settings: return "设置"
            }
        }

        var symbol: String {
            switch self {
            case .library: return "square.grid.2x2"
            case .timeline: return "clock.arrow.circlepath"
            case .stats: return "chart.bar.xaxis"
            case .settings: return "gearshape"
            }
        }
    }

    enum LibrarySort: String, CaseIterable, Identifiable {
        case recentActivity, totalPlaytime, rating, addedAt, title

        var id: String { rawValue }

        var label: String {
            switch self {
            case .recentActivity: return "最近游玩"
            case .totalPlaytime: return "累计时长"
            case .rating: return "评分"
            case .addedAt: return "添加时间"
            case .title: return "名称"
            }
        }
    }

    enum LibraryLayout: String {
        case grid, list
    }

    enum ActiveSheet: Identifiable {
        case gameEditor(id: String?)
        case sessionEditor(gameID: String, session: PlaySession?)

        var id: String {
            switch self {
            case .gameEditor(let id): return "game-\(id ?? "new")"
            case .sessionEditor(let gameID, let session): return "session-\(session?.id ?? "new")-\(gameID)"
            }
        }
    }

    struct Banner: Identifiable, Equatable {
        let id = UUID()
        var message: String
        var isError: Bool = true
    }

    // MARK: - Dependencies

    let store: VeyoraStore
    let credentials: CredentialStore
    let sync: SyncEngine
    let steamImport: SteamImportService
    let artwork: ArtworkService
    let initializationError: String?

    // MARK: - Published state

    @Published var section: Section = .library
    @Published var games: [Game] = []
    @Published var sessions: [PlaySession] = []
    @Published var conflicts: [ConflictRecord] = []
    @Published var searchText = ""
    @Published var statusFilter: Set<GameStatus> = []
    @Published var platformFilter: Set<String> = []
    @Published var tagFilter: Set<String> = []
    @Published var minRating: Double = 0
    @Published var onlyWithSessions = false
    @Published var sort: LibrarySort = .recentActivity
    @Published var layout: LibraryLayout = .grid
    @Published var activeSheet: ActiveSheet?
    @Published var showOnboarding = false
    @Published var banner: Banner?
    @Published var selectedGameID: String?
    /// Bumped on every reload so derived screens (statistics) can recompute.
    @Published var dataRevision = 0

    // Steam import + artwork
    @Published var steamPreview: SteamImportPreview?
    @Published var steamError: String?
    @Published var steamBusy = false
    @Published var metadataBusyGameID: String?
    @Published var metadataMessages: [String: String] = [:]

    // MARK: - Init

    init() {
        var failure: String?
        let store: VeyoraStore
        do {
            store = try VeyoraStore(path: try VeyoraStore.defaultDatabasePath())
        } catch {
            failure = "无法打开本地数据库：\(error.localizedDescription)。已切换到临时内存数据库，本次修改不会保存。"
            // A memory database keeps the UI usable so the user can read the
            // error instead of staring at a crashed app.
            store = try! VeyoraStore(path: ":memory:")
        }
        self.store = store
        self.initializationError = failure
        let credentials = KeychainCredentialStore()
        self.credentials = credentials
        self.sync = SyncEngine(store: store, credentials: credentials)
        self.steamImport = SteamImportService(store: store)
        self.artwork = ArtworkService(store: store)
        self.showOnboarding = store.setting("onboarding.completed") != "1"

        sync.onRemoteChanges = { [weak self] in self?.reload() }
        sync.onStateChange = { [weak self] in self?.objectWillChange.send() }
        reload()
    }

    // MARK: - Loading

    func reload() {
        games = (try? store.games()) ?? []
        sessions = (try? store.allSessions()) ?? []
        conflicts = (try? store.conflicts(unresolvedOnly: true)) ?? []
        dataRevision += 1
        sync.refreshCounts()
    }

    func completeOnboarding() {
        try? store.setSetting("onboarding.completed", "1")
        showOnboarding = false
    }

    // MARK: - Derived data

    var today: CivilDate { CivilDate(date: Date()) }

    var sessionsByGame: [String: [PlaySession]] {
        Dictionary(grouping: sessions, by: \.gameId)
    }

    func sessions(for gameID: String) -> [PlaySession] {
        sessions.filter { $0.gameId == gameID }.sorted { $0.playedOn > $1.playedOn }
    }

    func localSeconds(for gameID: String) -> Int64 {
        sessions.filter { $0.gameId == gameID }.reduce(0) { $0 + $1.durationSeconds }
    }

    func totalSeconds(for game: Game) -> Int64 {
        game.importedPlaytimeSeconds + localSeconds(for: game.id)
    }

    func lastPlayed(for gameID: String) -> CivilDate? {
        sessions.filter { $0.gameId == gameID }.map(\.playedOn).max()
    }

    var allPlatforms: [String] {
        Array(Set(games.flatMap(\.platformNames))).sorted()
    }

    var allTags: [String] {
        Array(Set(games.flatMap(\.tags))).sorted()
    }

    var filteredGames: [Game] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = games.filter { game in
            if !statusFilter.isEmpty && !statusFilter.contains(game.status) { return false }
            if !platformFilter.isEmpty && platformFilter.isDisjoint(with: Set(game.platformNames)) { return false }
            if !tagFilter.isEmpty && tagFilter.isDisjoint(with: Set(game.tags)) { return false }
            if minRating > 0 && (game.rating ?? 0) < minRating { return false }
            if onlyWithSessions && sessions(for: game.id).isEmpty { return false }
            if !query.isEmpty {
                let haystack = ([game.title, game.normalizedTitle] + game.tags + game.platformNames)
                    .joined(separator: " ")
                    .lowercased()
                if !haystack.contains(query) { return false }
            }
            return true
        }

        switch sort {
        case .recentActivity:
            return filtered.sorted {
                let left = lastPlayed(for: $0.id)
                let right = lastPlayed(for: $1.id)
                if left != right {
                    if let left, let right { return left > right }
                    return left != nil
                }
                return $0.updatedAt > $1.updatedAt
            }
        case .totalPlaytime:
            return filtered.sorted {
                let left = totalSeconds(for: $0)
                let right = totalSeconds(for: $1)
                if left != right { return left > right }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .rating:
            return filtered.sorted {
                let left = $0.rating ?? -1
                let right = $1.rating ?? -1
                if left != right { return left > right }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        case .addedAt:
            return filtered.sorted { $0.createdAt > $1.createdAt }
        case .title:
            return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    var hasActiveFilters: Bool {
        !statusFilter.isEmpty || !platformFilter.isEmpty || !tagFilter.isEmpty || minRating > 0 || onlyWithSessions
    }

    func clearFilters() {
        statusFilter = []
        platformFilter = []
        tagFilter = []
        minRating = 0
        onlyWithSessions = false
    }

    func game(id: String) -> Game? {
        games.first { $0.id == id }
    }

    // MARK: - Mutations

    func createGame(_ draft: GameDraft) {
        perform { _ = try store.createGame(draft) }
    }

    func updateGame(id: String, _ mutate: (inout Game) -> Void) {
        perform { _ = try store.updateGame(id: id, mutate) }
    }

    func deleteGame(id: String) {
        perform { try store.deleteGame(id: id) }
        if selectedGameID == id { selectedGameID = nil }
    }

    func restoreGame(id: String) {
        perform { try store.restoreGame(id: id) }
    }

    func createSession(_ draft: SessionDraft) {
        perform { _ = try store.createSession(draft) }
    }

    func updateSession(id: String, _ mutate: (inout PlaySession) -> Void) {
        perform { _ = try store.updateSession(id: id, mutate) }
    }

    func deleteSession(id: String) {
        perform { try store.deleteSession(id: id) }
    }

    func resolveConflict(id: String, resolution: ConflictResolution) {
        perform { try store.resolveConflict(id: id, resolution: resolution) }
    }

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
            reload()
            sync.requestSync()
        } catch let failure as ValidationFailure {
            banner = Banner(message: failure.localizedDescription)
        } catch {
            banner = Banner(message: error.localizedDescription)
        }
    }

    // MARK: - Settings

    var serverURL: String { store.serverURL ?? "" }
    var hasStoredToken: Bool { credentials.read(CredentialKeys.goServerToken) != nil }

    func hasStoredSecret(_ key: String) -> Bool { credentials.read(key) != nil }

    func setDeviceName(_ name: String) {
        perform { try store.setDeviceName(name) }
    }

    func connect(serverURL: String, token: String) async throws {
        try await sync.connect(serverURL: serverURL, token: token)
        sync.requestSync(debounce: .zero)
        reload()
    }

    func connect(
        configuration: BackendConfiguration,
        secrets: BackendSecrets,
        confirmed: Bool
    ) async throws {
        try await sync.connect(
            configuration: configuration,
            secrets: secrets,
            confirmedBackendSwitch: confirmed
        )
        sync.requestSync(debounce: .zero)
        reload()
    }

    func disconnect() {
        do {
            try sync.disconnect()
            banner = Banner(message: "已断开同步，本地数据保留", isError: false)
        } catch {
            banner = Banner(message: error.localizedDescription)
        }
    }

    // MARK: - Steam import

    var steamID: String { store.setting("steam.steamID") ?? "" }
    var hasSteamAPIKey: Bool { credentials.read(CredentialKeys.steamAPIKey) != nil }
    var hasSGDBAPIKey: Bool { credentials.read(CredentialKeys.steamGridDBAPIKey) != nil }

    var lastSteamReport: SteamImportReport? {
        guard let text = store.setting("steam.lastReport"),
              let data = text.data(using: .utf8)
        else { return nil }
        return try? VeyoraJSON.decoder().decode(SteamImportReport.self, from: data)
    }

    func prepareSteamPreview(steamID: String, apiKey: String) async {
        steamError = nil
        steamBusy = true
        defer { steamBusy = false }
        do {
            let trimmedID = steamID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard SteamClient.isValidSteamID(trimmedID) else { throw SteamError.invalidSteamID }
            var key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty {
                guard let stored = credentials.read(CredentialKeys.steamAPIKey) else {
                    throw SteamError.invalidKeyFormat
                }
                key = stored
            }
            guard SteamClient.isValidAPIKey(key) else { throw SteamError.invalidKeyFormat }

            let preview = try await steamImport.preview(steamID: trimmedID, apiKey: key)
            try credentials.save(key, for: CredentialKeys.steamAPIKey)
            try store.setSetting("steam.steamID", trimmedID)
            steamPreview = preview
        } catch {
            steamError = error.localizedDescription
        }
    }

    /// Applies a preview and returns the report; the sheet shows it in place.
    func applySteamImport(_ preview: SteamImportPreview) throws -> SteamImportReport {
        let report = try steamImport.apply(preview)
        reload()
        sync.requestSync(debounce: .zero)
        return report
    }

    func clearSteamCredentials() {
        credentials.delete(CredentialKeys.steamAPIKey)
        try? store.setSetting("steam.steamID", nil)
        steamPreview = nil
        steamError = nil
    }

    func saveSGDBKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SteamGridDBClient.isValidKey(trimmed) else {
            throw TransportError.invalidConfiguration("请填写 SteamGridDB API Key")
        }
        try credentials.save(trimmed, for: CredentialKeys.steamGridDBAPIKey)
    }

    func clearSGDBKey() {
        credentials.delete(CredentialKeys.steamGridDBAPIKey)
    }

    func loadArtwork(steamAppID: String, kind: SGDBKind, force: Bool = false) async throws -> [SGDBImage] {
        guard let key = credentials.read(CredentialKeys.steamGridDBAPIKey) else {
            throw TransportError.invalidConfiguration("请先在设置中填写 SteamGridDB API Key")
        }
        return try await SteamGridDBClient(apiKey: key).images(
            steamAppID: steamAppID,
            kind: kind,
            forceRefresh: force
        )
    }

    func selectArtwork(gameID: String, kind: SGDBKind, image: SGDBImage) {
        do {
            try artwork.apply(gameID: gameID, kind: kind, image: image)
            reload()
            sync.requestSync()
        } catch {
            banner = Banner(message: error.localizedDescription)
        }
    }

    func resetArtwork(gameID: String) {
        do {
            try artwork.reset(gameID: gameID)
            reload()
            sync.requestSync()
        } catch {
            banner = Banner(message: error.localizedDescription)
        }
    }

    func steamMetadataFetchedAt(gameID: String) -> Date? {
        try? store.steamMetadataFetchedAt(gameID: gameID)
    }

    /// Fetches Steam store metadata on demand; the service enforces the 7-day
    /// cache unless `force` is set.
    func refreshSteamMetadata(gameID: String, force: Bool = false) async {
        guard let game = game(id: gameID), game.source == .steam, game.deletedAt == nil else { return }
        guard let key = credentials.read(CredentialKeys.steamAPIKey) else { return }
        metadataBusyGameID = gameID
        metadataMessages[gameID] = nil
        defer { metadataBusyGameID = nil }
        do {
            let details = try await steamImport.refreshMetadata(gameID: gameID, apiKey: key, force: force)
            if details != nil {
                reload()
                metadataMessages[gameID] = "元数据已更新"
            }
        } catch {
            metadataMessages[gameID] = error.localizedDescription
        }
    }

    // MARK: - Stats

    var statsDataset: StatsDataset {
        StatsDataset(games: games, sessions: sessions)
    }
}
