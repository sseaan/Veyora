import { common } from '@kit.AbilityKit';
import { Game, PlaySession, statusLabel } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import {
  Statistics, StatsDataset, StatsSummary, StatsStreaks, StatsBucket, GamePlaySummary,
  PlatformTotal, StatusGroup
} from '../domain/Statistics';
import { CivilDate } from '../domain/CivilDate';
import { formatPlaytime, formatCompactPlaytime } from '../domain/Time';
import { ACCENT, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY, statusBackground, statusColor } from '../common/Theme';
import { EmptyHint, SectionCard, StatTile } from '../components/Widgets';

@Component
export struct StatsPage {
  @State games: Game[] = [];
  @State sessions: PlaySession[] = [];
  @State rangeDays: number = 30;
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
  }

  private dataset(): StatsDataset {
    return { games: this.games, sessions: this.sessions };
  }

  private summary(): StatsSummary {
    return Statistics.summarize(this.dataset());
  }

  private streaks(): StatsStreaks {
    return Statistics.streaks(this.dataset(), CivilDate.today());
  }

  private trend(): StatsBucket[] {
    const today: string = CivilDate.today();
    const from: string = CivilDate.addDays(today, -(this.rangeDays - 1));
    return Statistics.trend(this.dataset(), 'day', from, today, today);
  }

  private topGames(): GamePlaySummary[] {
    return Statistics.ranking(this.dataset(), 5).filter((item: GamePlaySummary) => item.totalSeconds > 0);
  }

  private platforms(): PlatformTotal[] {
    return Statistics.platformRanking(this.dataset());
  }

  private statuses(): StatusGroup[] {
    return Statistics.statusDistribution(this.dataset());
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.summary().gameCount === 0) {
          EmptyHint({
            title: '还没有可统计的数据',
            detail: '添加游戏并记录游玩后，这里会显示时长、连续天数和排行。',
            actionLabel: '',
            onAction: () => {}
          })
        } else {
          this.summaryGrid()
          if (this.summary().sessionCount === 0) {
            SectionCard({ title: '只有导入时长' }) {
              Text('导入的累计时长没有日期，因此不会出现在趋势、热力图或连续游玩中。手动记录一次游玩即可开始日期统计。')
                .fontSize(12)
                .fontColor(TEXT_SECONDARY)
                .width('100%')
            }
          } else {
            this.trendCard()
            this.rankingCard()
          }
          this.platformCard()
          this.statusCard()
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

  @Builder
  summaryGrid() {
    Row({ space: 10 }) {
      StatTile({ label: '总时长', value: formatPlaytime(this.summary().totalSeconds) })
      StatTile({ label: '本地会话', value: `${this.summary().sessionCount} 次` })
    }
    .width('100%')
    Row({ space: 10 }) {
      StatTile({ label: '活跃天数', value: `${this.summary().activeDays} 天` })
      StatTile({ label: '完成率', value: `${Math.round(this.summary().completionRate * 100)}%` })
    }
    .width('100%')
  }

  @Builder
  trendCard() {
    SectionCard({ title: '游玩时长趋势' }) {
      Column({ space: 10 }) {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text('当前连续')
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
            Text(`${this.streaks().current} 天`)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(TEXT_PRIMARY)
          }
          .alignItems(HorizontalAlign.Start)

          Column({ space: 2 }) {
            Text('最长连续')
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
            Text(`${this.streaks().longest} 天`)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(TEXT_PRIMARY)
          }
          .alignItems(HorizontalAlign.Start)

          Blank()

          Row({ space: 6 }) {
            ForEach([30, 90, 365], (days: number) => {
              Text(days === 365 ? '一年' : `${days} 天`)
                .fontSize(10)
                .fontColor(this.rangeDays === days ? '#FFFFFF' : TEXT_SECONDARY)
                .backgroundColor(this.rangeDays === days ? ACCENT : '#F1EFF6')
                .borderRadius(10)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  this.rangeDays = days;
                })
            }, (days: number) => days.toString())
          }
        }
        .width('100%')

        this.trendBars()
      }
      .width('100%')
    }
  }

  @Builder
  trendBars() {
    Row({ space: 2 }) {
      ForEach(this.trend(), (bucket: StatsBucket) => {
        Column() {
          Rect()
            .width('100%')
            .height(this.barHeight(bucket))
            .radius(2)
            .fill(bucket.seconds > 0 ? ACCENT : '#EDEAF4')
        }
        .layoutWeight(1)
        .height(90)
        .justifyContent(FlexAlign.End)
      }, (bucket: StatsBucket) => bucket.key)
    }
    .width('100%')
    .height(90)
    .alignItems(VerticalAlign.Bottom)
  }

  private barHeight(bucket: StatsBucket): number {
    let max: number = 1;
    const buckets: StatsBucket[] = this.trend();
    for (let i = 0; i < buckets.length; i++) {
      if (buckets[i].seconds > max) {
        max = buckets[i].seconds;
      }
    }
    if (bucket.seconds <= 0) {
      return 3;
    }
    return Math.max(4, (bucket.seconds / max) * 86);
  }

  @Builder
  rankingCard() {
    SectionCard({ title: '时长排行' }) {
      Column({ space: 10 }) {
        ForEach(this.topGames(), (item: GamePlaySummary, index: number) => {
          Row({ space: 8 }) {
            Text(`${index + 1}`)
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor(TEXT_TERTIARY)
              .width(16)
            Text(item.title)
              .fontSize(12)
              .fontColor(TEXT_PRIMARY)
              .maxLines(1)
              .layoutWeight(1)
            Text(formatCompactPlaytime(item.totalSeconds))
              .fontSize(11)
              .fontColor(TEXT_SECONDARY)
          }
          .width('100%')
        }, (item: GamePlaySummary) => item.gameId)
      }
      .width('100%')
    }
  }

  @Builder
  platformCard() {
    if (this.platforms().length > 0) {
      SectionCard({ title: '平台分布' }) {
        Column({ space: 8 }) {
          ForEach(this.platforms().slice(0, 6), (platform: PlatformTotal) => {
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
        ForEach(this.statuses(), (group: StatusGroup) => {
          Column({ space: 4 }) {
            Text(`${group.count}`)
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(TEXT_PRIMARY)
            Text(statusLabel(group.status))
              .fontSize(9)
              .fontColor(statusColor(group.status) === '#FFFFFF' ? ACCENT : statusColor(group.status))
              .backgroundColor(statusBackground(group.status))
              .borderRadius(7)
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
          }
          .layoutWeight(1)
          .padding({ top: 8, bottom: 8 })
          .backgroundColor('#FBFAFD')
          .borderRadius(10)
        }, (group: StatusGroup) => group.status)
      }
      .width('100%')
    }
  }
}
