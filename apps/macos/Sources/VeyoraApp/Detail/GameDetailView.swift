import SwiftUI
import VeyoraCore

/// Scraper-wall detail: blurred art backdrop, sharp poster, stat strip and
/// overview/records tabs.
struct GameDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let gameID: String
    @State private var confirmingDelete = false
    @State private var tab = 0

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
            VStack(alignment: .leading, spacing: 16) {
                hero(game)
                actions(game)
                statStrip(game)
                tabs
                if tab == 0 {
                    overview(game)
                } else {
                    records(game)
                }
            }
            .padding(20)
            .frame(maxWidth: 980, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .background(.background)
    }

    // MARK: - Hero

    private func hero(_ game: Game) -> some View {
        let background = Color(nsColor: .windowBackgroundColor)
        return VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: 300)
                .overlay {
                    CoverArt(title: game.title, url: game.coverURL)
                }
                .overlay(alignment: .bottom) {
                    // Blur the cover's bottom edge into the page background so the
                    // image and the content below share a soft boundary.
                    CoverArt(title: game.title, url: game.coverURL)
                        .frame(height: 140)
                        .blur(radius: 26)
                        .mask(
                            LinearGradient(colors: [.clear, .black, .black], startPoint: .top, endPoint: .bottom)
                        )
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: background.opacity(0.55), location: 0.45),
                            .init(color: background, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 150)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    CoverView(title: game.title, url: game.coverURL, cornerRadius: 12)
                        .frame(width: 108, height: 144)
                        .padding(.trailing, 20)
                        .padding(.bottom, 12)
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(game.title)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    HStack(spacing: 10) {
                        StatusBadge(status: game.status)
                        StarRating(rating: game.rating, size: 12)
                        Text(Format.rating(game.rating))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    if !game.platformNames.isEmpty {
                        Text(game.platformNames.joined(separator: " · ") + (game.releaseYear.map { " · \($0)" } ?? ""))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    if !game.tags.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(game.tags.prefix(6), id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Palette.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Palette.accent.opacity(0.1), in: Capsule())
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
            .padding(.leading, 4)
        }
    }

    // MARK: - Actions & stats

    private func actions(_ game: Game) -> some View {
        HStack(spacing: 10) {
            Button {
                model.activeSheet = .sessionEditor(gameID: game.id, session: nil)
            } label: {
                Label("记录游玩", systemImage: "play.fill")
                    .frame(minWidth: 140)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.accent)
            .controlSize(.large)

            Button {
                model.activeSheet = .gameEditor(id: game.id)
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Spacer()
        }
    }

    private func statStrip(_ game: Game) -> some View {
        HStack(spacing: 0) {
            statItem("clock", "累计时长", Format.playtime(model.totalSeconds(for: game)))
            Divider().frame(height: 38)
            statItem("calendar", "最近游玩", lastPlayedText(game))
            Divider().frame(height: 38)
            statItem("checkmark.circle", "状态", game.status.label)
            Divider().frame(height: 38)
            statItem("star", "评分", Format.rating(game.rating))
        }
        .padding(.vertical, 14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func statItem(_ symbol: String, _ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            tabButton(0, "概览")
            tabButton(1, "记录")
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(.quaternary).frame(height: 0.5)
        }
    }

    private func tabButton(_ index: Int, _ title: String) -> some View {
        Button {
            tab = index
        } label: {
            VStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 12, weight: tab == index ? .semibold : .regular))
                    .foregroundStyle(tab == index ? Palette.accent : .secondary)
                Capsule()
                    .fill(tab == index ? Palette.accent : .clear)
                    .frame(width: tab == index ? 26 : 0, height: 2)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    // MARK: - Overview

    private func overview(_ game: Game) -> some View {
        HStack(alignment: .top, spacing: 16) {
            SectionCard(title: "简介") {
                Text(game.notes ?? "还没有备注。点编辑，写下对这个游戏的整体印象。")
                    .font(.system(size: 12))
                    .foregroundStyle(game.notes == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .top)

            SectionCard(title: "基本信息") {
                VStack(spacing: 9) {
                    infoRow("平台", game.platformNames.joined(separator: " · "))
                    infoRow("发行年份", game.releaseYear.map(String.init) ?? "—")
                    infoRow("开始日期", game.startedAt.map(Format.fullDate) ?? "—")
                    infoRow("完成日期", game.completedAt.map(Format.fullDate) ?? "—")
                    infoRow("来源", sourceLabel(game))
                    infoRow("标签", game.tags.isEmpty ? "—" : game.tags.joined(separator: " · "))
                    infoRow("类型", game.genres.isEmpty ? "—" : game.genres.joined(separator: " · "))
                    infoRow("导入时长", game.importedPlaytimeSeconds > 0 ? Format.playtime(game.importedPlaytimeSeconds) : "—")
                    infoRow("添加时间", Format.fullDate(CivilDate(date: game.createdAt)))
                }
            }
            .frame(width: 360, alignment: .top)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    // MARK: - Records

    private func records(_ game: Game) -> some View {
        let sessions = model.sessions(for: game.id)
        return SectionCard(title: "游玩记录（\(sessions.count)）") {
            if sessions.isEmpty {
                HStack {
                    Text("还没有记录。每次游玩后手动添加一条，统计和趋势都来自这些记录。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("记录第一次游玩") {
                        model.activeSheet = .sessionEditor(gameID: game.id, session: nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.accent)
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
                .padding(.top, 2)
            }
        }
    }

    private func sessionRow(_ session: PlaySession) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.fullDate(session.playedOn))
                    .font(.system(size: 12, weight: .medium))
                HStack(spacing: 6) {
                    if let started = session.startedAt, let ended = session.endedAt {
                        Text("\(timeString(started))–\(timeString(ended))")
                    } else {
                        Text(session.platformName ?? "手动记录")
                    }
                    if let note = session.note, !note.isEmpty {
                        Text(note)
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text(Format.playtime(session.durationSeconds))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
            Button {
                model.deleteSession(id: session.id)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red.opacity(0.8))
            }
            .buttonStyle(.borderless)
            .help("删除")
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            model.activeSheet = .sessionEditor(gameID: session.gameId, session: session)
        }
    }

    // MARK: - Helpers

    private func lastPlayedText(_ game: Game) -> String {
        guard let last = model.lastPlayed(for: game.id) else { return "—" }
        return Format.relativeDate(last, today: model.today)
    }

    private func sourceLabel(_ game: Game) -> String {
        if game.source == .steam {
            return "Steam" + (game.sourceGameId.map { " · App \($0)" } ?? "")
        }
        return "本地"
    }

    private func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
