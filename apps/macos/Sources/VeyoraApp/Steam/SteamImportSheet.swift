import SwiftUI
import VeyoraCore

/// Preview, confirmation and result for a Steam library import. The sheet stays
/// open after importing so the report is shown in context.
struct SteamImportSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var report: SteamImportReport?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            if let report {
                reportHeader(report)
                Divider()
                reportBody(report)
                Divider()
                reportFooter
            } else {
                header
                Divider()
                if let preview = model.steamPreview {
                    list(preview)
                } else {
                    ContentUnavailableView("没有预览数据", systemImage: "tray")
                }
                Divider()
                footer
            }
        }
        .frame(width: 720, height: 620)
    }

    // MARK: Preview

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Steam 导入预览")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Spacer()
                if let preview = model.steamPreview {
                    Text("\(preview.profile.personaName) · \(preview.profile.steamID)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            if let preview = model.steamPreview {
                HStack(spacing: 14) {
                    count("新增", preview.added, .green)
                    count("更新", preview.updated, .blue)
                    count("无变化", preview.unchanged, .secondary)
                    count("跳过", preview.skipped, .orange)
                    Spacer()
                    Text("Steam 累计 \(Format.playtime(preview.totalImportedSeconds))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                ForEach(preview.warnings, id: \.self) { warning in
                    Text("• \(warning)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
    }

    private func count(_ label: String, _ value: Int, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text("\(value)")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.1), in: Capsule())
    }

    private func list(_ preview: SteamImportPreview) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(preview.candidates) { candidate in
                    HStack(spacing: 10) {
                        actionBadge(candidate.action)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.title)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            HStack(spacing: 8) {
                                Text(candidate.appID)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                if candidate.titleFallback {
                                    Text("名称缺失")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.orange)
                                }
                                if candidate.playtimeSeconds > 0 {
                                    Text(Format.playtime(candidate.playtimeSeconds))
                                        .font(.system(size: 9))
                                        .foregroundStyle(.tertiary)
                                }
                                if let reason = candidate.reason {
                                    Text(reason)
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 7)
                    Divider().padding(.leading, 20)
                }
            }
        }
    }

    private func actionBadge(_ action: SteamAction) -> some View {
        let (label, color): (String, Color) = {
            switch action {
            case .create: return ("新增", .green)
            case .update: return ("更新", .blue)
            case .unchanged: return ("无变化", .secondary)
            case .skip: return ("跳过", .orange)
            }
        }()
        return Text(label)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
            .frame(width: 54, alignment: .center)
    }

    private var footer: some View {
        HStack {
            if let error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }
            Spacer()
            Button("取消") {
                model.steamPreview = nil
                dismiss()
            }
            Button(model.steamBusy ? "导入中…" : "确认导入") {
                importNow()
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.steamBusy || model.steamPreview?.isEmpty != false)
        }
        .padding(16)
    }

    private func importNow() {
        error = nil
        guard let preview = model.steamPreview else { return }
        do {
            report = try model.applySteamImport(preview)
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Report

    private func reportHeader(_ report: SteamImportReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("导入完成")
                .font(.system(size: 20, weight: .bold, design: .rounded))
            Text(report.summary)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private func reportBody(_ report: SteamImportReport) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(report.skipped, id: \.appId) { issue in
                    issueRow("跳过", issue, .orange)
                }
                ForEach(report.failed, id: \.appId) { issue in
                    issueRow("失败", issue, .red)
                }
                if report.skipped.isEmpty && report.failed.isEmpty {
                    Text("所有项目都按预期处理。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func issueRow(_ label: String, _ issue: SteamImportIssue, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.12), in: Capsule())
            Text(issue.title ?? issue.appId)
                .font(.system(size: 11))
            Spacer()
            Text(issue.reason)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private var reportFooter: some View {
        HStack {
            Text("报告只保存在本机。")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            Button("完成") {
                model.steamPreview = nil
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
    }
}
