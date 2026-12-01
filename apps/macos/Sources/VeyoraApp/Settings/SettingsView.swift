import SwiftUI
import VeyoraCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    @State private var serverURL = ""
    @State private var token = ""
    @State private var deviceName = ""
    @State private var connecting = false
    @State private var syncError: String?
    @State private var loaded = false

    var body: some View {
        Form {
            syncSection
            deviceSection
            if !model.conflicts.isEmpty {
                conflictsSection
            }
            steamSection
            dataSection
            aboutSection
        }
        .formStyle(.grouped)
        .navigationTitle("设置")
        .onAppear(perform: load)
    }

    private var syncSection: some View {
        Section {
            TextField("服务地址", text: $serverURL, prompt: Text("https://veyora.example.com"))
                .textFieldStyle(.roundedBorder)
                .disabled(model.sync.isConfigured)

            SecureField("同步令牌", text: $token, prompt: Text(model.hasStoredToken ? "已保存在钥匙串（留空则不修改）" : "vey_…"))
                .textFieldStyle(.roundedBorder)
                .disabled(model.sync.isConfigured)

            HStack {
                if model.sync.isConfigured {
                    Button("断开同步", role: .destructive) {
                        model.disconnect()
                        serverURL = ""
                        token = ""
                    }
                    Button("立即同步") {
                        Task { await model.sync.syncNow() }
                    }
                    .disabled(model.sync.phase.isBusy)
                } else {
                    Button(connecting ? "连接中…" : "连接并同步") {
                        connect()
                    }
                    .disabled(connecting || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
                syncIndicator
            }

            if let syncError {
                Text(syncError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if model.sync.isConfigured {
                LabeledContent("状态") { Text(syncStatusText) }
                LabeledContent("待上传操作") { Text("\(model.sync.pendingCount)") }
                if model.sync.rejectedCount > 0 {
                    LabeledContent("被拒绝的操作") {
                        Text("\(model.sync.rejectedCount)")
                            .foregroundStyle(.orange)
                    }
                }
                if let last = model.sync.lastSyncAt {
                    LabeledContent("上次同步") { Text(Format.timestamp(last)) }
                }
            }
        } header: {
            Text("同步（自部署服务）")
        } footer: {
            Text("令牌保存在系统钥匙串，不会写入数据库或同步数据。断开同步不会删除本地记录。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var syncIndicator: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(model.sync.isConfigured ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 7, height: 7)
            Text(model.sync.isConfigured ? "已配置" : "仅本地")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var syncStatusText: String {
        switch model.sync.phase {
        case .disabled: return "已断开"
        case .idle: return "正常"
        case .syncing: return "同步中"
        case .offline: return "离线"
        case .failed(let message): return "失败：\(message)"
        }
    }

    private var deviceSection: some View {
        Section("设备") {
            LabeledContent("设备名称") {
                HStack {
                    TextField("", text: $deviceName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button("保存") {
                        model.setDeviceName(deviceName)
                    }
                    .disabled(deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || deviceName == model.store.device.displayName)
                }
            }
            LabeledContent("设备 ID") {
                Text(model.store.device.deviceId)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            }
            LabeledContent("平台") {
                Text("macOS · schema v\(model.store.schemaVersion)")
            }
        }
    }

    private var conflictsSection: some View {
        Section {
            ForEach(model.conflicts) { conflict in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(conflictTitle(conflict))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text(conflict.field)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        valueTag("本地", conflict.localValue)
                        valueTag("远端", conflict.remoteValue)
                    }
                    HStack {
                        Button("保留本地") {
                            model.resolveConflict(id: conflict.id, resolution: .keptLocal)
                        }
                        Button("保留远端") {
                            model.resolveConflict(id: conflict.id, resolution: .keptRemote)
                        }
                        Button("已手动合并") {
                            model.resolveConflict(id: conflict.id, resolution: .merged)
                        }
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("冲突（\(model.conflicts.count)）")
        } footer: {
            Text("两台设备同时修改同一字段时，胜出值会保留，另一份值保存在这里。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var steamSection: some View {
        Section {
            LabeledContent("Steam 导入") {
                Text("阶段 6 提供")
                    .foregroundStyle(.secondary)
            }
            Text("SteamID 与 Web API Key 将只保存在本机钥匙串；导入的累计时长会与手动会话分开统计。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Steam")
        }
    }

    private var dataSection: some View {
        Section("数据") {
            LabeledContent("数据库") {
                Text(model.store.database.databasePath)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            LabeledContent("游戏 / 会话") {
                Text("\(model.games.count) / \(model.sessions.count)")
            }
            LabeledContent("未解决的冲突") {
                Text("\(model.conflicts.count)")
            }
        }
    }

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("版本") { Text("Veyora 0.1.0（阶段 3）") }
            LabeledContent("同步契约") { Text("schema v\(SyncSchema.version)") }
            Text("本地优先：所有操作先写入本机 SQLite，网络恢复后再增量同步。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        serverURL = model.store.serverURL ?? ""
        deviceName = model.store.device.displayName
    }

    private func connect() {
        syncError = nil
        connecting = true
        Task {
            do {
                try await model.connect(serverURL: serverURL, token: token)
                token = ""
                serverURL = model.store.serverURL ?? serverURL
            } catch {
                syncError = error.localizedDescription
            }
            connecting = false
        }
    }

    private func conflictTitle(_ conflict: ConflictRecord) -> String {
        let entity = conflict.entityType == .game
            ? model.game(id: conflict.entityId)?.title
            : model.game(id: model.sessions.first(where: { $0.id == conflict.entityId })?.gameId ?? "")?.title
        return entity ?? conflict.entityId
    }

    private func valueTag(_ label: String, _ value: JSONValue) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(displayValue(value))
                .font(.system(size: 10))
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
    }

    private func displayValue(_ value: JSONValue) -> String {
        switch value {
        case .null: return "（空）"
        case .string(let text): return text
        case .bool(let flag): return flag ? "是" : "否"
        case .number(let number): return number == number.rounded() ? String(Int(number)) : String(number)
        case .array(let values): return values.compactMap(\.stringValue).joined(separator: ", ")
        case .object: return value.canonicalDescription
        }
    }
}
