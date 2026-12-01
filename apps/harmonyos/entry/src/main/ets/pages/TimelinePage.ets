import { common } from '@kit.AbilityKit';
import { Game, PlaySession, portraitCoverURL } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import { CivilDate } from '../domain/CivilDate';
import { formatPlaytime, formatTimeOfDay } from '../domain/Time';
import { EmptyHint } from '../components/Widgets';
import { ACCENT, CARD_BG, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY } from '../common/Theme';
import { SessionEditParams } from '../common/Nav';

interface SessionGroup {
  date: string;
  sessions: PlaySession[];
  seconds: number;
}

@Component
export struct TimelinePage {
  @Consume('pathStack') pathStack: NavPathStack;
  @State sessions: PlaySession[] = [];
  @State games: Game[] = [];
  @State gameFilter: string = '';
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

  private filtered(): PlaySession[] {
    if (this.gameFilter.length === 0) {
      return this.sessions;
    }
    return this.sessions.filter((session: PlaySession) => session.gameId === this.gameFilter);
  }

  private grouped(): SessionGroup[] {
    const groups: SessionGroup[] = [];
    const byDate: Record<string, SessionGroup> = {};
    const list: PlaySession[] = this.filtered();
    for (let i = 0; i < list.length; i++) {
      const session: PlaySession = list[i];
      if (byDate[session.playedOn] === undefined) {
        byDate[session.playedOn] = { date: session.playedOn, sessions: [], seconds: 0 };
        groups.push(byDate[session.playedOn]);
      }
      byDate[session.playedOn].sessions.push(session);
      byDate[session.playedOn].seconds += session.durationSeconds;
    }
    groups.sort((left: SessionGroup, right: SessionGroup) => left.date > right.date ? -1 : 1);
    return groups;
  }

  private gameCover(gameId: string): string | null {
    for (let i = 0; i < this.games.length; i++) {
      if (this.games[i].id === gameId) {
        return portraitCoverURL(this.games[i]);
      }
    }
    return null;
  }

  private gameTitle(gameId: string): string {
    for (let i = 0; i < this.games.length; i++) {
      if (this.games[i].id === gameId) {
        return this.games[i].title;
      }
    }
    return '未知游戏';
  }

  private totalSeconds(): number {
    let total: number = 0;
    const list: PlaySession[] = this.filtered();
    for (let i = 0; i < list.length; i++) {
      total += list[i].durationSeconds;
    }
    return total;
  }

  private filterOptions(): SelectOption[] {
    const options: SelectOption[] = [{ value: '全部游戏' }];
    for (let i = 0; i < this.games.length; i++) {
      options.push({ value: this.games[i].title });
    }
    return options;
  }

  private filterIndex(): number {
    if (this.gameFilter.length === 0) {
      return 0;
    }
    for (let i = 0; i < this.games.length; i++) {
      if (this.games[i].id === this.gameFilter) {
        return i + 1;
      }
    }
    return 0;
  }

  build() {
    Column({ space: 0 }) {
      Row({ space: 10 }) {
        Select(this.filterOptions())
          .selected(this.filterIndex())
          .value(this.gameFilter.length === 0 ? '全部游戏' : this.gameTitle(this.gameFilter))
          .font({ size: 12 })
          .height(34)
          .backgroundColor(CARD_BG)
          .borderRadius(12)
          .onSelect((index: number) => {
            this.gameFilter = index === 0 ? '' : this.games[index - 1].id;
          })
        Text(this.sessions.length === 0 ? '每次游玩手动记一条' : `${this.filtered().length} 次 · ${formatPlaytime(this.totalSeconds())}`)
          .fontSize(11)
          .fontColor(TEXT_TERTIARY)
        Blank()
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 8 })

      if (this.sessions.length === 0) {
        EmptyHint({
          title: '还没有游玩记录',
          detail: '每次游玩后手动记录一条。导入的平台累计时长不会生成会话，也不会伪造日期。',
          actionLabel: '',
          onAction: () => {}
        })
      } else {
        List() {
          ForEach(this.grouped(), (group: SessionGroup) => {
            ListItemGroup({ header: this.groupHeader(group) }) {
              ForEach(group.sessions, (session: PlaySession) => {
                ListItem() {
                  this.sessionRow(session)
                }
                .onClick(() => {
                  const params: SessionEditParams = { gameId: session.gameId, sessionId: session.id };
                  this.pathStack.pushPathByName('sessionEdit', params);
                })
              }, (session: PlaySession) => session.id)
            }
          }, (group: SessionGroup) => group.date)
        }
        .layoutWeight(1)
        .padding({ left: 16, right: 16, bottom: 104 })
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ top: 80 })
    .backgroundColor(PAGE_BG)
  }

  @Builder
  groupHeader(group: SessionGroup) {
    Row() {
      Text(CivilDate.formatFull(group.date))
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(TEXT_PRIMARY)
      Text(` · ${formatPlaytime(group.seconds)}`)
        .fontSize(11)
        .fontColor(ACCENT)
      Blank()
      Text(CivilDate.formatRelative(group.date, CivilDate.today()))
        .fontSize(10)
        .fontColor(TEXT_TERTIARY)
    }
    .width('100%')
    .padding({ top: 12, bottom: 6 })
  }

  @Builder
  sessionRow(session: PlaySession) {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Text(this.gameTitle(session.gameId))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_PRIMARY)
          .maxLines(1)
        Row({ space: 6 }) {
          if (session.platformName !== null) {
            Text(session.platformName)
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }
          if (session.note !== null && session.note.length > 0) {
            Text(session.note)
              .fontSize(10)
              .fontColor(TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (session.startedAt !== null && session.endedAt !== null) {
        Text(`${formatTimeOfDay(Date.parse(session.startedAt))}–${formatTimeOfDay(Date.parse(session.endedAt))}`)
          .fontSize(10)
          .fontColor(TEXT_TERTIARY)
      }

      Text(formatPlaytime(session.durationSeconds))
        .fontSize(12)
        .fontColor(TEXT_SECONDARY)
    }
    .width('100%')
    .padding(12)
    .backgroundColor(CARD_BG)
    .borderRadius(16)
    .shadow({ radius: 14, color: '#12000000', offsetX: 0, offsetY: 4 })
    .margin({ bottom: 8 })
  }
}
