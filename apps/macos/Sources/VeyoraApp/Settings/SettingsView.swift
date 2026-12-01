import SwiftUI
import VeyoraCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    // Backend selection + forms
    @State private var backendKind: SyncBackendKind = .selfHosted
    @State private var goURL = ""
    @State private var goToken = ""
    @State private var s3Endpoint = ""
    @State private var s3Bucket = ""
    @State private var s3Region = "us-east-1"
    @State private var s3Prefix = "veyora-sync"
    @State private var s3AccessKeyId = ""
    @State private var s3Secret = ""
    @State private var s3PathStyle = false
    @State private var webdavURL = ""
    @State private var webdavPrefix = "veyora-sync"
    @State private var webdavUser = ""
    @State private var webdavPassword = ""
    @State private var passphrase = ""
    @State private var passphraseAccepted = false
    @State private var switchAccepted = false

    @State private var deviceName = ""
    @State private var steamID = ""
    @State private var steamKey = ""
    @State private var sgdbKey = ""
    @State private var showLastReport = false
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
        .sheet(isPresented: previewBinding) {
            SteamImportSheet()
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        Section {
            if model.sync.isConfigured {
                connectedRows
            } else {
                Picker("同步方式", selection: $backendKind) {
                    ForEach(SyncBackendKind.allCases, id: \.self) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                Text(backendKind.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                switch backendKind {
                case .selfHosted: goFields
                case .s3: s3Fields
                case .webdav: webdavFields
                }

                if backendKind.requiresPassphrase {
                    passphraseFields
                }

                switchWarning
                connectRow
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
            Text("同步")
        } footer: {
            Text(syncFooter)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var connectedRows: some View {
        Group {
            LabeledContent("后端") {
                Text(model.sync.backend?.label ?? "—")
            }
            if model.sync.backend != nil {
                let configuration = model.sync.currentConfiguration
                switch configuration.kind {
                case .selfHosted:
                    LabeledContent("服务地址") {
                        Text(configuration.goServerURL)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                    }
                case .s3:
                    LabeledContent("Endpoint") {
                        Text(configuration.s3.endpoint)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    LabeledContent("Bucket / 前缀") {
                        Text("\(configuration.s3.bucket) / \(configuration.s3.prefix)")
                            .font(.system(size: 11, design: .monospaced))
                    }
                case .webdav:
                    LabeledContent("目录") {
                        Text("\(configuration.webdav.baseURL)/\(configuration.webdav.prefix)")
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
            }
            HStack {
                Button("断开同步", role: .destructive) {
                    model.disconnect()
                    resetForms()
                }
                Button("立即同步") {
                    Task { await model.sync.syncNow() }
                }
                .disabled(model.sync.phase.isBusy)
                Spacer()
                syncIndicator
            }
        }
    }

    private var goFields: some View {
        Group {
            TextField("服务地址", text: $goURL, prompt: Text("https://veyora.example.com"))
                .textFieldStyle(.roundedBorder)
            SecureField(
                "同步令牌",
                text: $goToken,
                prompt: Text(model.hasStoredToken ? "已保存在钥匙串（留空则不修改）" : "vey_…")
            )
            .textFieldStyle(.roundedBorder)
        }
    }

    private var s3Fields: some View {
        Group {
            TextField("Endpoint", text: $s3Endpoint, prompt: Text("https://s3.us-east-1.amazonaws.com"))
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                TextField("Bucket", text: $s3Bucket, prompt: Text("veyora-sync"))
                    .textFieldStyle(.roundedBorder)
                TextField("Region", text: $s3Region, prompt: Text("us-east-1"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130)
            }
            TextField("前缀", text: $s3Prefix, prompt: Text("veyora-sync"))
                .textFieldStyle(.roundedBorder)
            Toggle("使用路径风格地址（MinIO / 自建 S3）", isOn: $s3PathStyle)
                .font(.callout)
            TextField("Access Key ID", text: $s3AccessKeyId, prompt: Text("AKIA…"))
                .textFieldStyle(.roundedBorder)
            SecureField(
                "Secret Access Key",
                text: $s3Secret,
                prompt: Text(model.hasStoredSecret(CredentialKeys.s3Secret) ? "已保存在钥匙串（留空则不修改）" : "••••••••")
            )
            .textFieldStyle(.roundedBorder)
        }
    }

    private var webdavFields: some View {
        Group {
            TextField(
                "目录地址",
                text: $webdavURL,
                prompt: Text("https://dav.example.com/remote.php/dav/files/me/Veyora")
            )
            .textFieldStyle(.roundedBorder)
            TextField("子目录", text: $webdavPrefix, prompt: Text("veyora-sync"))
                .textFieldStyle(.roundedBorder)
            TextField("用户名", text: $webdavUser, prompt: Text("me"))
                .textFieldStyle(.roundedBorder)
            SecureField(
                "密码 / 应用密码",
                text: $webdavPassword,
                prompt: Text(model.hasStoredSecret(CredentialKeys.webdavPassword) ? "已保存在钥匙串（留空则不修改）" : "••••••••")
            )
            .textFieldStyle(.roundedBorder)
        }
    }

    private var passphraseFields: some View {
        Group {
            SecureField(
                "同步口令",
                text: $passphrase,
                prompt: Text(
                    model.hasStoredSecret(CredentialKeys.passphrase)
                        ? "已保存在钥匙串（留空则不修改）"
                        : "至少 8 个字符"
                )
            )
            .textFieldStyle(.roundedBorder)
            Toggle("我已理解：同步口令遗忘后远端数据无法解密，也无法找回", isOn: $passphraseAccepted)
                .font(.callout)
                .disabled(model.hasStoredSecret(CredentialKeys.passphrase) && passphrase.isEmpty)
        }
    }

    @ViewBuilder
    private var switchWarning: some View {
        let plan = model.sync.switchPlan(to: backendKind)
        if plan.requiresConfirmation {
            VStack(alignment: .leading, spacing: 6) {
                Text("切换后端确认")
                    .font(.callout.weight(.semibold))
                ForEach(plan.warnings, id: \.self) { warning in
                    Text("• \(warning)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("我已确认切换到「\(backendKind.label)」", isOn: $switchAccepted)
                    .font(.callout)
            }
            .padding(8)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var connectRow: some View {
        HStack {
            Button(connecting ? "连接中…" : "连接并同步") {
                connect()
            }
            .disabled(connecting || !canConnect)
            .buttonStyle(.borderedProminent)
            Spacer()
            syncIndicator
        }
    }

    private var canConnect: Bool {
        if backendKind.requiresPassphrase {
            let hasStored = model.hasStoredSecret(CredentialKeys.passphrase)
            guard passphrase.count >= 8 || (passphrase.isEmpty && hasStored) else { return false }
            guard passphraseAccepted || (passphrase.isEmpty && hasStored) else { return false }
        }
        let plan = model.sync.switchPlan(to: backendKind)
        if plan.requiresConfirmation && !switchAccepted { return false }
        switch backendKind {
        case .selfHosted:
            return !goURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (!goToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.hasStoredToken)
        case .s3:
            return !s3Endpoint.isEmpty && !s3Bucket.isEmpty && !s3AccessKeyId.isEmpty
                && (!s3Secret.isEmpty || model.hasStoredSecret(CredentialKeys.s3Secret))
        case .webdav:
            return !webdavURL.isEmpty && !webdavUser.isEmpty
                && (!webdavPassword.isEmpty || model.hasStoredSecret(CredentialKeys.webdavPassword))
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

    private var syncFooter: String {
        if backendKind.requiresPassphrase || (model.sync.backend?.requiresPassphrase == true) {
            return "口令与访问凭据只保存在系统钥匙串。S3/WebDAV 的远端对象经 AES-256-GCM 加密，口令不上传、不进入同步数据；忘记口令后应用无法恢复远端数据，但本地数据不受影响。"
        }
        return "令牌保存在系统钥匙串，不会写入数据库或同步数据。断开同步不会删除本地记录。"
    }

    // MARK: - Other sections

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
            TextField("SteamID64", text: $steamID, prompt: Text("7656119…（17 位数字）"))
                .textFieldStyle(.roundedBorder)
            SecureField(
                "Steam Web API Key",
                text: $steamKey,
                prompt: Text(model.hasSteamAPIKey ? "已保存在钥匙串（留空则沿用）" : "32 位十六进制")
            )
            .textFieldStyle(.roundedBorder)

            HStack {
                Button(model.steamBusy ? "读取中…" : "验证并预览") {
                    Task {
                        await model.prepareSteamPreview(steamID: steamID, apiKey: steamKey)
                        steamKey = ""
                    }
                }
                .disabled(model.steamBusy || steamID.trimmingCharacters(in: .whitespaces).isEmpty)
                .buttonStyle(.borderedProminent)

                if model.hasSteamAPIKey {
                    Button("清除 Steam 凭据") {
                        model.clearSteamCredentials()
                        steamID = ""
                        steamKey = ""
                    }
                }
                Spacer()
                if let report = model.lastSteamReport {
                    Button("上次导入报告") { showLastReport.toggle() }
                        .controlSize(.small)
                }
            }

            if let error = model.steamError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if showLastReport, let report = model.lastSteamReport {
                VStack(alignment: .leading, spacing: 4) {
                    Text(report.summary)
                        .font(.caption.weight(.medium))
                    if !report.skipped.isEmpty {
                        Text("跳过：\(report.skipped.map { "\($0.title ?? $0.appId)（\($0.reason)）" }.joined(separator: "、"))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !report.failed.isEmpty {
                        Text("失败：\(report.failed.map { "\($0.title ?? $0.appId)（\($0.reason)）" }.joined(separator: "、"))")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
            }

            Divider()

            HStack {
                Text("SteamGridDB 艺术图（可选）")
                    .font(.callout.weight(.medium))
                Spacer()
                if model.hasSGDBAPIKey {
                    Button("清除 Key") { model.clearSGDBKey() }
                        .controlSize(.small)
                }
            }
            SecureField(
                "SteamGridDB API Key",
                text: $sgdbKey,
                prompt: Text(model.hasSGDBAPIKey ? "已保存在钥匙串" : "可选；用于更换封面/横幅")
            )
            .textFieldStyle(.roundedBorder)
            HStack {
                Button("保存 Key") {
                    do {
                        try model.saveSGDBKey(sgdbKey)
                        sgdbKey = ""
                    } catch {
                        model.banner = AppModel.Banner(message: error.localizedDescription)
                    }
                }
                .disabled(sgdbKey.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
                Text("艺术图选择随同步数据同步；图片只保存链接。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        } header: {
            Text("Steam")
        } footer: {
            Text("SteamID 与 API Key 只保存在本机；导入的累计时长与手动会话分开统计，Steam 也不提供历史逐次会话。导入前会先显示预览。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var previewBinding: Binding<Bool> {
        Binding(
            get: { model.steamPreview != nil },
            set: { if !$0 { model.steamPreview = nil } }
        )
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
            LabeledContent("版本") { Text("Veyora 0.1.0（阶段 5）") }
            LabeledContent("同步契约") { Text("schema v\(SyncSchema.version) · sync-v1") }
            Text("本地优先：所有操作先写入本机 SQLite，网络恢复后再增量同步。三种后端共用同一套操作日志、游标与冲突规则。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions

    private func load() {
        guard !loaded else { return }
        loaded = true
        let configuration = model.sync.currentConfiguration
        backendKind = configuration.kind
        goURL = configuration.goServerURL
        s3Endpoint = configuration.s3.endpoint
        s3Bucket = configuration.s3.bucket
        s3Region = configuration.s3.region.isEmpty ? "us-east-1" : configuration.s3.region
        s3Prefix = configuration.s3.prefix.isEmpty ? "veyora-sync" : configuration.s3.prefix
        s3AccessKeyId = configuration.s3.accessKeyId
        s3PathStyle = configuration.s3.pathStyle ?? false
        webdavURL = configuration.webdav.baseURL
        webdavPrefix = configuration.webdav.prefix.isEmpty ? "veyora-sync" : configuration.webdav.prefix
        webdavUser = configuration.webdav.username
        deviceName = model.store.device.displayName
        steamID = model.steamID
    }

    private func resetForms() {
        goURL = ""
        goToken = ""
        s3Endpoint = ""
        s3Bucket = ""
        s3Region = "us-east-1"
        s3Prefix = "veyora-sync"
        s3AccessKeyId = ""
        s3Secret = ""
        s3PathStyle = false
        webdavURL = ""
        webdavPrefix = "veyora-sync"
        webdavUser = ""
        webdavPassword = ""
        passphrase = ""
        passphraseAccepted = false
        switchAccepted = false
        backendKind = .selfHosted
    }

    private func connect() {
        syncError = nil
        connecting = true
        let stored = BackendSecrets.read(from: model.credentials)
        // Start from the persisted values so connecting one backend never
        // erases the other backends' forms.
        var configuration = model.store.loadBackendConfiguration()
        configuration.kind = backendKind
        var secrets = stored
        switch backendKind {
        case .selfHosted:
            configuration.goServerURL = goURL
            if !goToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                secrets.goToken = goToken
            }
        case .s3:
            configuration.s3 = S3Configuration(
                endpoint: s3Endpoint,
                bucket: s3Bucket,
                region: s3Region,
                prefix: s3Prefix,
                accessKeyId: s3AccessKeyId,
                pathStyle: s3PathStyle
            )
            if !s3Secret.isEmpty { secrets.s3SecretAccessKey = s3Secret }
            if !passphrase.isEmpty { secrets.passphrase = passphrase }
        case .webdav:
            configuration.webdav = WebDAVConfiguration(
                baseURL: webdavURL,
                prefix: webdavPrefix,
                username: webdavUser
            )
            if !webdavPassword.isEmpty { secrets.webdavPassword = webdavPassword }
            if !passphrase.isEmpty { secrets.passphrase = passphrase }
        }

        Task {
            do {
                try await model.connect(
                    configuration: configuration,
                    secrets: secrets,
                    confirmed: switchAccepted || !model.sync.switchPlan(to: backendKind).requiresConfirmation
                )
                goToken = ""
                s3Secret = ""
                webdavPassword = ""
                passphrase = ""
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
