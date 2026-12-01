import { common } from '@kit.AbilityKit';
import { Game, PlaySession, statusLabel } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import {
  Statistics, StatsBucket, GamePlaySummary, PlatformTotal, StatusGroup, HeatmapCell, StatsGroup,
  BacklogPoint, PeriodComparison, PeriodTotals
} from '../domain/Statistics';
import {
  StatsDashboard, RANGE_ALL, RANGE_LAST30, STATS_RANGES, computeStatsDashboard, granularityLabel, rangeLabel
} from '../domain/Dashboard';
import { CivilDate } from '../domain/CivilDate';
import { formatPlaytime, formatCompactPlaytime } from '../domain/Time';
import {
  ACCENT, CARD_ALT_BG, CHIP_BG, DANGER_TEXT, HEAT_0, HEAT_1, HEAT_2, HEAT_3, HEAT_4,
  NEUTRAL_SOFT_BG, PAGE_BG, SUCCESS_TEXT, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY,
  statusBackground, statusColor
} from '../common/Theme';
import { EmptyHint, SectionCard, StatTile } from '../components/Widgets';

/** Full dashboard. Statistics are computed once per change, never per render. */
@Component
export struct StatsPage {
  @State games: Game[] = [];
  @State sessions: PlaySession[] = [];
  @State preset: string = RANGE_LAST30;
  @State granularity: string = 'day';
  @State groupKind: string = 'tag';
  @State rankingLimit: number = 10;
  @State groupLimit: number = 8;
  @State dashboard: StatsDashboard = computeStatsDashboard(
    { games: [], sessions: [] }, RANGE_LAST30, 'day', CivilDate.today());
  private heatmapScroller: Scroller = new Scroller();
  @StorageLink('library.revision') @Watch('onRevision') revision: number = 0;

  aboutToAppear(): void {
    this.reload();
  }

  onRevision(): void {
    this.reload();
  }

  private async reload(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    try {
      this.games = await GameStore.list(context);
      this.sessions = await SessionStore.listAll(context);
    } catch (error) {
      this.games = [];
      this.sessions = [];
    }
    this.refresh();
  }

  private refresh(): void {
    this.dashboard = computeStatsDashboard(
      { games: this.games, sessions: this.sessions },
      this.preset,
      this.granularity,
      CivilDate.today()
    );
  }

  private selectPreset(key: string): void {
    this.preset = key;
    this.refresh();
  }

  private selectGranularity(key: string): void {
    this.granularity = key;
    this.refresh();
  }

  private recentActiveDays(): number {
    const today: string = CivilDate.today();
    const cutoff: string = CivilDate.addDays(today, -6);
    const days: Set<string> = new Set<string>();
    for (let i = 0; i < this.sessions.length; i++) {
      const playedOn: string = this.sessions[i].playedOn;
      if (playedOn >= cutoff && playedOn <= today) {
        days.add(playedOn);
      }
    }
    return days.size;
  }

  private groups(): StatsGroup[] {
    if (this.groupKind === 'genre') {
      return this.dashboard.genreGroups;
    }
    if (this.groupKind === 'year') {
      return this.dashboard.yearGroups;
    }
    return this.dashboard.tagGroups;
  }

  private groupMax(groups: StatsGroup[]): number {
    let max: number = 1;
    for (let i = 0; i < groups.length; i++) {
      if (groups[i].seconds > max) {
        max = groups[i].seconds;
      }
    }
    return max;
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.dashboard.emptyState.noGames) {
          EmptyHint({
            title: '还没有可统计的数据',
            detail: '添加游戏并记录游玩后，这里会显示时长、热力图、连续天数和排行。',
            actionLabel: '',
            onAction: () => {}
          })
        } else {
          this.rangeBar()
          this.summaryGrid()
          if (this.dashboard.warnings.length > 0) {
            this.warningsCard()
          }
          if (this.dashboard.emptyState.onlyImported) {
            SectionCard({ title: '只有导入时长' }) {
              Text('导入的累计时长没有日期，因此不会出现在趋势、热力图或连续游玩中。手动记录一次游玩即可开始日期统计。')
                .fontSize(12)
                .fontColor(TEXT_SECONDARY)
                .width('100%')
            }
          } else if (!this.rangeHasSessions()) {
            this.rangeEmptyCard()
          }
          if (this.dashboard.comparison !== null) {
            this.comparisonCard(this.dashboard.comparison as PeriodComparison)
          }
          if (this.dashboard.emptyState.canShowDateStats) {
            this.trendCard()
            this.heatmapCard()
            this.streakCard()
          }
          this.rankingCard()
          this.platformCard()
          this.statusCard()
          this.groupCard()
          if (this.dashboard.backlog.length > 0) {
            this.backlogCard()
          }
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 104 })
    }
    .width('100%')
    .height('100%')
    .padding({ top: 80 })
    .backgroundColor(PAGE_BG)
    .scrollBar(BarState.Off)
  }

  // MARK: - Range

  @Builder
  rangeBar() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        ForEach(STATS_RANGES, (key: string) => {
          Text(rangeLabel(key))
            .fontSize(10)
            .fontColor(this.preset === key ? '#FFFFFF' : TEXT_PRIMARY)
            .backgroundColor(this.preset === key ? ACCENT : CHIP_BG)
            .borderRadius(11)
            .padding({ left: 9, right: 9, top: 5, bottom: 5 })
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick(() => this.selectPreset(key))
        }, (key: string) => key)
      }
      .width('100%')

      Row({ space: 6 }) {
        Text('趋势粒度')
          .fontSize(10)
          .fontColor(TEXT_TERTIARY)
        ForEach(['day', 'week', 'month'], (key: string) => {
          Text(granularityLabel(key))
            .fontSize(10)
            .fontColor(this.granularity === key ? '#FFFFFF' : TEXT_PRIMARY)
            .backgroundColor(this.granularity === key ? ACCENT : CHIP_BG)
            .borderRadius(10)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .onClick(() => this.selectGranularity(key))
        }, (key: string) => key)
        Blank()
        Text(this.dashboard.warnings.length > 0 ? '已达显示上限' : '')
          .fontSize(9)
          .fontColor(TEXT_TERTIARY)
      }
      .width('100%')
    }
    .width('100%')
  }

  private rangeHasSessions(): boolean {
    return this.dashboard.period.sessions > 0;
  }

  // MARK: - Summary

  @Builder
  summaryGrid() {
    Row({ space: 10 }) {
      StatTile({
        label: '总时长',
        value: formatPlaytime(this.dashboard.summary.totalSeconds),
        detail: `本地 ${formatCompactPlaytime(this.dashboard.summary.totalLocalSeconds)} · 导入 ${formatCompactPlaytime(this.dashboard.summary.totalImportedSeconds)}`
      })
      StatTile({
        label: '区间时长',
        value: formatPlaytime(this.dashboard.period.totalSeconds),
        detail: `${this.dashboard.period.sessions} 次 · ${this.dashboard.period.activeDays} 天`
      })
      StatTile({
        label: '会话 / 活跃',
        value: `${this.dashboard.summary.sessionCount} / ${this.dashboard.summary.activeDays}`,
        detail: `平均 ${formatCompactPlaytime(this.dashboard.summary.averageSessionSeconds)}`
      })
    }
    .width('100%')
    Row({ space: 10 }) {
      StatTile({
        label: '完成率',
        value: `${Math.round(this.dashboard.summary.completionRate * 100)}%`,
        detail: `${this.dashboard.summary.completedCount} / ${this.dashboard.summary.gameCount}`
      })
      StatTile({
        label: '待玩 backlog',
        value: `${this.dashboard.summary.backlogCount}`,
        detail: `在玩 ${this.dashboard.summary.playingCount} · 暂停 ${this.dashboard.summary.pausedCount}`
      })
      StatTile({
        label: '当前连续',
        value: `${this.dashboard.streaks.current} 天`,
        detail: this.dashboard.streaks.currentStart === null
          ? '今天还没有记录'
          : `始于 ${CivilDate.formatShort(this.dashboard.streaks.currentStart as string)}`
      })
    }
    .width('100%')
  }

  @Builder
  warningsCard() {
    Column({ space: 3 }) {
      ForEach(this.dashboard.warnings, (warning: string) => {
        Text(`• ${warning}`)
          .fontSize(10)
          .fontColor(TEXT_SECONDARY)
          .width('100%')
      }, (warning: string) => warning)
    }
    .width('100%')
    .padding(10)
    .backgroundColor(CARD_ALT_BG)
    .borderRadius(10)
  }

  @Builder
  rangeEmptyCard() {
    SectionCard({ title: '所选范围内没有游玩记录' }) {
      Column({ space: 8 }) {
        Text(`总共有 ${this.dashboard.summary.sessionCount} 次会话，换一个时间范围可以看到它们。`)
          .fontSize(12)
          .fontColor(TEXT_SECONDARY)
          .width('100%')
        Button('查看全部时间')
          .fontSize(11)
          .height(30)
          .backgroundColor(CHIP_BG)
          .fontColor(ACCENT)
          .onClick(() => this.selectPreset(RANGE_ALL))
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }
  }

  // MARK: - Comparison

  @Builder
  comparisonCard(comparison: PeriodComparison) {
    SectionCard({ title: '与上一时段对比' }) {
      Row({ space: 16 }) {
        this.comparisonColumn('当前', comparison.current, 0, 0, false)
        this.comparisonColumn('上一时段', comparison.previous,
          comparison.secondsDelta, comparison.sessionsDelta, true)
      }
      .width('100%')
      if (comparison.previous.totalSeconds === 0) {
        Text('上一时段没有数据，变化率不计算。')
          .fontSize(9)
          .fontColor(TEXT_TERTIARY)
      }
    }
  }

  @Builder
  comparisonColumn(title: string, totals: PeriodTotals, deltaSeconds: number, deltaSessions: number,
    showDelta: boolean) {
    Column({ space: 3 }) {
      Text(`${title} · ${CivilDate.formatShort(totals.from)} – ${CivilDate.formatShort(totals.to)}`)
        .fontSize(9)
        .fontColor(TEXT_SECONDARY)
      Text(formatPlaytime(totals.totalSeconds))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)
      Text(`${totals.sessions} 次 · ${totals.activeDays} 天`)
        .fontSize(9)
        .fontColor(TEXT_TERTIARY)
      if (showDelta) {
        Text(`${deltaSeconds >= 0 ? '+' : '−'}${formatCompactPlaytime(Math.abs(deltaSeconds))} · ` +
          `${deltaSessions >= 0 ? '+' : '−'}${Math.abs(deltaSessions)} 次`)
          .fontSize(9)
          .fontColor(deltaSeconds >= 0 ? SUCCESS_TEXT : DANGER_TEXT)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
  }

  // MARK: - Trend

  @Builder
  trendCard() {
    SectionCard({ title: `游玩时长趋势（${granularityLabel(this.dashboard.effectiveGranularity)}）` }) {
      Column({ space: 8 }) {
        if (this.trendMax() === 0) {
          Text('所选范围内没有游玩记录。')
            .fontSize(12)
            .fontColor(TEXT_SECONDARY)
            .width('100%')
        } else {
          Row({ space: 2 }) {
            ForEach(this.dashboard.trend, (bucket: StatsBucket) => {
              Column() {
                Rect()
                  .width('100%')
                  .height(this.trendBarHeight(bucket))
                  .radius(2)
                  .fill(bucket.seconds > 0 ? ACCENT : NEUTRAL_SOFT_BG)
              }
              .layoutWeight(1)
              .height(90)
              .justifyContent(FlexAlign.End)
            }, (bucket: StatsBucket) => bucket.key)
          }
          .width('100%')
          .height(90)
          .alignItems(VerticalAlign.Bottom)
          Row() {
            Text(CivilDate.formatShort(this.dashboard.from))
              .fontSize(9)
              .fontColor(TEXT_TERTIARY)
            Blank()
            Text(CivilDate.formatShort(this.dashboard.to))
              .fontSize(9)
              .fontColor(TEXT_TERTIARY)
          }
          .width('100%')
        }
      }
      .width('100%')
    }
  }

  private trendMax(): number {
    let max: number = 0;
    for (let i = 0; i < this.dashboard.trend.length; i++) {
      if (this.dashboard.trend[i].seconds > max) {
        max = this.dashboard.trend[i].seconds;
      }
    }
    return max;
  }

  private trendBarHeight(bucket: StatsBucket): number {
    const max: number = Math.max(1, this.trendMax());
    if (bucket.seconds <= 0) {
      return 3;
    }
    return Math.max(4, (bucket.seconds / max) * 86);
  }

  // MARK: - Heatmap

  @Builder
  heatmapCard() {
    SectionCard({ title: '日历热力图（最近 53 周）' }) {
      Column({ space: 8 }) {
        Row() {
          Text(`${CivilDate.formatFull(this.dashboard.heatmap.start)} – ${CivilDate.formatFull(this.heatmapEndLabel())}`)
            .fontSize(9)
            .fontColor(TEXT_SECONDARY)
          Blank()
          Text(`合计 ${formatCompactPlaytime(this.dashboard.heatmap.totalSeconds)}`)
            .fontSize(9)
            .fontColor(TEXT_SECONDARY)
        }
        .width('100%')

        Scroll(this.heatmapScroller) {
          Row({ space: 3 }) {
            Column({ space: 3 }) {
              ForEach([1, 2, 3, 4, 5, 6, 7], (weekday: number) => {
                Text(weekday === 2 ? '一' : weekday === 4 ? '三' : weekday === 6 ? '五' : '')
                  .fontSize(7)
                  .fontColor(TEXT_TERTIARY)
                  .width(14)
                  .height(10)
                  .textAlign(TextAlign.End)
              }, (weekday: number) => weekday.toString())
            }

            ForEach(this.dashboard.heatmap.weeks, (week: HeatmapCell[]) => {
              Column({ space: 3 }) {
                ForEach(week, (cell: HeatmapCell) => {
                  Rect()
                    .width(10)
                    .height(10)
                    .radius(2)
                    .fill(this.heatColor(cell.seconds))
                }, (cell: HeatmapCell) => cell.date)
              }
            }, (week: HeatmapCell[], index: number) => `${index}`)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .align(Alignment.Start)
        .onAppear(() => {
          // Open on the most recent weeks; the grid is ~53 weeks wide.
          this.heatmapScroller.scrollEdge(Edge.End);
        })

        Row({ space: 4 }) {
          Text('少').fontSize(9).fontColor(TEXT_TERTIARY)
          ForEach([0, 1, 2, 3, 4], (level: number) => {
            Rect().width(10).height(10).radius(2).fill(this.heatLevelColor(level))
          }, (level: number) => level.toString())
          Text('多').fontSize(9).fontColor(TEXT_TERTIARY)
          Blank()
          Text('导入时长不参与热力图')
            .fontSize(9)
            .fontColor(TEXT_TERTIARY)
        }
        .width('100%')
      }
      .width('100%')
    }
  }

  private heatmapEndLabel(): string {
    const today: string = CivilDate.today();
    return this.dashboard.to < today ? this.dashboard.to : today;
  }

  private heatColor(seconds: number): ResourceColor {
    const max: number = Math.max(1, this.dashboard.heatmap.maxSeconds);
    if (seconds <= 0) {
      return HEAT_0;
    }
    const ratio: number = seconds / max;
    if (ratio > 0.75) {
      return HEAT_4;
    }
    if (ratio > 0.5) {
      return HEAT_3;
    }
    if (ratio > 0.25) {
      return HEAT_2;
    }
    return HEAT_1;
  }

  private heatLevelColor(level: number): ResourceColor {
    switch (level) {
      case 1: return HEAT_1;
      case 2: return HEAT_2;
      case 3: return HEAT_3;
      case 4: return HEAT_4;
      default: return HEAT_0;
    }
  }

  // MARK: - Streaks

  @Builder
  streakCard() {
    Column({ space: 6 }) {
      Row({ space: 10 }) {
        StatTile({
          label: '最长连续',
          value: `${this.dashboard.streaks.longest} 天`,
          detail: this.streakRange()
        })
        StatTile({
          label: '近 7 天',
          value: `${this.recentActiveDays()} 天`,
          detail: '有游玩记录的天数'
        })
      }
      .width('100%')
    }
    .width('100%')
  }

  private streakRange(): string {
    const start: string | null = this.dashboard.streaks.longestStart;
    const end: string | null = this.dashboard.streaks.longestEnd;
    if (start === null) {
      return '还没有记录';
    }
    if (end === null) {
      return CivilDate.formatShort(start);
    }
    return `${CivilDate.formatShort(start)} – ${CivilDate.formatShort(end)}`;
  }

  // MARK: - Rankings

  @Builder
  rankingCard() {
    SectionCard({ title: '时长排行' }) {
      Column({ space: 10 }) {
        ForEach(this.playedRanking().slice(0, this.rankingLimit), (item: GamePlaySummary, index: number) => {
          Row({ space: 8 }) {
            Text(`${index + 1}`)
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor(TEXT_TERTIARY)
              .width(18)
            Text(item.title)
              .fontSize(12)
              .fontColor(TEXT_PRIMARY)
              .maxLines(1)
              .layoutWeight(1)
            Text(formatPlaytime(item.totalSeconds))
              .fontSize(11)
              .fontColor(TEXT_SECONDARY)
          }
          .width('100%')
        }, (item: GamePlaySummary) => item.gameId)
        if (this.playedRanking().length > 10) {
          Button(this.rankingLimit >= this.playedRanking().length ? '收起' : `显示更多（${this.playedRanking().length}）`)
            .fontSize(10)
            .height(28)
            .backgroundColor(CHIP_BG)
            .fontColor(ACCENT)
            .onClick(() => {
              this.rankingLimit = this.rankingLimit >= this.playedRanking().length
                ? 10
                : Math.min(this.playedRanking().length, this.rankingLimit + 20);
            })
        }
      }
      .width('100%')
    }
  }

  private playedRanking(): GamePlaySummary[] {
    return this.dashboard.ranking.filter((item: GamePlaySummary) => item.totalSeconds > 0);
  }

  @Builder
  platformCard() {
    if (this.dashboard.platforms.length > 0) {
      SectionCard({ title: '平台分布' }) {
        Column({ space: 8 }) {
          ForEach(this.dashboard.platforms.slice(0, 8), (platform: PlatformTotal) => {
            Row() {
              Text(platform.platform === 'Unspecified' ? '未指定' : platform.platform)
                .fontSize(12)
                .fontColor(TEXT_PRIMARY)
              if (platform.importedSeconds > 0) {
                Text(` 导入 ${formatCompactPlaytime(platform.importedSeconds)}`)
                  .fontSize(10)
                  .fontColor(TEXT_TERTIARY)
              }
              Blank()
              Text(formatPlaytime(platform.totalSeconds))
                .fontSize(12)
                .fontColor(TEXT_SECONDARY)
            }
            .width('100%')
          }, (platform: PlatformTotal) => platform.platform)
        }
        .width('100%')
      }
    }
  }

  @Builder
  statusCard() {
    SectionCard({ title: '状态分布' }) {
      Row({ space: 6 }) {
        ForEach(this.dashboard.statuses, (group: StatusGroup) => {
          Column({ space: 4 }) {
            Text(`${group.count}`)
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(TEXT_PRIMARY)
            Text(statusLabel(group.status))
              .fontSize(9)
              .fontColor(statusColor(group.status))
              .backgroundColor(statusBackground(group.status))
              .borderRadius(7)
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            Text(formatCompactPlaytime(group.seconds))
              .fontSize(8)
              .fontColor(TEXT_TERTIARY)
          }
          .layoutWeight(1)
          .padding({ top: 8, bottom: 8 })
          .backgroundColor(CARD_ALT_BG)
          .borderRadius(10)
        }, (group: StatusGroup) => group.status)
      }
      .width('100%')
    }
  }

  // MARK: - Groups

  @Builder
  groupCard() {
    SectionCard({ title: '分组统计' }) {
      Column({ space: 10 }) {
        Row({ space: 6 }) {
          ForEach(['tag', 'genre', 'year'], (key: string) => {
            Text(key === 'tag' ? '标签' : key === 'genre' ? '类型' : '发行年份')
              .fontSize(10)
              .fontColor(this.groupKind === key ? '#FFFFFF' : TEXT_PRIMARY)
              .backgroundColor(this.groupKind === key ? ACCENT : CHIP_BG)
              .borderRadius(10)
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .onClick(() => {
                this.groupKind = key;
                this.groupLimit = 8;
              })
          }, (key: string) => key)
          Blank()
        }
        .width('100%')

        Text('一个游戏可计入多个分组')
          .fontSize(9)
          .fontColor(TEXT_TERTIARY)

        if (this.groups().length === 0) {
          Text('还没有可分组的数据。')
            .fontSize(12)
            .fontColor(TEXT_SECONDARY)
        } else {
          ForEach(this.groups().slice(0, this.groupLimit), (group: StatsGroup) => {
            Row({ space: 8 }) {
              Text(group.key.length === 0 ? '未填写' : group.key)
                .fontSize(11)
                .fontColor(TEXT_PRIMARY)
                .maxLines(1)
                .width(110)
              Row() {
                Rect()
                  .width(`${Math.max(4, (group.seconds / Math.max(1, this.groupMax(this.groups()))) * 100)}%`)
                  .height(7)
                  .radius(3)
                  .fill(ACCENT)
              }
              .layoutWeight(1)
              .height(7)
              .backgroundColor(CHIP_BG)
              .borderRadius(3)
              Text(`${group.gameCount} 个 · ${formatCompactPlaytime(group.seconds)}`)
                .fontSize(9)
                .fontColor(TEXT_TERTIARY)
            }
            .width('100%')
          }, (group: StatsGroup) => group.key)
          if (this.groups().length > 8) {
            Button(this.groupLimit >= this.groups().length ? '收起' : `显示更多（${this.groups().length}）`)
              .fontSize(10)
              .height(28)
              .backgroundColor(CHIP_BG)
              .fontColor(ACCENT)
              .onClick(() => {
                this.groupLimit = this.groupLimit >= this.groups().length
                  ? 8
                  : Math.min(this.groups().length, this.groupLimit + 12);
              })
          }
        }
      }
      .width('100%')
    }
  }

  // MARK: - Backlog

  @Builder
  backlogCard() {
    SectionCard({ title: '待玩 backlog 变化' }) {
      Column({ space: 8 }) {
        Row({ space: 2 }) {
          ForEach(this.dashboard.backlog, (point: BacklogPoint) => {
            Column() {
              Rect()
                .width('100%')
                .height(this.backlogHeight(point.backlog))
                .radius(2)
                .fill(ACCENT)
              Rect()
                .width('100%')
                .height(this.backlogHeight(point.completed))
                .radius(2)
                .fill(TEXT_TERTIARY)
            }
            .layoutWeight(1)
            .height(90)
            .justifyContent(FlexAlign.End)
          }, (point: BacklogPoint) => point.date)
        }
        .width('100%')
        .height(90)
        .alignItems(VerticalAlign.Bottom)
        Row() {
          Text(`${CivilDate.formatShort(this.dashboard.from)} – ${CivilDate.formatShort(this.dashboard.to)}`)
            .fontSize(9)
            .fontColor(TEXT_TERTIARY)
          Blank()
          Text('待玩')
            .fontSize(9)
            .fontColor(ACCENT)
          Text(' / 已完成')
            .fontSize(9)
            .fontColor(TEXT_TERTIARY)
        }
        .width('100%')
        Text('根据录入的开始/完成日期推算；未填写日期时按新增时间估算，不做猜测。')
          .fontSize(9)
          .fontColor(TEXT_TERTIARY)
          .width('100%')
      }
      .width('100%')
    }
  }

  private backlogHeight(value: number): number {
    let max: number = 1;
    for (let i = 0; i < this.dashboard.backlog.length; i++) {
      const point: BacklogPoint = this.dashboard.backlog[i];
      max = Math.max(max, point.backlog, point.completed);
    }
    if (value <= 0) {
      return 2;
    }
    return Math.max(3, (value / max) * 42);
  }
}
