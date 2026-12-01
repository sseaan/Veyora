import { common } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { Game, PlaySession, GAME_STATUSES, statusLabel } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import { CoverImage, SectionCard, EmptyHint } from '../components/Widgets';
import { DetailHeaderStats } from '../components/DetailStats';
import { CivilDate } from '../domain/CivilDate';
import { formatPlaytime, formatTimeOfDay, formatRating, formatCompactPlaytime } from '../domain/Time';
import {
  ACCENT, CARD_BG, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY, cardShadow, coverColors
} from '../common/Theme';
import { GameRoute, SessionEditParams } from '../common/Nav';
import { immersiveTitleBar } from '../common/TitleBarOptions';
import { SyncService } from '../services/sync/SyncService';

/** Scraper-wall detail: full-bleed art, poster, stat strip, content tabs. */
@Component
export struct GameDetailPage {
  @Prop gameId: string = '';
  @Consume('pathStack') pathStack: NavPathStack;
  @State game: Game | null = null;
  @State sessions: PlaySession[] = [];
  @State tab: number = 0;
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
      this.game = await GameStore.get(context, this.gameId);
      this.sessions = await SessionStore.listByGame(context, this.gameId);
    } catch (error) {
      this.game = null;
      this.sessions = [];
    }
  }

  private localSeconds(): number {
    let total: number = 0;
    for (let i = 0; i < this.sessions.length; i++) {
      total += this.sessions[i].durationSeconds;
    }
    return total;
  }

  private lastPlayed(): string {
    let latest: string = '';
    for (let i = 0; i < this.sessions.length; i++) {
      if (this.sessions[i].playedOn > latest) {
        latest = this.sessions[i].playedOn;
      }
    }
    return latest.length === 0 ? '—' : CivilDate.formatShort(latest);
  }

  private sourceLabel(game: Game): string {
    if (game.source === 'steam') {
      return game.sourceGameId === null ? 'Steam' : `Steam · App ${game.sourceGameId}`;
    }
    return '本地';
  }

  private async changeStatus(status: string): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    try {
      await GameStore.update(context, this.gameId, (game: Game) => {
        game.status = status;
        if (status === 'completed' && game.completedAt === null) {
          game.completedAt = CivilDate.today();
        }
      });
      SyncService.requestSync(context);
      SyncService.bumpLibrary();
      await this.reload();
    } catch (error) {
      this.showError((error as Error).message);
    }
  }

  private confirmDelete(): void {
    AlertDialog.show({
      title: '删除这个游戏？',
      message: '游戏会被标记为删除（墓碑），已记录的会话保留；其他设备也会同步删除。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除',
        fontColor: '#A33B3B',
        action: async () => {
          const context: common.Context = getContext(this) as common.Context;
          try {
            await GameStore.remove(context, this.gameId);
            SyncService.requestSync(context);
            SyncService.bumpLibrary();
            this.pathStack.pop();
          } catch (error) {
            this.showError((error as Error).message);
          }
        }
      }
    });
  }

  private showError(message: string): void {
    AlertDialog.show({ title: '操作失败', message: message, confirm: { value: '好', action: () => {} } });
  }

  build() {
    HdsNavDestination() {
      if (this.game === null) {
        EmptyHint({
          title: '游戏不存在',
          detail: '它可能已被删除。',
          actionLabel: '',
          onAction: () => {}
        })
      } else {
        Scroll() {
          Column({ space: 14 }) {
            this.hero(this.game)
            this.actions(this.game)
            DetailHeaderStats({
              totalSeconds: this.game.importedPlaytimeSeconds + this.localSeconds(),
              lastPlayed: this.lastPlayed(),
              status: this.game.status,
              ratingText: formatRating(this.game.rating),
              onChangeStatus: (status: string) => {
                this.changeStatus(status);
              }
            })
            this.tabBar()
            if (this.tab === 0) {
              this.overview(this.game)
            } else {
              this.records(this.game)
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 96, bottom: 40 })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
      }
    }
    .titleBar(immersiveTitleBar(this.game === null ? '游戏' : this.game.title))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .backgroundColor(PAGE_BG)
  }

  @Builder
  hero(game: Game) {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (game.coverURL !== null && game.coverURL.length > 0) {
        Image(game.coverURL)
          .width('100%')
          .height(236)
          .objectFit(ImageFit.Cover)
      } else {
        Column()
          .width('100%')
          .height(236)
          .linearGradient({ angle: 135, colors: coverColors(game.title) })
      }

      Column()
        .width('100%')
        .height(236)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [['#00000000', 0.0], ['#33000000', 0.35], ['#B3000000', 0.72], ['#D9000000', 1.0]]
        })

      Row({ space: 12 }) {
        Column({ space: 6 }) {
          Text(game.title)
            .fontSize(23)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .shadow({ radius: 8, color: '#66000000', offsetY: 2 })

          Row({ space: 6 }) {
            Text(game.platformNames.join(' · '))
              .fontSize(10)
              .fontColor('#E6FFFFFF')
            if (game.releaseYear !== null) {
              Text(`${game.releaseYear}`)
                .fontSize(10)
                .fontColor('#B3FFFFFF')
            }
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        CoverImage({
          title: game.title,
          url: game.coverURL,
          coverWidth: 64,
          coverHeight: 86,
          radius: 10
        })
          .shadow({ radius: 12, color: '#66000000', offsetY: 4 })
      }
      .width('100%')
      .padding(14)
      .alignItems(VerticalAlign.Bottom)
    }
    .width('100%')
    .height(236)
    .borderRadius(20)
    .clip(true)
    .shadow(cardShadow())
  }

  @Builder
  actions(game: Game) {
    Row({ space: 10 }) {
      Button() {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.play_fill'))
            .fontSize(16)
            .fontColor(['#FFFFFF'])
          Text('记录游玩')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
      }
      .layoutWeight(1)
      .height(46)
      .backgroundColor(ACCENT)
      .borderRadius(23)
      .onClick(() => {
        const params: SessionEditParams = { gameId: game.id, sessionId: '' };
        this.pathStack.pushPathByName('sessionEdit', params);
      })

      Button() {
        SymbolGlyph($r('sys.symbol.pencil_line'))
          .fontSize(18)
          .fontColor([ACCENT])
      }
      .width(46)
      .height(46)
      .type(ButtonType.Circle)
      .backgroundColor('#F1EFF6')
      .onClick(() => {
        const route: GameRoute = { id: game.id };
        this.pathStack.pushPathByName('gameEdit', route);
      })

      Button() {
        SymbolGlyph($r('sys.symbol.trash'))
          .fontSize(18)
          .fontColor(['#A33B3B'])
      }
      .width(46)
      .height(46)
      .type(ButtonType.Circle)
      .backgroundColor('#FBE7E7')
      .onClick(() => this.confirmDelete())
    }
    .width('100%')
  }

  @Builder
  tabBar() {
    Row() {
      this.tabButton(0, '概览')
      this.tabButton(1, '记录')
    }
    .width('100%')
    .border({ width: { bottom: 0.5 }, color: '#1A000000' })
  }

  @Builder
  tabButton(index: number, label: string) {
    Column({ space: 7 }) {
      Text(label)
        .fontSize(13)
        .fontWeight(this.tab === index ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.tab === index ? ACCENT : TEXT_SECONDARY)
      Rect()
        .width(this.tab === index ? 26 : 0)
        .height(2)
        .radius(1)
        .fill(ACCENT)
    }
    .layoutWeight(1)
    .padding({ top: 6, bottom: 1 })
    .onClick(() => {
      this.tab = index;
    })
  }

  @Builder
  overview(game: Game) {
    SectionCard({ title: '简介' }) {
      Text(game.notes !== null && game.notes.length > 0
        ? game.notes
        : '还没有备注。点右上角编辑，写下对这个游戏的整体印象。')
        .fontSize(13)
        .lineHeight(22)
        .fontColor(game.notes !== null && game.notes.length > 0 ? TEXT_SECONDARY : TEXT_TERTIARY)
        .width('100%')
    }

    SectionCard({ title: '基本信息' }) {
      Column({ space: 11 }) {
        this.infoRow('平台', game.platformNames.join(' · '))
        this.infoRow('发行年份', game.releaseYear === null ? '—' : `${game.releaseYear}`)
        this.infoRow('开始日期', game.startedAt === null ? '—' : CivilDate.formatFull(game.startedAt))
        this.infoRow('完成日期', game.completedAt === null ? '—' : CivilDate.formatFull(game.completedAt))
        this.infoRow('来源', this.sourceLabel(game))
        this.infoRow('标签', game.tags.length === 0 ? '—' : game.tags.join(' · '))
        this.infoRow('类型', game.genres.length === 0 ? '—' : game.genres.join(' · '))
        this.infoRow('导入时长', game.importedPlaytimeSeconds > 0
          ? formatCompactPlaytime(game.importedPlaytimeSeconds) : '—')
        this.infoRow('添加时间', CivilDate.formatFull(CivilDate.fromDate(new Date(Date.parse(game.createdAt)))))
      }
      .width('100%')
    }
  }

  @Builder
  infoRow(label: string, value: string) {
    Row({ space: 12 }) {
      Text(label)
        .fontSize(11)
        .fontColor(TEXT_TERTIARY)
        .width(72)
      Text(value)
        .fontSize(12)
        .fontColor(TEXT_PRIMARY)
        .layoutWeight(1)
        .textAlign(TextAlign.End)
        .maxLines(2)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  records(game: Game) {
    SectionCard({ title: `游玩记录（${this.sessions.length}）` }) {
      if (this.sessions.length === 0) {
        Column({ space: 10 }) {
          Text('还没有记录。每次游玩后手动添加一条，统计和趋势都来自这些记录。')
            .fontSize(12)
            .fontColor(TEXT_SECONDARY)
            .width('100%')
          Button('记录第一次游玩')
            .height(36)
            .fontSize(12)
            .backgroundColor(ACCENT)
            .fontColor('#FFFFFF')
            .borderRadius(18)
            .onClick(() => {
              const params: SessionEditParams = { gameId: game.id, sessionId: '' };
              this.pathStack.pushPathByName('sessionEdit', params);
            })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      } else {
        Column({ space: 0 }) {
          ForEach(this.sessions, (session: PlaySession, index: number) => {
            Row({ space: 10 }) {
              Column({ space: 3 }) {
                Text(CivilDate.formatFull(session.playedOn))
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(TEXT_PRIMARY)
                Row({ space: 6 }) {
                  Text(session.startedAt !== null && session.endedAt !== null
                    ? `${formatTimeOfDay(Date.parse(session.startedAt))}–${formatTimeOfDay(Date.parse(session.endedAt))}`
                    : (session.platformName === null ? '手动记录' : session.platformName))
                    .fontSize(10)
                    .fontColor(TEXT_TERTIARY)
                  if (session.note !== null && session.note.length > 0) {
                    Text(session.note)
                      .fontSize(10)
                      .fontColor(TEXT_SECONDARY)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                }
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text(formatPlaytime(session.durationSeconds))
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(TEXT_PRIMARY)

              SymbolGlyph($r('sys.symbol.trash'))
                .fontSize(15)
                .fontColor(['#A33B3B'])
                .onClick(async () => {
                  const context: common.Context = getContext(this) as common.Context;
                  try {
                    await SessionStore.remove(context, session.id);
                    SyncService.requestSync(context);
                    SyncService.bumpLibrary();
                    await this.reload();
                  } catch (error) {
                    this.showError((error as Error).message);
                  }
                })
            }
            .width('100%')
            .padding({ top: 10, bottom: 10 })
            .onClick(() => {
              const params: SessionEditParams = { gameId: session.gameId, sessionId: session.id };
              this.pathStack.pushPathByName('sessionEdit', params);
            })
            if (index < this.sessions.length - 1) {
              Divider().color('#14000000')
            }
          }, (session: PlaySession) => session.id)

          Button() {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.plus'))
                .fontSize(13)
                .fontColor([ACCENT])
              Text('记录游玩')
                .fontSize(12)
                .fontColor(ACCENT)
            }
          }
          .height(34)
          .backgroundColor('#F1EFF6')
          .borderRadius(17)
          .margin({ top: 8 })
          .onClick(() => {
            const params: SessionEditParams = { gameId: game.id, sessionId: '' };
            this.pathStack.pushPathByName('sessionEdit', params);
          })
        }
        .width('100%')
      }
    }
  }
}
