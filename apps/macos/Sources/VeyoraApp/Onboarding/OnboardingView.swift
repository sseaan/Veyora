import SwiftUI
import VeyoraCore

struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private enum Step { case welcome, sync }

    @State private var step: Step = .welcome
    @State private var serverURL = ""
    @State private var token = ""
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            footer
        }
        .frame(width: 560, height: 620)
        .background(.background)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome: welcome
        case .sync: syncSetup
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer(minLength: 0)
            HStack(spacing: 16) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Palette.accent.gradient)
                VStack(alignment: .leading, spacing: 4) {
                    Text("欢迎使用 Veyora")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("一个本地优先的个人游戏记录工具")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 16) {
                feature("internaldrive", "本地优先", "所有记录先写入本机 SQLite，离线也能完整使用；网络恢复后自动增量同步。")
                feature("clock.badge.checkmark", "逐次记录", "每次游玩记一条会话，时长、日期、平台和备注都由你决定。")
                feature("checkmark.shield", "数据属于你", "同步令牌保存在系统钥匙串；S3/WebDAV 将使用你自己的同步口令加密。")
            }

            Spacer(minLength: 0)
        }
        .padding(36)
    }

    private var syncSetup: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("配置同步（可选）")
                .font(.system(size: 24, weight: .bold, design: .rounded))
            Text("填写你自部署的 Veyora 同步服务。暂时跳过也可以，随时在设置里配置；S3 兼容存储与 WebDAV 需要客户端加密口令，只能在设置中配置。")
                .font(.callout)
                .foregroundStyle(.secondary)

            LabeledContent("服务地址") {
                TextField("", text: $serverURL, prompt: Text("http://127.0.0.1:8787"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 300)
            }
            LabeledContent("实例令牌") {
                SecureField("", text: $token, prompt: Text("vey_…"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 300)
            }

            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            Text("还没有服务？运行 veyora-server init 生成令牌，详见 docs/deployment.md。")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Spacer()
        }
        .padding(36)
    }

    private var footer: some View {
        HStack {
            if step == .sync {
                Button("上一步") { step = .welcome }
            }
            Spacer()
            switch step {
            case .welcome:
                Button("稍后配置，先开始记录") {
                    model.completeOnboarding()
                    dismiss()
                }
                Button("下一步：配置同步") { step = .sync }
                    .buttonStyle(.borderedProminent)
            case .sync:
                Button("跳过") {
                    model.completeOnboarding()
                    dismiss()
                }
                Button(connecting ? "连接中…" : "连接并开始") {
                    connect()
                }
                .buttonStyle(.borderedProminent)
                .disabled(connecting || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func connect() {
        error = nil
        connecting = true
        Task {
            do {
                try await model.connect(serverURL: serverURL, token: token)
                model.completeOnboarding()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            connecting = false
        }
    }
}
