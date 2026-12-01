import SwiftUI
import VeyoraCore

struct TimelineView: View {
    @EnvironmentObject private var model: AppModel
    @State private var gameFilter: String?

    private var filtered: [PlaySession] {
        let sessions = gameFilter.map { id in model.sessions.filter { $0.gameId == id } } ?? model.sessions
        return sessions.sorted {
            if $0.playedOn != $1.playedOn { return $0.playedOn > $1.playedOn }
            return $0.createdAt > $1.createdAt
        }
    }

    private var grouped: [(date: CivilDate, sessions: [PlaySession])] {
        Dictionary(grouping: filtered, by: \.playedOn)
            .map { (date: $0.key, sessions: $0.value) }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.sessions.isEmpty {
                    emptyState
                } else if filtered.isEmpty {
                    ContentUnavailableView("这个游戏还没有记录", systemImage: "clock", description: Text("选择其他游戏，或记录一次游玩。"))
                } else {
                    List {
                        ForEach(grouped, id: \.date) { group in
                            Section {
                                ForEach(group.sessions) { session in
                                    sessionRow(session)
                                }
                            } header: {
                                HStack {
                                    Text(Format.fullDate(group.date))
                                    Text("·")
                                    Text(Format.playtime(group.sessions.reduce(0) { $0 + $1.durationSeconds }))
                                        .foregroundStyle(Palette.accent)
                                    Spacer()
                                    Text(Format.relativeDate(group.date, today: model.today))
                                        .foregroundStyle(.tertiary)
                                }
                                .font(.system(size: 11, weight: .semibold))
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .navigationTitle("游玩记录")
            .navigationSubtitle(subtitle)
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Menu {
                        Picker("游戏", selection: $gameFilter) {
                            Text("全部游戏").tag(String?.none)
                            Divider()
                            ForEach(model.games) { game in
                                Text(game.title).tag(String?.some(game.id))
                            }
                        }
                    } label: {
                        Label(gameFilter.flatMap(model.game(id:))?.title ?? "全部游戏", systemImage: "line.3.horizontal.decrease")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.activeSheet = .sessionEditor(gameID: gameFilter ?? "", session: nil)
                    } label: {
                        Label("记录游玩", systemImage: "plus")
                    }
                }
            }
        }
    }

    private var subtitle: String {
        guard !model.sessions.isEmpty else { return "" }
        let total = filtered.reduce(0) { $0 + $1.durationSeconds }
        return "\(filtered.count) 次 · \(Format.playtime(total))"
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("还没有游玩记录", systemImage: "clock.arrow.circlepath")
        } description: {
            Text("每次游玩后手动记录一条。导入的平台累计时长不会生成会话，也不会伪造日期。")
        } actions: {
            Button("记录游玩") {
                model.activeSheet = .sessionEditor(gameID: "", session: nil)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.games.isEmpty)
        }
    }

    private func sessionRow(_ session: PlaySession) -> some View {
        HStack(spacing: 12) {
            CoverView(title: model.game(id: session.gameId)?.title ?? "?", url: model.game(id: session.gameId)?.portraitCoverURL, cornerRadius: 6)
                .frame(width: 30, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.game(id: session.gameId)?.title ?? "未知游戏")
                    .font(.system(size: 12, weight: .semibold))
                HStack(spacing: 6) {
                    if let platform = session.platformName {
                        Text(platform)
                    }
                    if let note = session.note, !note.isEmpty {
                        Text(note).lineLimit(1)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }

            Spacer()

            if let started = session.startedAt, let ended = session.endedAt {
                Text("\(time(started)) – \(time(ended))")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            Text(Format.playtime(session.durationSeconds))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(width: 100, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("编辑") {
                model.activeSheet = .sessionEditor(gameID: session.gameId, session: session)
            }
            Button("删除", role: .destructive) {
                model.deleteSession(id: session.id)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                model.deleteSession(id: session.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                model.activeSheet = .sessionEditor(gameID: session.gameId, session: session)
            } label: {
                Label("编辑", systemImage: "pencil")
            }
        }
    }

    private func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
