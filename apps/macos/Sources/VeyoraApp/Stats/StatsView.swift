import Charts
import SwiftUI
import VeyoraCore

/// Full dashboard: range presets, trend, heatmap, streaks, rankings, groupings
/// and the derived backlog curve. Statistics are computed once per change and
/// cached in `dashboard`, so scrolling never recomputes them.
struct StatsView: View {
    @EnvironmentObject private var model: AppModel

    @State private var preset: StatsRangePreset = .last30
    @State private var granularity: StatsGranularity = .day
    @State private var dashboard: StatsDashboard?
    @State private var groupKind: StatsGroupKind = .tag
    @State private var rankingLimit = 10
    @State private var groupLimit = 8

    enum StatsGroupKind: String, CaseIterable {
        case tag, genre, year

        var label: String {
            switch self {
            case .tag: return "标签"
            case .genre: return "类型"
            case .year: return "发行年份"
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let dashboard {
                        if dashboard.emptyState.noGames {
                            noGamesState
                        } else {
                            rangeBar(dashboard)
                            summaryGrid(dashboard)
                            if !dashboard.warnings.isEmpty {
                                warnings(dashboard)
                            }
                            if dashboard.emptyState.onlyImported {
                                importOnlyNotice
                            } else if !dashboard.rangeHasSessions {
                                rangeEmptyState(dashboard)
                            }
                            if let comparison = dashboard.comparison {
                                comparisonCard(comparison)
                            }
                            if dashboard.emptyState.canShowDateStats {
                                trendCard(dashboard)
                                heatmapCard(dashboard)
                                streakCard(dashboard)
                            }
                            rankingCard(dashboard)
                            platformCard(dashboard)
                            statusCard(dashboard)
                            groupCard(dashboard)
                            if !dashboard.backlog.isEmpty {
                                backlogCard(dashboard)
                            }
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 320)
                    }
                }
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(24)
            }
            .navigationTitle("统计")
            .navigationSubtitle(dashboard.map { subtitle($0) } ?? "")
            .onAppear(perform: refresh)
            .onChange(of: preset) { _, _ in refresh() }
            .onChange(of: granularity) { _, _ in refresh() }
            .onChange(of: model.dataRevision) { _, _ in refresh() }
        }
    }

    private func subtitle(_ dashboard: StatsDashboard) -> String {
        guard dashboard.range.from != nil, dashboard.range.to != nil else { return "" }
        return "\(Format.playtime(dashboard.period.totalSeconds)) · \(dashboard.period.sessions) 次会话"
    }

    private func refresh() {
        dashboard = Statistics.dashboard(
            model.statsDataset,
            preset: preset,
            granularity: granularity,
            today: model.today
        )
    }

    // MARK: - Range

    private func rangeBar(_ dashboard: StatsDashboard) -> some View {
        HStack(spacing: 8) {
            ForEach(StatsRangePreset.allCases, id: \.self) { value in
                Button(value.label) {
                    preset = value
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: preset == value ? .semibold : .regular))
                .foregroundStyle(preset == value ? .white : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    preset == value ? Palette.accent : Color.secondary.opacity(0.1),
                    in: Capsule()
                )
            }
            Spacer()
            Picker("趋势粒度", selection: $granularity) {
                Text("日").tag(StatsGranularity.day)
                Text("周").tag(StatsGranularity.week)
                Text("月").tag(StatsGranularity.month)
            }
            .pickerStyle(.segmented)
            .frame(width: 160)
            .labelsHidden()
        }
    }

    // MARK: - Summary

    private func summaryGrid(_ dashboard: StatsDashboard) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            StatTile(
                title: "总时长",
                value: Format.playtime(dashboard.summary.totalSeconds),
                symbol: "hourglass",
                detail: "本地 \(Format.playtime(dashboard.summary.totalLocalSeconds)) · 导入 \(Format.playtime(dashboard.summary.totalImportedSeconds))"
            )
            StatTile(
                title: "区间时长",
                value: Format.playtime(dashboard.period.totalSeconds),
                symbol: "calendar.badge.clock",
                detail: "\(dashboard.period.sessions) 次会话 · \(dashboard.period.activeDays) 天"
            )
            StatTile(
                title: "会话 / 活跃天数",
                value: "\(dashboard.summary.sessionCount) / \(dashboard.summary.activeDays)",
                symbol: "record.circle",
                detail: "平均 \(Format.playtime(dashboard.summary.averageSessionSeconds))"
            )
            StatTile(
                title: "完成率",
                value: "\(Int((dashboard.summary.completionRate * 100).rounded()))%",
                symbol: "checkmark.seal",
                detail: "已完成 \(dashboard.summary.completedCount) / \(dashboard.summary.gameCount)"
            )
            StatTile(
                title: "待玩 backlog",
                value: "\(dashboard.summary.backlogCount)",
                symbol: "tray.full",
                detail: "在玩 \(dashboard.summary.playingCount) · 暂停 \(dashboard.summary.pausedCount) · 放弃 \(dashboard.summary.droppedCount)"
            )
            StatTile(
                title: "当前连续",
                value: "\(dashboard.streaks.current) 天",
                symbol: "flame",
                detail: dashboard.streaks.currentStart.map { "始于 \(Format.fullDate($0))" } ?? "今天还没有记录"
            )
        }
    }

    private func warnings(_ dashboard: StatsDashboard) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(dashboard.warnings, id: \.self) { warning in
                Text("• \(warning)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private var noGamesState: some View {
        ContentUnavailableView {
            Label("还没有可统计的数据", systemImage: "chart.bar")
        } description: {
            Text("添加游戏并记录游玩后，这里会显示时长、热力图、连续天数和排行。")
        } actions: {
            Button("新建游戏") { model.activeSheet = .gameEditor(id: nil) }
                .buttonStyle(.borderedProminent)
            Button("查看 Steam 导入") { model.section = .settings }
        }
        .frame(maxWidth: .infinity, minHeight: 380)
    }

    private var importOnlyNotice: some View {
        SectionCard(title: "只有导入时长") {
            Text("导入的累计时长没有日期，因此不会出现在趋势、热力图或连续游玩中。手动记录一次游玩即可开始日期统计。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func rangeEmptyState(_ dashboard: StatsDashboard) -> some View {
        SectionCard(title: "所选范围内没有游玩记录") {
            HStack {
                Text("总共有 \(dashboard.summary.sessionCount) 次会话，换一个时间范围可以看到它们。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("查看全部时间") { preset = .all }
            }
        }
    }

    // MARK: - Comparison

    private func comparisonCard(_ comparison: PeriodComparison) -> some View {
        SectionCard(title: "与上一时段对比") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 24) {
                    comparisonColumn(
                        title: "当前",
                        totals: comparison.current,
                        deltaSeconds: nil,
                        deltaSessions: nil
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    comparisonColumn(
                        title: "上一时段",
                        totals: comparison.previous,
                        deltaSeconds: comparison.secondsDelta,
                        deltaSessions: comparison.sessionsDelta
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if comparison.previous.totalSeconds == 0 {
                    Text("上一时段没有数据，变化率不计算。")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func comparisonColumn(
        title: String,
        totals: PeriodTotals,
        deltaSeconds: Int64?,
        deltaSessions: Int?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title) · \(Format.fullDate(totals.from)) – \(Format.fullDate(totals.to))")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(Format.playtime(totals.totalSeconds))
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
            HStack(spacing: 8) {
                Text("\(totals.sessions) 次会话")
                Text("\(totals.activeDays) 天")
                if let deltaSeconds, let deltaSessions {
                    Text(deltaLabel(deltaSeconds, deltaSessions))
                        .foregroundStyle(deltaSeconds >= 0 ? Color.green : Color.red)
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
    }

    private func deltaLabel(_ seconds: Int64, _ sessions: Int) -> String {
        let sign = seconds >= 0 ? "+" : "−"
        let sessionSign = sessions >= 0 ? "+" : "−"
        return "\(sign)\(Format.playtime(abs(seconds))) · \(sessionSign)\(abs(sessions)) 次"
    }

    // MARK: - Trend

    private func trendCard(_ dashboard: StatsDashboard) -> some View {
        SectionCard(title: "游玩时长趋势（\(granularityLabel(dashboard.effectiveGranularity))）") {
            if dashboard.trend.isEmpty || dashboard.trend.allSatisfy({ $0.seconds == 0 }) {
                Text("所选范围内没有游玩记录。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart(dashboard.trend, id: \.key) { bucket in
                    BarMark(
                        x: .value("日期", bucket.start.utcDate, unit: chartUnit(dashboard.effectiveGranularity)),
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

    private func chartUnit(_ granularity: StatsGranularity) -> Calendar.Component {
        switch granularity {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        }
    }

    private func granularityLabel(_ granularity: StatsGranularity) -> String {
        switch granularity {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        case .year: return "年"
        }
    }

    // MARK: - Heatmap

    private func heatmapCard(_ dashboard: StatsDashboard) -> some View {
        SectionCard(title: "日历热力图") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("\(Format.fullDate(dashboard.heatmap.start)) – \(Format.fullDate(dashboard.heatmap.end))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text("合计 \(Format.playtime(dashboard.heatmap.totalSeconds))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                heatmapGrid(dashboard.heatmap)
                HStack(spacing: 4) {
                    Text("少").font(.system(size: 9)).foregroundStyle(.tertiary)
                    ForEach(0..<5, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(heatColor(level: level))
                            .frame(width: 10, height: 10)
                    }
                    Text("多").font(.system(size: 9)).foregroundStyle(.tertiary)
                    Spacer()
                    Text("导入时长不参与热力图")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func heatmapGrid(_ heatmap: StatsHeatmap) -> some View {
        // The heatmap always spans 53–54 weeks. Laying it out with fixed 10pt
        // cells needs ~720pt, which made the whole page wider than the detail
        // column and pushed the split view off-window. `HeatmapLayout` shrinks
        // the cells to whatever width is available instead.
        let weeks = heatmap.weeks
        return HeatmapLayout(weekCount: weeks.count) {
            ForEach(weeks.flatMap { $0 }, id: \.date) { day in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(heatColor(level: heatLevel(day.seconds, max: heatmap.maxSeconds)))
                    .help("\(Format.fullDate(day.date))：\(day.sessions) 次 · \(Format.playtime(day.seconds))")
            }
        }
        .overlay(alignment: .topLeading) {
            HeatmapWeekdayLabels(weekCount: weeks.count)
        }
    }

    private func heatLevel(_ seconds: Int64, max maxSeconds: Int64) -> Int {
        guard seconds > 0, maxSeconds > 0 else { return 0 }
        let ratio = Double(seconds) / Double(maxSeconds)
        if ratio > 0.75 { return 4 }
        if ratio > 0.5 { return 3 }
        if ratio > 0.25 { return 2 }
        return 1
    }

    private func heatColor(level: Int) -> Color {
        switch level {
        case 0: return Color.secondary.opacity(0.12)
        case 1: return Palette.accent.opacity(0.25)
        case 2: return Palette.accent.opacity(0.45)
        case 3: return Palette.accent.opacity(0.7)
        default: return Palette.accent
        }
    }

    // MARK: - Streaks

    private func streakCard(_ dashboard: StatsDashboard) -> some View {
        HStack(spacing: 12) {
            StatTile(
                title: "最长连续",
                value: "\(dashboard.streaks.longest) 天",
                symbol: "crown",
                detail: streakRange(dashboard.streaks.longestStart, dashboard.streaks.longestEnd)
            )
            StatTile(
                title: "近 7 天",
                value: "\(recentActiveDays(dashboard)) 天",
                symbol: "7.circle",
                detail: "有游玩记录的天数"
            )
        }
    }

    private func recentActiveDays(_ dashboard: StatsDashboard) -> Int {
        let cutoff = model.today.adding(days: -6)
        var days = Set<CivilDate>()
        for session in model.sessions where session.playedOn >= cutoff && session.playedOn <= model.today {
            days.insert(session.playedOn)
        }
        return days.count
    }

    private func streakRange(_ start: CivilDate?, _ end: CivilDate?) -> String {
        guard let start else { return "还没有记录" }
        guard let end else { return Format.fullDate(start) }
        return "\(Format.fullDate(start)) – \(Format.fullDate(end))"
    }

    // MARK: - Rankings

    private func rankingCard(_ dashboard: StatsDashboard) -> some View {
        let played = dashboard.ranking.filter { $0.totalSeconds > 0 }
        let visible = Array(played.prefix(rankingLimit))
        return SectionCard(title: "时长排行") {
            if played.isEmpty {
                Text("还没有时长数据。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 10) {
                    let maxSeconds = max(played.first?.totalSeconds ?? 1, 1)
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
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
                                .frame(width: 100, alignment: .trailing)
                        }
                    }
                    if played.count > 10 {
                        Button(rankingLimit >= played.count ? "收起" : "显示更多（\(played.count)）") {
                            rankingLimit = rankingLimit >= played.count ? 10 : min(played.count, rankingLimit + 20)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - Platforms & status

    private func platformCard(_ dashboard: StatsDashboard) -> some View {
        SectionCard(title: "平台分布") {
            if dashboard.platforms.isEmpty {
                Text("还没有平台数据。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(dashboard.platforms.prefix(8)) { platform in
                        HStack {
                            Text(platform.platform == Statistics.unknownPlatform ? "未指定" : platform.platform)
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
                                .frame(width: 100, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private func statusCard(_ dashboard: StatsDashboard) -> some View {
        SectionCard(title: "状态分布") {
            HStack(spacing: 8) {
                ForEach(dashboard.statuses) { group in
                    VStack(spacing: 4) {
                        Text("\(group.count)")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                        StatusBadge(status: group.status, compact: true)
                        Text(Format.playtime(group.seconds))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }

    // MARK: - Groups

    private func groupCard(_ dashboard: StatsDashboard) -> some View {
        let groups = groups(for: groupKind, dashboard: dashboard)
        let visible = Array(groups.prefix(groupLimit))
        return SectionCard(title: "分组统计") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("分组", selection: $groupKind) {
                        ForEach(StatsGroupKind.allCases, id: \.self) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                    Spacer()
                    Text("一个游戏可计入多个分组")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                if groups.isEmpty {
                    Text("还没有可分组的数据。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    let maxSeconds = max(groups.first?.seconds ?? 1, 1)
                    ForEach(visible) { group in
                        HStack(spacing: 10) {
                            Text(group.key.isEmpty ? "未填写" : group.key)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .frame(width: 150, alignment: .leading)
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.quaternary)
                                    Capsule()
                                        .fill(Palette.accent.opacity(0.8))
                                        .frame(width: max(4, proxy.size.width * CGFloat(group.seconds / maxSeconds)))
                                }
                            }
                            .frame(height: 7)
                            Text("\(group.gameCount) 个")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 40, alignment: .trailing)
                            Text(Format.playtime(group.seconds))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 90, alignment: .trailing)
                        }
                    }
                    if groups.count > 8 {
                        Button(groupLimit >= groups.count ? "收起" : "显示更多（\(groups.count)）") {
                            groupLimit = groupLimit >= groups.count ? 8 : min(groups.count, groupLimit + 12)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private func groups(for kind: StatsGroupKind, dashboard: StatsDashboard) -> [StatsGroup] {
        switch kind {
        case .tag: return dashboard.tagGroups
        case .genre: return dashboard.genreGroups
        case .year: return dashboard.yearGroups
        }
    }

    // MARK: - Backlog

    private func backlogCard(_ dashboard: StatsDashboard) -> some View {
        SectionCard(title: "待玩 backlog 变化") {
            VStack(alignment: .leading, spacing: 8) {
                Chart(dashboard.backlog, id: \.date) { point in
                    LineMark(
                        x: .value("日期", point.date.utcDate),
                        y: .value("待玩", point.backlog)
                    )
                    .foregroundStyle(Palette.accent)
                    .interpolationMethod(.monotone)
                    AreaMark(
                        x: .value("日期", point.date.utcDate),
                        y: .value("待玩", point.backlog)
                    )
                    .foregroundStyle(Palette.accent.opacity(0.12).gradient)
                    .interpolationMethod(.monotone)
                    LineMark(
                        x: .value("日期", point.date.utcDate),
                        y: .value("已完成", point.completed)
                    )
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                .frame(height: 150)
                Text("根据录入的开始/完成日期推算；未填写日期时按新增时间估算，不做猜测。")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// Shared geometry for the calendar heatmap and its weekday labels.
private enum HeatmapMetrics {
    static let labelWidth: CGFloat = 18
    static let gap: CGFloat = 3
    static let maxCell: CGFloat = 10
    static let minCell: CGFloat = 3
    static let rows = 7

    /// Cells are square and follow the available width: a 53–54 week heatmap
    /// with fixed 10pt cells would otherwise need ~720pt and force the whole
    /// stats page wider than the detail column.
    static func cellSize(forWidth width: CGFloat, weekCount: Int) -> CGFloat {
        let columns = max(weekCount, 1)
        let usable = width - labelWidth - gap - CGFloat(columns - 1) * gap
        let raw = usable / CGFloat(columns)
        return min(maxCell, max(minCell, raw.rounded(.down)))
    }

    static func height(cell: CGFloat) -> CGFloat {
        CGFloat(rows) * cell + CGFloat(rows - 1) * gap
    }
}

/// Places a calendar heatmap as `weekCount` columns × 7 weekday rows. It reports
/// a flexible width (0 minimum) so the surrounding card can shrink to any
/// window size instead of overflowing the split view.
private struct HeatmapLayout: Layout {
    let weekCount: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let cell = HeatmapMetrics.cellSize(forWidth: width, weekCount: weekCount)
        return CGSize(width: width, height: HeatmapMetrics.height(cell: cell))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cell = HeatmapMetrics.cellSize(forWidth: bounds.width, weekCount: weekCount)
        let originX = bounds.minX + HeatmapMetrics.labelWidth + HeatmapMetrics.gap
        for (index, subview) in subviews.enumerated() {
            let column = index / HeatmapMetrics.rows
            let row = index % HeatmapMetrics.rows
            subview.place(
                at: CGPoint(
                    x: originX + CGFloat(column) * (cell + HeatmapMetrics.gap),
                    y: bounds.minY + CGFloat(row) * (cell + HeatmapMetrics.gap)
                ),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: cell, height: cell)
            )
        }
    }
}

/// Weekday labels drawn beside `HeatmapLayout`. The canvas recomputes the same
/// cell size so the labels stay aligned while the heatmap shrinks.
private struct HeatmapWeekdayLabels: View {
    let weekCount: Int

    var body: some View {
        Canvas { context, size in
            let cell = HeatmapMetrics.cellSize(forWidth: size.width, weekCount: weekCount)
            let pitch = cell + HeatmapMetrics.gap
            for (row, label) in [(1, "一"), (3, "三"), (5, "五")] {
                let text = Text(label)
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                context.draw(
                    text,
                    at: CGPoint(x: HeatmapMetrics.labelWidth - 3, y: CGFloat(row) * pitch + cell / 2),
                    anchor: .trailing
                )
            }
        }
        .frame(width: HeatmapMetrics.labelWidth)
        .allowsHitTesting(false)
    }
}
