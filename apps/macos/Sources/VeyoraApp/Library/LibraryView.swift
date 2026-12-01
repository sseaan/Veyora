import SwiftUI
import VeyoraCore

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showFilters = false

    private let columns = [GridItem(.adaptive(minimum: 156, maximum: 196), spacing: 18)]

    var body: some View {
        NavigationStack {
            Group {
                if model.games.isEmpty {
                    emptyLibrary
                } else if model.filteredGames.isEmpty {
                    noMatches
                } else {
                    switch model.layout {
                    case .grid: grid
                    case .list: list
                    }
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
        return "\(model.games.count) 个游戏 · 累计 \(Format.playtime(model.games.reduce(0) { $0 + model.totalSeconds(for: $1) }))"
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(model.filteredGames) { game in
                    NavigationLink(value: game.id) {
                        GameCard(game: game)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        gameContextMenu(game)
                    }
                }
            }
            .padding(22)
        }
        .background(.background)
    }

    private var list: some View {
        List {
            ForEach(model.filteredGames) { game in
                NavigationLink(value: game.id) {
                    GameRow(game: game)
                }
                .contextMenu {
                    gameContextMenu(game)
                }
            }
        }
        .listStyle(.inset)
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
                Picker("布局", selection: $model.layout) {
                    Label("网格", systemImage: "square.grid.2x2").tag(AppModel.LibraryLayout.grid)
                    Label("列表", systemImage: "list.bullet").tag(AppModel.LibraryLayout.list)
                }
            } label: {
                Label("排序", systemImage: "arrow.up.arrow.down")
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

struct GameCard: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            CoverView(title: game.title, url: game.coverURL, cornerRadius: 12)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .shadow(color: .black.opacity(hovering ? 0.22 : 0.1), radius: hovering ? 12 : 5, y: hovering ? 6 : 3)

            Text(game.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(height: 34, alignment: .topLeading)

            HStack(spacing: 6) {
                StatusBadge(status: game.status, compact: true)
                Spacer(minLength: 0)
                Text(Format.compactPlaytime(model.totalSeconds(for: game)))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                StarRating(rating: game.rating, size: 9)
                Spacer(minLength: 0)
                if let last = model.lastPlayed(for: game.id) {
                    Text(Format.relativeDate(last, today: model.today))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(8)
        .background(hovering ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

struct GameRow: View {
    @EnvironmentObject private var model: AppModel
    let game: Game

    var body: some View {
        HStack(spacing: 12) {
            CoverView(title: game.title, url: game.coverURL, cornerRadius: 8)
                .frame(width: 40, height: 53)

            VStack(alignment: .leading, spacing: 3) {
                Text(game.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    StatusBadge(status: game.status, compact: true)
                    Text(game.platformNames.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if let last = model.lastPlayed(for: game.id) {
                Text(Format.relativeDate(last, today: model.today))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .trailing)
            }

            StarRating(rating: game.rating, size: 9)
                .frame(width: 64, alignment: .trailing)

            Text(Format.playtime(model.totalSeconds(for: game)))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .trailing)
        }
        .padding(.vertical, 3)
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
