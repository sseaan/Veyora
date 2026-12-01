import SwiftUI
import VeyoraCore

struct GameEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let gameID: String?

    @State private var title = ""
    @State private var platforms = "Steam"
    @State private var status: GameStatus = .backlog
    @State private var hasRating = false
    @State private var rating = 8.0
    @State private var tags = ""
    @State private var genres = ""
    @State private var releaseYear = ""
    @State private var hasStarted = false
    @State private var startedAt = Date()
    @State private var hasCompleted = false
    @State private var completedAt = Date()
    @State private var notes = ""
    @State private var coverURL = ""
    @State private var source: GameSource = .local
    @State private var sourceGameId = ""
    @State private var importedPlaytimeSeconds: Int64 = 0
    @State private var issueText: String?
    @State private var loaded = false

    private var isEditing: Bool { gameID != nil }
    private var original: Game? { gameID.flatMap(model.game(id:)) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                Section("基本信息") {
                    TextField("标题", text: $title, prompt: Text("例如：Hades"))
                        .textFieldStyle(.roundedBorder)

                    if isEditing {
                        LabeledContent("来源") {
                            Text(sourceLabel)
                                .foregroundStyle(.secondary)
                        }
                    }

                    TextField("平台（用逗号分隔）", text: $platforms, prompt: Text("Steam, Switch"))
                        .textFieldStyle(.roundedBorder)

                    Picker("状态", selection: $status) {
                        ForEach(GameStatus.allCases, id: \.self) { status in
                            Text(status.label).tag(status)
                        }
                    }

                    Toggle("评分", isOn: $hasRating.animation())
                    if hasRating {
                        HStack {
                            Slider(value: $rating, in: 0...10, step: 0.5)
                            Text(Format.rating(rating))
                                .monospacedDigit()
                                .frame(width: 34, alignment: .trailing)
                        }
                    }

                    TextField("发行年份", text: $releaseYear, prompt: Text("可选，例如 2020"))
                        .textFieldStyle(.roundedBorder)
                }

                Section("分类") {
                    TextField("标签（用逗号分隔）", text: $tags, prompt: Text("roguelike, 短流程"))
                        .textFieldStyle(.roundedBorder)
                    TextField("类型（用逗号分隔）", text: $genres, prompt: Text("Action, RPG"))
                        .textFieldStyle(.roundedBorder)
                    if isEditing {
                        TextField("封面 URL", text: $coverURL, prompt: Text("https://…"))
                            .textFieldStyle(.roundedBorder)
                    }
                }

                Section("日期") {
                    Toggle("开始日期", isOn: $hasStarted.animation())
                    if hasStarted {
                        DatePicker("", selection: $startedAt, displayedComponents: .date)
                            .labelsHidden()
                    }
                    Toggle("完成日期", isOn: $hasCompleted.animation())
                    if hasCompleted {
                        DatePicker("", selection: $completedAt, displayedComponents: .date)
                            .labelsHidden()
                    }
                }

                Section("备注") {
                    TextEditor(text: $notes)
                        .font(.body)
                        .frame(minHeight: 90)
                        .overlay(alignment: .topLeading) {
                            if notes.isEmpty {
                                Text("关于这个游戏的整体备注")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                if let issueText {
                    Section {
                        Text(issueText)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            footer
        }
        .frame(width: 520, height: 640)
        .onAppear(perform: load)
        .onChange(of: status) { _, newValue in
            if newValue == .completed && !hasCompleted {
                hasCompleted = true
                completedAt = Date()
            }
        }
    }

    private var sourceLabel: String {
        if source == .steam {
            return "Steam" + (sourceGameId.isEmpty ? "" : " · App \(sourceGameId)")
        }
        return "本地"
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: isEditing ? "pencil" : "plus.square")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(isEditing ? "编辑游戏" : "新建游戏")
                    .font(.headline)
                Text(isEditing ? "修改会记录为一条同步操作" : "只填标题也能保存，其他信息可以以后再补")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
    }

    private var footer: some View {
        HStack {
            if importedPlaytimeSeconds > 0 {
                Text("导入时长 \(Format.playtime(importedPlaytimeSeconds)) 不会被编辑覆盖")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(isEditing ? "保存" : "创建") { save() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(16)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let game = original else { return }
        title = game.title
        platforms = game.platformNames.joined(separator: ", ")
        status = game.status
        hasRating = game.rating != nil
        rating = game.rating ?? 8
        tags = game.tags.joined(separator: ", ")
        genres = game.genres.joined(separator: ", ")
        releaseYear = game.releaseYear.map(String.init) ?? ""
        hasStarted = game.startedAt != nil
        startedAt = game.startedAt?.utcDate ?? Date()
        hasCompleted = game.completedAt != nil
        completedAt = game.completedAt?.utcDate ?? Date()
        notes = game.notes ?? ""
        coverURL = game.coverURL ?? ""
        source = game.source
        sourceGameId = game.sourceGameId ?? ""
        importedPlaytimeSeconds = game.importedPlaytimeSeconds
    }

    private func save() {
        let platformList = splitList(platforms)
        var platformNames = platformList.isEmpty ? [] : platformList
        if platformNames.isEmpty && !sourceGameId.isEmpty { platformNames = ["Steam"] }

        let year = Int(releaseYear.trimmingCharacters(in: .whitespacesAndNewlines))
        let started = hasStarted ? CivilDate(date: startedAt) : nil
        let completed = hasCompleted ? CivilDate(date: completedAt) : nil

        if isEditing, var game = original {
            game.title = title
            game.platformNames = platformNames
            game.status = status
            game.rating = hasRating ? rating : nil
            game.tags = splitList(tags)
            game.genres = splitList(genres)
            game.releaseYear = year
            game.startedAt = started
            game.completedAt = completed
            game.notes = notes.isEmpty ? nil : notes
            game.coverURL = coverURL.isEmpty ? nil : coverURL
            let issues = GameValidator.validate(game)
            if let first = issues.first {
                issueText = "\(first.field)：\(first.message)"
                return
            }
            model.updateGame(id: game.id) { current in
                current = game
                current.fieldVersions = self.original?.fieldVersions ?? current.fieldVersions
            }
        } else {
            let draft = GameDraft(
                title: title,
                platformNames: platformNames.isEmpty ? ["Steam"] : platformNames,
                status: status,
                rating: hasRating ? rating : nil,
                tags: splitList(tags),
                genres: splitList(genres),
                releaseYear: year,
                startedAt: started,
                completedAt: completed,
                notes: notes.isEmpty ? nil : notes
            )
            var probe = draft.makeGame(now: Date())
            probe.normalizedTitle = NormalizeTitle.apply(title)
            probe.platformNames = platformNames.isEmpty ? ["Steam"] : platformNames
            probe.tags = splitList(tags)
            probe.genres = splitList(genres)
            let issues = GameValidator.validate(probe)
            if let first = issues.first {
                issueText = "\(first.field)：\(first.message)"
                return
            }
            model.createGame(draft)
        }
        dismiss()
    }

    private func splitList(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
