import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Game, PlaySession, GAME_STATUSES, statusLabel } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import { Settings } from '../data/Settings';
import { EmptyHint, GameCoverCard, GameHeroRow } from '../components/Widgets';
import { CivilDate } from '../domain/CivilDate';
import { formatCompactPlaytime } from '../domain/Time';
import {
  ACCENT, CARD_BG, CHIP_BG, CONTENT_BOTTOM_INSET, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY
} from '../common/Theme';
import { GameRoute } from '../common/Nav';

const SORT_LABELS: string[] = ['最近游玩', '累计时长', '评分', '添加时间', '名称'];

@Component
export struct LibraryPage {
  @Consume('pathStack') pathStack: NavPathStack;
  @State games: Game[] = [];
  @State sessions: PlaySession[] = [];
  @State query: string = '';
  @State statusFilter: string = '';
  @State sortIndex: number = 0;
  @State layout: string = 'list';
  @State columns: number = 2;
  @StorageLink('library.revision') @Watch('onRevision') revision: number = 0;

  aboutToAppear(): void {
    this.loadPreferences();
    this.reload();
  }

  onRevision(): void {
    this.reload();
  }

  private async loadPreferences(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    try {
      const layout: string | null = await Settings.get(context, 'library.layout');
      if (layout === 'list' || layout === 'grid') {
        this.layout = layout;
      }
      const columns: string | null = await Settings.get(context, 'library.columns');
      if (columns === '2' || columns === '3') {
        this.columns = Number(columns);
      }
    } catch (error) {
      // Defaults are fine.
    }
  }

  private savePreferences(): void {
    const context: common.Context = getContext(this) as common.Context;
    Settings.set(context, 'library.layout', this.layout);
    Settings.set(context, 'library.columns', this.columns.toString());
  }

  private async reload(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    try {
      this.games = await GameStore.list(context);
    } catch (error) {
      hilog.error(0x0000, 'Veyora', 'games reload failed: %{public}s', (error as Error).message);
      this.games = [];
    }
    try {
      this.sessions = await SessionStore.listAll(context);
    } catch (error) {
      hilog.error(0x0000, 'Veyora', 'sessions reload failed: %{public}s', (error as Error).message);
      this.sessions = [];
    }
  }

  private totalSeconds(gameId: string): number {
    let total: number = 0;
    for (let i = 0; i < this.sessions.length; i++) {
      if (this.sessions[i].gameId === gameId) {
        total += this.sessions[i].durationSeconds;
      }
    }
    return total;
  }

  private lastPlayed(gameId: string): string {
    let latest: string = '';
    for (let i = 0; i < this.sessions.length; i++) {
      if (this.sessions[i].gameId === gameId && this.sessions[i].playedOn > latest) {
        latest = this.sessions[i].playedOn;
      }
    }
    if (latest.length === 0) {
      return '';
    }
    return CivilDate.formatRelative(latest, CivilDate.today());
  }

  private filtered(): Game[] {
    const query: string = this.query.trim().toLowerCase();
    const list: Game[] = this.games.filter((game: Game) => {
      if (this.statusFilter.length > 0 && game.status !== this.statusFilter) {
        return false;
      }
      if (query.length > 0) {
        const haystack: string = `${game.title} ${game.tags.join(' ')} ${game.platformNames.join(' ')}`.toLowerCase();
        if (haystack.indexOf(query) < 0) {
          return false;
        }
      }
      return true;
    });

    if (this.sortIndex === 0) {
      list.sort((left: Game, right: Game) => {
        const a: string = this.lastPlayed(left.id);
        const b: string = this.lastPlayed(right.id);
        if (a !== b) {
          return a > b ? -1 : 1;
        }
        return left.updatedAt > right.updatedAt ? -1 : 1;
      });
    } else if (this.sortIndex === 1) {
      list.sort((left: Game, right: Game) => this.totalSeconds(right.id) - this.totalSeconds(left.id));
    } else if (this.sortIndex === 2) {
      list.sort((left: Game, right: Game) => {
        const a: number = left.rating === null ? -1 : left.rating;
        const b: number = right.rating === null ? -1 : right.rating;
        return b - a;
      });
    } else if (this.sortIndex === 3) {
      list.sort((left: Game, right: Game) => left.createdAt > right.createdAt ? -1 : 1);
    } else {
      list.sort((left: Game, right: Game) => left.title.localeCompare(right.title));
    }
    return list;
  }

  private subtitle(): string {
    let total: number = 0;
    for (let i = 0; i < this.games.length; i++) {
      total += this.games[i].importedPlaytimeSeconds + this.totalSeconds(this.games[i].id);
    }
    return `${this.games.length} 个 · ${formatCompactPlaytime(total)}`;
  }

  build() {
    Column({ space: 0 }) {
      this.searchRow()
      this.displayRow()
      this.filterRow()

      if (this.games.length === 0) {
        EmptyHint({
          title: '还没有游戏',
          detail: '先添加一个游戏，然后就可以记录每次游玩。所有数据都保存在本机，离线也能用。',
          actionLabel: '新建游戏',
          onAction: () => this.openEditor('')
        })
      } else if (this.filtered().length === 0) {
        EmptyHint({
          title: '没有匹配的游戏',
          detail: '试试清除搜索或状态筛选。',
          actionLabel: '清除筛选',
          onAction: () => {
            this.query = '';
            this.statusFilter = '';
          }
        })
      } else if (this.layout === 'grid') {
        this.grid()
      } else {
        this.list()
      }
    }
    .width('100%')
    .height('100%')
    .padding({ top: 80 })
    .backgroundColor(PAGE_BG)
  }

  @Builder
  grid() {
    Grid() {
      ForEach(this.filtered(), (game: Game) => {
        GridItem() {
          GameCoverCard({
            game: game,
            totalSeconds: game.importedPlaytimeSeconds + this.totalSeconds(game.id),
            compact: this.columns === 3
          })
        }
        .onClick(() => this.openDetail(game.id))
      }, (game: Game) => `${game.id}-${game.updatedAt}-${this.totalSeconds(game.id)}`)
    }
    .columnsTemplate(this.columns === 2 ? '1fr 1fr' : '1fr 1fr 1fr')
    .columnsGap(10)
    .rowsGap(10)
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 16, right: 16, bottom: CONTENT_BOTTOM_INSET })
    .scrollBar(BarState.Off)
  }

  @Builder
  list() {
    List({ space: 10 }) {
      ForEach(this.filtered(), (game: Game) => {
        ListItem() {
          GameHeroRow({
            game: game,
            totalSeconds: game.importedPlaytimeSeconds + this.totalSeconds(game.id),
            lastPlayed: this.lastPlayed(game.id)
          })
        }
        .onClick(() => this.openDetail(game.id))
      }, (game: Game) => `${game.id}-${game.updatedAt}-${this.totalSeconds(game.id)}`)
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 16, right: 16, bottom: CONTENT_BOTTOM_INSET })
    .scrollBar(BarState.Off)
  }

  private openDetail(id: string): void {
    const route: GameRoute = { id: id };
    this.pathStack.pushPathByName('gameDetail', route);
  }

  private openEditor(id: string): void {
    const route: GameRoute = { id: id };
    this.pathStack.pushPathByName('gameEdit', route);
  }

  @Builder
  searchRow() {
    Row() {
      Search({ value: this.query, placeholder: '搜索名称、标签、平台' })
        .height(38)
        .layoutWeight(1)
        .backgroundColor(CARD_BG)
        .borderRadius(12)
        .onChange((value: string) => {
          this.query = value;
        })

      Select(SORT_LABELS.map((label: string) => {
        const option: SelectOption = { value: label };
        return option;
      }))
        .selected(this.sortIndex)
        .value(SORT_LABELS[this.sortIndex])
        .font({ size: 12 })
        .height(38)
        .backgroundColor(CARD_BG)
        .borderRadius(12)
        .margin({ left: 8 })
        .onSelect((index: number) => {
          this.sortIndex = index;
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 8 })
  }

  @Builder
  displayRow() {
    Row({ space: 8 }) {
      Row({ space: 0 }) {
        this.layoutChip('list', '列表')
        this.layoutChip('grid', '卡片')
      }
      .padding(3)
      .backgroundColor(CARD_BG)
      .borderRadius(12)

      if (this.layout === 'grid') {
        Row({ space: 0 }) {
          this.columnChip(2, '2')
          this.columnChip(3, '3')
        }
        .padding(3)
        .backgroundColor(CARD_BG)
        .borderRadius(12)
      }

      Blank()

      Text(this.subtitle())
        .fontSize(11)
        .fontColor(TEXT_TERTIARY)
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 8 })
  }

  @Builder
  layoutChip(value: string, label: string) {
    Text(label)
      .fontSize(11)
      .fontWeight(this.layout === value ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.layout === value ? '#FFFFFF' : TEXT_PRIMARY)
      .backgroundColor(this.layout === value ? ACCENT : '#00000000')
      .borderRadius(9)
      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .onClick(() => {
        this.layout = value;
        this.savePreferences();
      })
  }

  @Builder
  columnChip(value: number, label: string) {
    Text(label)
      .fontSize(11)
      .fontWeight(this.columns === value ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.columns === value ? '#FFFFFF' : TEXT_PRIMARY)
      .backgroundColor(this.columns === value ? ACCENT : '#00000000')
      .borderRadius(9)
      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .onClick(() => {
        this.columns = value;
        this.savePreferences();
      })
  }

  @Builder
  filterRow() {
    Scroll() {
      Row({ space: 8 }) {
        this.chip('', '全部')
        ForEach(GAME_STATUSES, (status: string) => {
          this.chip(status, statusLabel(status))
        }, (status: string) => status)
      }
      .padding({ left: 16, right: 16, top: 2, bottom: 8 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  @Builder
  chip(value: string, label: string) {
    Text(label)
      .fontSize(12)
      .fontWeight(this.statusFilter === value ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.statusFilter === value ? '#FFFFFF' : TEXT_PRIMARY)
      .backgroundColor(this.statusFilter === value ? ACCENT : CHIP_BG)
      .borderRadius(14)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .onClick(() => {
        this.statusFilter = value;
      })
  }
}
