import SwiftUI
import VeyoraCore

struct SessionEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let preselectedGameID: String?
    let editing: PlaySession?

    @State private var gameID = ""
    @State private var playedOnDate = Date()
    @State private var hours = 1
    @State private var minutes = 0
    @State private var useExactTimes = false
    @State private var startedAt = Date().addingTimeInterval(-3600)
    @State private var endedAt = Date()
    @State private var platformName = ""
    @State private var note = ""
    @State private var issueText: String?
    @State private var loaded = false

    private var durationSeconds: Int64 {
        if useExactTimes {
            return max(0, Int64(endedAt.timeIntervalSince(startedAt)))
        }
        return Int64((hours * 60 + minutes) * 60)
    }

    private var playedOn: CivilDate {
        useExactTimes ? CivilDate(date: startedAt) : CivilDate(date: playedOnDate)
    }

    private var effectivePlatform: String {
        let trimmed = platformName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return model.game(id: gameID)?.primaryPlatform ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                Section {
                    if preselectedGameID == nil {
                        Picker("游戏", selection: $gameID) {
                            Text("选择游戏").tag("")
                            ForEach(model.games) { game in
                                Text(game.title).tag(game.id)
                            }
                        }
                    } else if let game = model.game(id: gameID) {
                        LabeledContent("游戏") {
                            HStack(spacing: 6) {
                                CoverView(title: game.title, url: game.portraitCoverURL, cornerRadius: 4)
                                    .frame(width: 22, height: 29)
                                Text(game.title)
                            }
                        }
                    }

                    DatePicker("游玩日期", selection: $playedOnDate, displayedComponents: .date)
                }

                Section("时长") {
                    if useExactTimes {
                        DatePicker("开始", selection: $startedAt)
                        DatePicker("结束", selection: $endedAt)
                        LabeledContent("时长") {
                            Text(Format.playtime(durationSeconds))
                                .monospacedDigit()
                        }
                    } else {
                        HStack(spacing: 12) {
                            Stepper(value: $hours, in: 0...24) {
                                Text("\(hours) 小时")
                                    .monospacedDigit()
                            }
                            Stepper(value: $minutes, in: 0...59, step: 5) {
                                Text("\(minutes) 分")
                                    .monospacedDigit()
                            }
                        }
                        HStack(spacing: 8) {
                            ForEach([30, 60, 90, 120], id: \.self) { preset in
                                Button("\(preset) 分") {
                                    hours = preset / 60
                                    minutes = preset % 60
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    Toggle("记录精确开始/结束时间", isOn: $useExactTimes.animation())
                        .onChange(of: useExactTimes) { _, enabled in
                            if enabled {
                                let now = Date()
                                endedAt = now
                                startedAt = now.addingTimeInterval(-Double(max(durationSeconds, 60)))
                            }
                        }
                }

                Section("可选信息") {
                    TextField("平台", text: $platformName, prompt: Text(effectivePlatform.isEmpty ? "例如 Steam" : effectivePlatform))
                        .textFieldStyle(.roundedBorder)
                    TextEditor(text: $note)
                        .font(.body)
                        .frame(minHeight: 70)
                        .overlay(alignment: .topLeading) {
                            if note.isEmpty {
                                Text("这次游玩做了什么？")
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
        .frame(width: 480, height: 600)
        .onAppear(perform: load)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.badge.checkmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(editing == nil ? "记录游玩" : "编辑会话")
                    .font(.headline)
                Text("只填日期和时长也可以保存")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
    }

    private var footer: some View {
        HStack {
            Text(Format.playtime(durationSeconds))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(editing == nil ? "保存" : "更新") { save() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(gameID.isEmpty || durationSeconds <= 0)
        }
        .padding(16)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let editing {
            gameID = editing.gameId
            playedOnDate = editing.playedOn.utcDate
            hours = Int(editing.durationSeconds / 3600)
            minutes = Int((editing.durationSeconds % 3600) / 60)
            if let start = editing.startedAt, let end = editing.endedAt {
                useExactTimes = true
                startedAt = start
                endedAt = end
            }
            platformName = editing.platformName ?? ""
            note = editing.note ?? ""
        } else if let preselectedGameID {
            gameID = preselectedGameID
            if let game = model.game(id: preselectedGameID) {
                platformName = game.primaryPlatform ?? ""
            }
        } else if let first = model.games.first {
            gameID = first.id
        }
    }

    private func save() {
        guard !gameID.isEmpty else {
            issueText = "请选择游戏"
            return
        }
        let draft = SessionDraft(
            gameId: gameID,
            playedOn: playedOn,
            startedAt: useExactTimes ? startedAt : nil,
            endedAt: useExactTimes ? endedAt : nil,
            durationSeconds: durationSeconds,
            platformName: platformName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : platformName,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : note
        )

        var probe = draft.makeSession(now: Date())
        probe.platformName = draft.platformName
        probe.note = draft.note
        let issues = SessionValidator.validate(probe)
        if let first = issues.first {
            issueText = "\(first.field)：\(first.message)"
            return
        }

        if let editing {
            model.updateSession(id: editing.id) { session in
                session.gameId = draft.gameId
                session.playedOn = draft.playedOn
                session.startedAt = draft.startedAt
                session.endedAt = draft.endedAt
                session.durationSeconds = draft.durationSeconds
                session.platformName = draft.platformName
                session.note = draft.note
            }
        } else {
            model.createSession(draft)
        }
        dismiss()
    }
}
