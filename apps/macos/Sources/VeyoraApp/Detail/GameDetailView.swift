import SwiftUI
import VeyoraCore

struct GameDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let gameID: String
    @State private var confirmingDelete = false

    private var game: Game? { model.game(id: gameID) }

    var body: some View {
        Group {
            if let game {
                content(game)
            } else {
                ContentUnavailableView("游戏不存在", systemImage: "questionmark.folder", description: Text("它可能已被删除。"))
            }
        }
        .navigationTitle(game?.title ?? "游戏")
        .toolbar {
            if let game {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        model.activeSheet = .sessionEditor(gameID: game.id, session: nil)
                    } label: {
                        Label("记录游玩", systemImage: "plus.circle")
                    }
                    .help("记录一次游玩")

                    Button {
                        model.activeSheet = .gameEditor(id: game.id)
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }

                    Menu {
                        Button("删除游戏", role: .destructive) { confirmingDelete = true }
                    } label: {
                        Label("更多", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .confirmationDialog(
            "删除这个游戏？",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                model.deleteGame(id: gameID)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("游戏会被标记为删除（墓碑），已记录的会话保留；在其他设备上也会同步删除。")
        }
    }

    private func content(_ game: Game) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(game)
                statGrid(game)
                if let notes = game.notes, !notes.isEmpty {
                    SectionCard(title: "备注") {
                        Text(notes)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                sessionsSection(game)
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .background(.background)
    }

    private func header(_ game: Game) -> some View {
        HStack(alignment: .top, spacing: 20) {
            CoverView(title: game.title, url: game.coverURL, cornerRadius: 14)
                .frame(width: 150, height: 200)
                .shadow(color: .black.opacity(0.15), radius: 10, y: 5)

            VStack(alignment: .leading, spacing: 10) {
                Text(game.title)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .textSelection(.enabled)

                HStack(spacing: 10) {
                    Menu {
                        ForEach(GameStatus.allCases, id: \.self) { status in
                            Button {
                                model.updateGame(id: game.id) { current in
                                    current.status = status
                                    if status == .completed && current.completedAt == nil {
                                        current.completedAt = model.today
                                    }
                                }
                            } label: {
                                Label(status.label, systemImage: status.symbolName)
                            }
                        }
                    } label: {
                        StatusBadge(status: game.status)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    StarRating(rating: game.rating, size: 13)
                    Text(Format.rating(game.rating))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                if !game.platformNames.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(game.platformNames, id: \.self) { platform in
                            Text(platform)
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.quaternary, in: Capsule())
                        }
                        if let year = game.releaseYear {
                            Text(String(year))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !game.tags.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(game.tags, id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Palette.accent.opacity(0.1), in: Capsule())
                        }
                    }
                }

                if !game.genres.isEmpty {
                    Text(game.genres.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 14) {
                    if let started = game.startedAt {
                        Label("开始于 \(Format.shortDate(started))", systemImage: "play.circle")
                    }
                    if let completed = game.completedAt {
                        Label("完成于 \(Format.shortDate(completed))", systemImage: "checkmark.seal")
                    }
                    if let imported = Optional(game.importedPlaytimeSeconds), imported > 0 {
                        Label("导入 \(Format.playtime(imported))", systemImage: "square.and.arrow.down")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

                Spacer(minLength: 0)
            }

            Spacer(minLength: 0)
        }
    }

    private func statGrid(_ game: Game) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            StatTile(title: "累计", value: Format.playtime(model.totalSeconds(for: game)), symbol: "hourglass")
            StatTile(title: "本地会话", value: Format.playtime(model.localSeconds(for: game.id)), symbol: "record.circle")
            StatTile(title: "导入时长", value: game.importedPlaytimeSeconds > 0 ? Format.playtime(game.importedPlaytimeSeconds) : "—", symbol: "square.and.arrow.down")
            StatTile(title: "会话数", value: "\(model.sessions(for: game.id).count)", symbol: "list.number")
        }
    }

    private func sessionsSection(_ game: Game) -> some View {
        let sessions = model.sessions(for: game.id)
        return SectionCard(title: "游玩记录") {
            if sessions.isEmpty {
                HStack {
                    Text("还没有记录。每次游玩后手动添加一条，统计和热力图都来自这些记录。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("记录第一次游玩") {
                        model.activeSheet = .sessionEditor(gameID: game.id, session: nil)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(sessions) { session in
                        sessionRow(session)
                        if session.id != sessions.last?.id {
                            Divider()
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button {
                        model.activeSheet = .sessionEditor(gameID: game.id, session: nil)
                    } label: {
                        Label("记录游玩", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
        }
    }

    private func sessionRow(_ session: PlaySession) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.fullDate(session.playedOn))
                    .font(.system(size: 12, weight: .semibold))
                if let started = session.startedAt, let ended = session.endedAt {
                    Text("\(timeString(started)) – \(timeString(ended))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else if let platform = session.platformName {
                    Text(platform)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 150, alignment: .leading)

            Text(Format.playtime(session.durationSeconds))
                .font(.system(size: 12, weight: .medium).monospacedDigit())

            if let note = session.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                model.activeSheet = .sessionEditor(gameID: session.gameId, session: session)
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .help("编辑")

            Button(role: .destructive) {
                model.deleteSession(id: session.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("删除")
        }
        .padding(.vertical, 6)
    }

    private func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Simple wrapping layout for tag chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var width: CGFloat = 0
        var height: CGFloat = 0
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth + size.width > maxWidth, rowWidth > 0 {
                width = max(width, rowWidth - spacing)
                height += rowHeight + spacing
                rowWidth = 0
                rowHeight = 0
            }
            rowWidth += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        width = max(width, rowWidth - spacing)
        height += rowHeight
        return CGSize(width: max(0, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
