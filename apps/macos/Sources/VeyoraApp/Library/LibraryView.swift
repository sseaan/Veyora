import SwiftUI
import VeyoraCore

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showFilters = false
    @AppStorage("library.layout") private var layout: String = "grid"

    private let gridColumns = [GridItem(.adaptive(minimum: 148, maximum: 188), spacing: 14)]

    var body: some View {
        NavigationStack {
            Group {
                if model.games.isEmpty {
                    emptyLibrary
                } else if model.filteredGames.isEmpty {
                    noMatches
                } else if layout == "grid" {
                    grid
                } else {
                    list
                }
            }
            .navigationTitle("游戏库")
            .navigationSubtitle(subtitle)
            .searchable(text: $model.searchText, placement: .toolbar, prompt: "搜索名称、标签、平台")
            .toolbar { toolbar }
            .navigationDestination(for: String.self) { gameID in
                GameDetailView(gameID: gameID)
            }
            .popover(isPresented: $showFilters, arrowEdge: .bottom) {
                LibraryFilterView()
                    .environmentObject(model)
            }
        }
    }

    private var subtitle: String {
        guard !model.games.isEmpty else { return "" }
        if model.hasActiveFilters || !model.searchText.isEmpty {
            return "\(model.filteredGames.count) / \(model.games.count) 个游戏"
        }
        let total = model.games.reduce(Int64(0)) { $0 + model.totalSeconds(for: $1) }
        return "\(model.games.count) 个游戏 · 累计 \(Format.playtime(total))"
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 14) {
                ForEach(model.filteredGames) { game in
                    NavigationLink(value: game.id) {
                        GameCoverCard(
                            game: game,
                            totalSeconds: model.totalSeconds(for: game),
                            compact: false
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu { gameContextMenu(game) }
                }
            }
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(20)
        }
        .background(.background)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(model.filteredGames) { game in
                    NavigationLink(value: game.id) {
                        GameHeroRow(
                            game: game,
                            totalSeconds: model.totalSeconds(for: game),
                            lastPlayed: model.lastPlayed(for: game.id).map { Format.relativeDate($0, today: model.today) } ?? ""
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu { gameContextMenu(game) }
                }
            }
            .padding(20)
        }
        .background(.background)
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label("还没有游戏", systemImage: "square.grid.2x2")
        } description: {
            Text("先添加一个游戏，然后就可以记录每次游玩。所有数据都保存在本机，离线也能用。")
        } actions: {
            Button("新建游戏") {
                model.activeSheet = .gameEditor(id: nil)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var noMatches: some View {
        ContentUnavailableView {
            Label("没有匹配的游戏", systemImage: "magnifyingglass")
        } description: {
            Text("试试清除搜索或筛选条件。")
        } actions: {
            Button("清除筛选") {
                model.searchText = ""
                model.clearFilters()
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Menu {
                Picker("排序", selection: $model.sort) {
                    ForEach(AppModel.LibrarySort.allCases) { sort in
                        Text(sort.label).tag(sort)
                    }
                }
                Divider()
                Picker("布局", selection: $layout) {
                    Label("列表", systemImage: "list.bullet").tag("list")
                    Label("卡片", systemImage: "square.grid.2x2").tag("grid")
                }
            } label: {
                Label("视图", systemImage: "square.grid.2x2")
            }
        }

        ToolbarItem(placement: .automatic) {
            Button {
                showFilters.toggle()
            } label: {
                Label("筛选", systemImage: model.hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .help("筛选")
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                model.activeSheet = .gameEditor(id: nil)
            } label: {
                Label("新建游戏", systemImage: "plus")
            }
            .help("新建游戏 (⌘N)")
        }
    }

    @ViewBuilder
    private func gameContextMenu(_ game: Game) -> some View {
        Button("记录游玩") {
            model.activeSheet = .sessionEditor(gameID: game.id, session: nil)
        }
        Button("编辑") {
            model.activeSheet = .gameEditor(id: game.id)
        }
        Menu("标记状态") {
            ForEach(GameStatus.allCases, id: \.self) { status in
                Button(status.label) {
                    model.updateGame(id: game.id) { $0.status = status }
                }
            }
        }
        Divider()
        Button("删除游戏", role: .destructive) {
            model.deleteGame(id: game.id)
        }
    }
}

/// Fills its container with the cover art, or a generated gradient placeholder.
struct CoverArt: View {
    let title: String
    let url: String?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Palette.coverGradient(for: title)
                Text(initials)
                    .font(.system(size: min(proxy.size.width, proxy.size.height) * 0.26, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                if let url, let imageURL = URL(string: url) {
                    AsyncImage(url: imageURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Color.clear
                        }
                    }
                }
            }
        }
        .clipped()
    }

    private var initials: String {
        let words = title.split(separator: " ").prefix(2)
        let letters = words.compactMap { $0.first.map(String.init) }.joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}

struct GameCoverCard: View {
    let game: Game
    let totalSeconds: Int64
    var compact = false
    @State private var hovering = false

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                CoverArt(title: game.title, url: game.portraitCoverURL)
            }
            .overlay {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.28), .black.opacity(0.84)],
                    startPoint: .center,
                    endPoint: .bottom
                )
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(game.title)
                        .font(.system(size: compact ? 12 : 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        StatusBadge(status: game.status, compact: true)
                        Text(Format.compactPlaytime(totalSeconds))
                            .font(.system(size: compact ? 9 : 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(compact ? 8 : 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: compact ? 12 : 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 12 : 14, style: .continuous)
                    .strokeBorder(.white.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(hovering ? 0.28 : 0.14), radius: hovering ? 14 : 6, y: hovering ? 7 : 3)
            .scaleEffect(hovering ? 1.015 : 1)
            .animation(.easeOut(duration: 0.15), value: hovering)
            .onHover { hovering = $0 }
    }
}

struct GameHeroRow: View {
    let game: Game
    let totalSeconds: Int64
    let lastPlayed: String
    @State private var hovering = false

    var body: some View {
        Color.clear
            .frame(height: 112)
            .overlay {
                CoverArt(title: game.title, url: game.heroCoverURL)
            }
            .overlay {
                LinearGradient(
                    colors: [.black.opacity(0.82), .black.opacity(0.35), .black.opacity(0.55)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 14) {
                    CoverView(title: game.title, url: game.portraitCoverURL, cornerRadius: 8)
                        .frame(width: 48, height: 64)
                        .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(game.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 7) {
                            StatusBadge(status: game.status, compact: true)
                            Text(game.platformNames.joined(separator: " · "))
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 12)
                    HStack(spacing: 16) {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(Format.playtime(totalSeconds))
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white)
                            if !lastPlayed.isEmpty {
                                Text(lastPlayed)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                        }
                        StarRating(rating: game.rating, size: 10)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(hovering ? 0.22 : 0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(hovering ? 0.26 : 0.12), radius: hovering ? 14 : 6, y: hovering ? 7 : 3)
            .animation(.easeOut(duration: 0.15), value: hovering)
            .onHover { hovering = $0 }
    }
}

struct LibraryFilterView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("筛选")
                    .font(.headline)
                Spacer()
                Button("清除") {
                    model.clearFilters()
                }
                .buttonStyle(.link)
                .disabled(!model.hasActiveFilters)
            }

            filterGroup("状态") {
                ForEach(GameStatus.allCases, id: \.self) { status in
                    Toggle(status.label, isOn: binding(for: status))
                        .toggleStyle(.checkbox)
                }
            }

            if !model.allPlatforms.isEmpty {
                filterGroup("平台") {
                    ForEach(model.allPlatforms, id: \.self) { platform in
                        Toggle(platform, isOn: binding(platform: platform))
                            .toggleStyle(.checkbox)
                    }
                }
            }

            if !model.allTags.isEmpty {
                filterGroup("标签") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(model.allTags.prefix(24), id: \.self) { tag in
                                Toggle(tag, isOn: binding(tag: tag))
                                    .toggleStyle(.checkbox)
                            }
                        }
                    }
                    .frame(maxHeight: 120)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("最低评分 \(model.minRating > 0 ? Format.rating(model.minRating) : "不限")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $model.minRating, in: 0...10, step: 0.5)
            }

            Toggle("仅显示有游玩记录的游戏", isOn: $model.onlyWithSessions)
                .toggleStyle(.checkbox)
        }
        .padding(18)
        .frame(width: 280)
    }

    @ViewBuilder
    private func filterGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func binding(for status: GameStatus) -> Binding<Bool> {
        Binding(
            get: { model.statusFilter.contains(status) },
            set: { isOn in
                if isOn { model.statusFilter.insert(status) } else { model.statusFilter.remove(status) }
            }
        )
    }

    private func binding(platform: String) -> Binding<Bool> {
        Binding(
            get: { model.platformFilter.contains(platform) },
            set: { isOn in
                if isOn { model.platformFilter.insert(platform) } else { model.platformFilter.remove(platform) }
            }
        )
    }

    private func binding(tag: String) -> Binding<Bool> {
        Binding(
            get: { model.tagFilter.contains(tag) },
            set: { isOn in
                if isOn { model.tagFilter.insert(tag) } else { model.tagFilter.remove(tag) }
            }
        )
    }
}
