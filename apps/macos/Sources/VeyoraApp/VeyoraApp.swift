import AppKit
import SwiftUI
import VeyoraCore

@main
struct VeyoraMainApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        model.sync.requestSync(debounce: .zero)
                    }
                }
        }
        .defaultSize(width: 940, height: 650)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建游戏") {
                    model.activeSheet = .gameEditor(id: nil)
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("记录游玩") {
                    model.activeSheet = .sessionEditor(gameID: "", session: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .saveItem) {
                Button("立即同步") {
                    Task { await model.sync.syncNow() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!model.sync.isConfigured)
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    /// One-time resize so existing installs pick up the smaller default window
    /// instead of restoring whatever frame they had before.
    private func applyDefaultWindowSize() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "window.defaultSizeApplied.v2") else { return }
        defaults.set(true, forKey: "window.defaultSizeApplied.v2")
        DispatchQueue.main.async {
            guard let window = NSApplication.shared.windows.first(where: { $0.isVisible }) else { return }
            window.setContentSize(NSSize(width: 940, height: 650))
            window.center()
        }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: applyDefaultWindowSize)
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .gameEditor(let id):
                GameEditorView(gameID: id)
                    .environmentObject(model)
            case .sessionEditor(let gameID, let session):
                SessionEditorView(preselectedGameID: gameID.isEmpty ? nil : gameID, editing: session)
                    .environmentObject(model)
            }
        }
        .sheet(isPresented: $model.showOnboarding) {
            OnboardingView()
                .environmentObject(model)
                .interactiveDismissDisabled()
        }
        .alert(item: $model.banner) { banner in
            Alert(
                title: Text(banner.isError ? "操作失败" : "提示"),
                message: Text(banner.message),
                dismissButton: .default(Text("好"))
            )
        }
        .overlay(alignment: .top) {
            if let message = model.initializationError {
                Text(message)
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(Color.orange.opacity(0.9))
                    .foregroundStyle(.white)
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    ForEach(AppModel.Section.allCases) { item in
                        Button {
                            model.section = item
                        } label: {
                            HStack(spacing: 8) {
                                Label(item.title, systemImage: item.symbol)
                                Spacer(minLength: 0)
                                if let count = badgeCount(for: item) {
                                    Text("\(count)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 7)
                            .contentShape(Rectangle())
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(model.section == item ? Color.accentColor.opacity(0.16) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: "gamecontroller.fill")
                            .foregroundStyle(Palette.accent)
                        Text("Veyora")
                            .font(.headline)
                    }
                    .padding(.bottom, 4)
                }
            }
            .listStyle(.sidebar)

            Divider()
            SyncStatusFooter()
                .environmentObject(model)
                .padding(12)
        }
    }

    private func badgeCount(for section: AppModel.Section) -> Int? {
        switch section {
        case .library:
            return model.games.isEmpty ? nil : model.games.count
        case .timeline:
            return model.sessions.isEmpty ? nil : model.sessions.count
        default:
            return nil
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.section {
        case .library:
            LibraryView()
        case .timeline:
            TimelineView()
        case .stats:
            StatsView()
        case .settings:
            SettingsView()
        }
    }
}

struct SyncStatusFooter: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(indicator)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                Task { await model.sync.syncNow() }
            } label: {
                Image(systemName: model.sync.phase.isBusy ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .disabled(!model.sync.isConfigured || model.sync.phase.isBusy)
            .help("立即同步")
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var indicator: Color {
        switch model.sync.phase {
        case .idle: return model.sync.pendingCount > 0 ? .orange : .green
        case .syncing: return Palette.accent
        case .offline, .failed: return .red
        case .disabled: return .secondary.opacity(0.5)
        }
    }

    private var statusText: String {
        switch model.sync.phase {
        case .disabled:
            return "仅本地"
        case .syncing:
            return "正在同步…"
        case .offline:
            return "离线，\(model.sync.pendingCount) 项待同步"
        case .failed:
            return model.sync.lastError ?? "同步失败"
        case .idle:
            if model.sync.pendingCount > 0 {
                return "\(model.sync.pendingCount) 项待同步"
            }
            if let date = model.sync.lastSyncAt {
                return "已同步 \(Format.timestamp(date))"
            }
            return "已连接"
        }
    }
}
