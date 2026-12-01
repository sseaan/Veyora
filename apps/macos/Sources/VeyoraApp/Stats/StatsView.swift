import Charts
import SwiftUI
import VeyoraCore

struct StatsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var rangeDays = 30

    private var dataset: StatsDataset { model.statsDataset }

    private var summary: StatsSummary { Statistics.summarize(dataset) }

    private var streaks: StatsStreaks { Statistics.streaks(dataset, today: model.today) }

    private var trend: [StatsBucket] {
        let range = CivilDateRange(from: model.today.adding(days: -(rangeDays - 1)), to: model.today)
        return (try? Statistics.trend(dataset, granularity: .day, range: range, today: model.today)) ?? []
    }

    private var topGames: [GamePlaySummary] {
        Statistics.ranking(dataset, limit: 5).filter { $0.totalSeconds > 0 }
    }

    private var platforms: [PlatformTotal] {
        Statistics.platformRanking(dataset)
    }

    private var statuses: [StatusGroup] {
        Statistics.statusDistribution(dataset)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if summary.gameCount == 0 {
                        ContentUnavailableView {
                            Label("还没有可统计的数据", systemImage: "chart.bar")
                        } description: {
                            Text("添加游戏并记录游玩后，这里会显示时长、连续天数和排行。")
                        } actions: {
                            Button("新建游戏") { model.activeSheet = .gameEditor(id: nil) }
                                .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, minHeight: 380)
                    } else {
                        summaryTiles
                        if summary.sessionCount == 0 {
                            importOnlyNotice
                        } else {
                            streakAndTrend
                            topGamesSection
                        }
                        platformSection
                        statusSection
                    }
                }
                .padding(24)
                .frame(maxWidth: 980, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .navigationTitle("统计")
            .navigationSubtitle(summary.totalSeconds > 0 ? "累计 \(Format.playtime(summary.totalSeconds))" : "")
        }
    }

    private var summaryTiles: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            StatTile(title: "总时长", value: Format.playtime(summary.totalSeconds), symbol: "hourglass")
            StatTile(title: "本地会话", value: "\(summary.sessionCount) 次", symbol: "record.circle")
            StatTile(title: "活跃天数", value: "\(summary.activeDays) 天", symbol: "calendar")
            StatTile(title: "完成率", value: "\(Int((summary.completionRate * 100).rounded()))%", symbol: "checkmark.seal")
        }
    }

    private var importOnlyNotice: some View {
        SectionCard(title: "只有导入时长") {
            Text("导入的累计时长没有日期，因此不会出现在趋势、热力图或连续游玩中。手动记录一次游玩即可开始日期统计。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var streakAndTrend: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                StatTile(title: "当前连续", value: "\(streaks.current) 天", symbol: "flame")
                StatTile(title: "最长连续", value: "\(streaks.longest) 天", symbol: "crown")
                Spacer()
                Picker("范围", selection: $rangeDays) {
                    Text("30 天").tag(30)
                    Text("90 天").tag(90)
                    Text("一年").tag(365)
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
            }

            SectionCard(title: "游玩时长趋势") {
                if trend.allSatisfy({ $0.seconds == 0 }) {
                    Text("所选范围内没有游玩记录。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Chart(trend, id: \.key) { bucket in
                        BarMark(
                            x: .value("日期", bucket.start.utcDate, unit: .day),
                            y: .value("分钟", Double(bucket.seconds) / 60)
                        )
                        .foregroundStyle(Palette.accent.gradient)
                        .cornerRadius(2)
                    }
                    .chartYAxisLabel("分钟")
                    .frame(height: 180)
                }
            }
        }
    }

    private var topGamesSection: some View {
        SectionCard(title: "时长排行") {
            if topGames.isEmpty {
                Text("还没有时长数据。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 10) {
                    let maxSeconds = max(topGames.first?.totalSeconds ?? 1, 1)
                    ForEach(Array(topGames.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.system(size: 11, weight: .bold).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 18, alignment: .trailing)
                            Text(item.title)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .frame(width: 180, alignment: .leading)
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.quaternary)
                                    Capsule()
                                        .fill(Palette.accent.gradient)
                                        .frame(width: max(4, proxy.size.width * CGFloat(item.totalSeconds / maxSeconds)))
                                }
                            }
                            .frame(height: 8)
                            Text(Format.playtime(item.totalSeconds))
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 110, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private var platformSection: some View {
        SectionCard(title: "平台分布") {
            if platforms.isEmpty {
                Text("还没有平台数据。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(platforms.prefix(6)) { platform in
                        HStack {
                            Text(platform.platform)
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            if platform.importedSeconds > 0 {
                                Text("导入 \(Format.playtime(platform.importedSeconds))")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(Format.playtime(platform.totalSeconds))
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 110, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private var statusSection: some View {
        SectionCard(title: "状态分布") {
            HStack(spacing: 8) {
                ForEach(statuses.filter { $0.count > 0 }) { group in
                    VStack(spacing: 4) {
                        Text("\(group.count)")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                        StatusBadge(status: group.status, compact: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if statuses.allSatisfy({ $0.count == 0 }) {
                    Text("还没有游戏。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
