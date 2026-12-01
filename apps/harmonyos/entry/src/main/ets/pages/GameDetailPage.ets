import { common } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { Game, PlaySession, GAME_STATUSES, statusLabel } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import { CoverImage, StatusTag, StarRow, SectionCard, EmptyHint, StatTile } from '../components/Widgets';
import { CivilDate } from '../domain/CivilDate';
import { formatPlaytime, formatTimeOfDay, formatTimestamp } from '../domain/Time';
import { ACCENT, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY } from '../common/Theme';
import { GameRoute, SessionEditParams } from '../common/Nav';
import { SyncService } from '../services/sync/SyncService';
import { immersiveTitleBar } from '../common/TitleBarOptions';

@Component
export struct GameDetailPage {
  @Prop gameId: string = '';
  @Consume('pathStack') pathStack: NavPathStack;
  @State game: Game | null = null;
  @State sessions: PlaySession[] = [];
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
      primaryButton: {
        value: '取消',
        action: () => {}
      },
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
        this.content(this.game)
      }
    }
    .titleBar(immersiveTitleBar(this.game === null ? '游戏' : this.game.title))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .backgroundColor(PAGE_BG)
  }

  @Builder
  content(game: Game) {
    Scroll() {
      Column({ space: 14 }) {
        this.header(game)
        this.stats(game)
        Row({ space: 10 }) {
          Button('记录游玩')
            .layoutWeight(1)
            .height(40)
            .backgroundColor(ACCENT)
            .fontColor('#FFFFFF')
            .fontSize(13)
            .onClick(() => {
              const params: SessionEditParams = { gameId: game.id, sessionId: '' };
              this.pathStack.pushPathByName('sessionEdit', params);
            })
          Button('编辑')
            .layoutWeight(1)
            .height(40)
            .backgroundColor('#F1EFF6')
            .fontColor(ACCENT)
            .fontSize(13)
            .onClick(() => {
              const route: GameRoute = { id: game.id };
              this.pathStack.pushPathByName('gameEdit', route);
            })
          Button('删除')
            .height(40)
            .backgroundColor('#FBE7E7')
            .fontColor('#A33B3B')
            .fontSize(13)
            .onClick(() => this.confirmDelete())
        }
        .width('100%')

        if (game.notes !== null && game.notes.length > 0) {
          SectionCard({ title: '备注' }) {
            Text(game.notes)
              .fontSize(13)
              .fontColor(TEXT_SECONDARY)
              .width('100%')
              .lineHeight(20)
          }
        }

        this.sessionSection(game)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 0, bottom: 28 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
  }

  @Builder
  header(game: Game) {
    Row({ space: 14 }) {
      CoverImage({ title: game.title, url: game.coverURL, coverWidth: 108, coverHeight: 144, radius: 14 })

      Column({ space: 8 }) {
        Text(game.title)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(TEXT_PRIMARY)
          .maxLines(3)

        Select(GAME_STATUSES.map((status: string) => {
          const option: SelectOption = { value: statusLabel(status) };
          return option;
        }))
          .selected(GAME_STATUSES.indexOf(game.status))
          .value(statusLabel(game.status))
          .font({ size: 12 })
          .height(30)
          .backgroundColor('#F1EFF6')
          .borderRadius(12)
          .onSelect((index: number) => {
            this.changeStatus(GAME_STATUSES[index]);
          })

        Row({ space: 6 }) {
          StarRow({ rating: game.rating, starSize: 12 })
          if (game.platformNames.length > 0) {
            Text(game.platformNames.join(' · '))
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }
        }

        if (game.tags.length > 0) {
          Row({ space: 4 }) {
            ForEach(game.tags.slice(0, 4), (tag: string) => {
              Text(`#${tag}`)
                .fontSize(10)
                .fontColor(ACCENT)
                .backgroundColor('#F1EFF6')
                .borderRadius(8)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            }, (tag: string) => tag)
          }
        }

        Column({ space: 2 }) {
          if (game.startedAt !== null) {
            Text(`开始于 ${CivilDate.formatShort(game.startedAt)}`)
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }
          if (game.completedAt !== null) {
            Text(`完成于 ${CivilDate.formatShort(game.completedAt)}`)
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }
        }
        .alignItems(HorizontalAlign.Start)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding(14)
    .backgroundColor('#FFFFFF')
    .borderRadius(18)
  }

  @Builder
  stats(game: Game) {
    Row({ space: 10 }) {
      StatTile({ label: '累计', value: formatPlaytime(game.importedPlaytimeSeconds + this.localSeconds()) })
      StatTile({ label: '本地会话', value: formatPlaytime(this.localSeconds()) })
    }
    .width('100%')

    Row({ space: 10 }) {
      StatTile({ label: '导入时长', value: game.importedPlaytimeSeconds > 0 ? formatPlaytime(game.importedPlaytimeSeconds) : '—' })
      StatTile({ label: '会话数', value: `${this.sessions.length}` })
    }
    .width('100%')
  }

  @Builder
  sessionSection(game: Game) {
    SectionCard({ title: '游玩记录' }) {
      if (this.sessions.length === 0) {
        Column({ space: 8 }) {
          Text('还没有记录。每次游玩后手动添加一条，统计和热力图都来自这些记录。')
            .fontSize(12)
            .fontColor(TEXT_SECONDARY)
          Button('记录第一次游玩')
            .height(34)
            .fontSize(12)
            .backgroundColor(ACCENT)
            .fontColor('#FFFFFF')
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
              Column({ space: 2 }) {
                Text(CivilDate.formatFull(session.playedOn))
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(TEXT_PRIMARY)
                Text(session.startedAt !== null && session.endedAt !== null
                  ? `${formatTimeOfDay(Date.parse(session.startedAt))}–${formatTimeOfDay(Date.parse(session.endedAt))}`
                  : (session.platformName === null ? '' : session.platformName))
                  .fontSize(10)
                  .fontColor(TEXT_TERTIARY)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Text(formatPlaytime(session.durationSeconds))
                .fontSize(12)
                .fontColor(TEXT_SECONDARY)

              Text('删除')
                .fontSize(10)
                .fontColor('#A33B3B')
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
            .padding({ top: 8, bottom: 8 })
            .onClick(() => {
              const params: SessionEditParams = { gameId: session.gameId, sessionId: session.id };
              this.pathStack.pushPathByName('sessionEdit', params);
            })
            if (index < this.sessions.length - 1) {
              Divider().color('#F0EEF4')
            }
          }, (session: PlaySession) => session.id)
        }
        .width('100%')
      }
    }
  }
}
