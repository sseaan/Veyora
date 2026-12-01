import { common } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { Game, PlaySession, GAME_STATUSES, statusLabel, heroCoverURL } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import { CoverImage, SectionCard, EmptyHint } from '../components/Widgets';
import { DetailHeaderStats } from '../components/DetailStats';
import { SessionCreateSheet } from '../components/SessionCreateSheet';
import { CivilDate } from '../domain/CivilDate';
import {
  formatPlaytime, formatTimeOfDay, formatRating, formatCompactPlaytime, formatTimestamp
} from '../domain/Time';
import {
  ACCENT, ACCENT_SOFT_BG, ACCENT_SOFT_BORDER, CARD_ALT_BG, CARD_BG, CHIP_BG, DANGER_SOFT_BG,
  DANGER_TEXT, DIVIDER, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY, cardShadow, coverColors
} from '../common/Theme';
import { GameRoute, SessionEditParams } from '../common/Nav';
import { immersiveTitleBar } from '../common/TitleBarOptions';
import { SyncService } from '../services/sync/SyncService';
import { Credentials, SECRET_SGDB, SECRET_STEAM } from '../services/sync/Credentials';
import { SteamClient } from '../services/steam/SteamClient';
import { SteamImportService } from '../services/steam/SteamImport';
import {
  ArtworkService, SGDB_GRID, SGDB_HERO, SGDBImage, SteamGridDBClient, previewURL
} from '../services/steam/SteamGridDB';
import { SteamStore } from '../data/SteamStore';
import { isoToMillis } from '../domain/Time';

/** Scraper-wall detail: full-bleed art, poster, stat strip, content tabs. */
@Component
export struct GameDetailPage {
  @Prop gameId: string = '';
  @Consume('pathStack') pathStack: NavPathStack;
  @State game: Game | null = null;
  @State sessions: PlaySession[] = [];
  @State tab: number = 0;
  @State hasSteamKey: boolean = false;
  @State hasSGDBKey: boolean = false;
  @State metadataBusy: boolean = false;
  @State metadataMessage: string = '';
  @State metadataAt: string = '';
  @State showSessionSheet: boolean = false;
  @State artworkOpen: boolean = false;
  @State artworkKind: string = SGDB_GRID;
  @State artworkImages: SGDBImage[] = [];
  @State artworkLoading: boolean = false;
  @State artworkError: string = '';
  @StorageLink('library.revision') @Watch('onRevision') revision: number = 0;

  aboutToAppear(): void {
    this.initialize();
  }

  private async initialize(): Promise<void> {
    await this.reload();
    await this.loadSteamState();
  }

  private async loadSteamState(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    this.hasSteamKey = await Credentials.loadSecret(SECRET_STEAM) !== null;
    this.hasSGDBKey = await Credentials.loadSecret(SECRET_SGDB) !== null;
    if (this.game !== null && this.game.source === 'steam') {
      this.metadataAt = await SteamStore.metadataAt(context, this.gameId) ?? '';
      this.refreshMetadataIfNeeded();
    }
  }

  private openExternal(url: string): void {
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    context.startAbility({ action: 'ohos.want.action.viewData', uri: url }).catch(() => {});
  }

  private async refreshMetadataIfNeeded(): Promise<void> {
    if (this.game === null || this.game.source !== 'steam' || !this.hasSteamKey) {
      return;
    }
    await this.refreshMetadata(false);
  }

  private async refreshMetadata(force: boolean): Promise<void> {
    const game: Game | null = this.game;
    if (game === null || this.metadataBusy) {
      return;
    }
    const context: common.Context = getContext(this) as common.Context;
    const key: string | null = await Credentials.loadSecret(SECRET_STEAM);
    if (key === null) {
      this.metadataMessage = '先在设置里填写 Steam API Key';
      return;
    }
    this.metadataBusy = true;
    this.metadataMessage = '';
    try {
      const details = await SteamImportService.refreshMetadata(context, game.id, key, force);
      if (details !== null) {
        await this.reload();
        this.metadataAt = await SteamStore.metadataAt(context, game.id) ?? '';
        if (force) {
          this.metadataMessage = '元数据已更新';
        }
        SyncService.requestSync(context);
      }
    } catch (error) {
      if (force) {
        this.metadataMessage = (error as Error).message;
      }
    } finally {
      this.metadataBusy = false;
    }
  }

  private async openArtwork(kind: string): Promise<void> {
    this.artworkKind = kind;
    this.artworkOpen = true;
    this.artworkImages = [];
    this.artworkError = '';
    await this.loadArtwork(false);
  }

  private async loadArtwork(force: boolean): Promise<void> {
    const game: Game | null = this.game;
    if (game === null || game.sourceGameId === null) {
      return;
    }
    const key: string | null = await Credentials.loadSecret(SECRET_SGDB);
    if (key === null) {
      this.artworkError = '先在设置里填写 SteamGridDB API Key';
      return;
    }
    this.artworkLoading = true;
    try {
      const client: SteamGridDBClient = new SteamGridDBClient(key);
      this.artworkImages = await client.images(game.sourceGameId, this.artworkKind, force);
    } catch (error) {
      this.artworkError = (error as Error).message;
    } finally {
      this.artworkLoading = false;
    }
  }

  private async selectArtwork(image: SGDBImage): Promise<void> {
    const game: Game | null = this.game;
    if (game === null) {
      return;
    }
    const context: common.Context = getContext(this) as common.Context;
    try {
      await ArtworkService.apply(context, game.id, this.artworkKind, image);
      this.artworkOpen = false;
      SyncService.requestSync(context);
      SyncService.bumpLibrary();
      await this.reload();
    } catch (error) {
      this.artworkError = (error as Error).message;
    }
  }

  private async resetArtwork(): Promise<void> {
    const game: Game | null = this.game;
    if (game === null) {
      return;
    }
    const context: common.Context = getContext(this) as common.Context;
    await ArtworkService.reset(context, game.id);
    this.artworkOpen = false;
    SyncService.requestSync(context);
    SyncService.bumpLibrary();
    await this.reload();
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
        fontColor: DANGER_TEXT,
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
            if (this.game.source === 'steam') {
              this.steamCard(this.game)
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 96, bottom: 40 })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .bindSheet(this.showSessionSheet, this.sessionSheetBuilder(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: false,
          showClose: false,
          blurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
          backgroundColor: $r('app.color.sheet_bg'),
          radius: { topLeft: 32, topRight: 32, bottomLeft: 0, bottomRight: 0 },
          onDisappear: () => {
            this.showSessionSheet = false;
          }
        })
      }
    }
    .titleBar(immersiveTitleBar(this.game === null ? '游戏' : this.game.title))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .backgroundColor(PAGE_BG)
  }

  @Builder
  sessionSheetBuilder() {
    SessionCreateSheet({
      initialGameId: this.gameId,
      onSaved: () => {
        this.showSessionSheet = false;
        this.reload();
      },
      onClose: () => {
        this.showSessionSheet = false;
      },
      onAddGame: () => {
        this.showSessionSheet = false;
      }
    })
  }

  @Builder
  hero(game: Game) {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (heroCoverURL(game) !== null) {
        Image(heroCoverURL(game))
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
        this.showSessionSheet = true;
      })

      Button() {
        SymbolGlyph($r('sys.symbol.pencil_line'))
          .fontSize(19)
          .fontColor([ACCENT])
      }
      .width(46)
      .height(46)
      .type(ButtonType.Circle)
      .backgroundColor(ACCENT_SOFT_BG)
      .border({ width: 0.5, color: ACCENT_SOFT_BORDER })
      .onClick(() => {
        const route: GameRoute = { id: game.id };
        this.pathStack.pushPathByName('gameEdit', route);
      })

      Button() {
        SymbolGlyph($r('sys.symbol.trash'))
          .fontSize(19)
          .fontColor([DANGER_TEXT])
      }
      .width(46)
      .height(46)
      .type(ButtonType.Circle)
      .backgroundColor(DANGER_SOFT_BG)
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
    .border({ width: { bottom: 0.5 }, color: DIVIDER })
  }

  @Builder
  tabButton(index: number, label: string) {
    Column({ space: 7 }) {
      Text(label)
        .fontSize(13)
        .fontWeight(this.tab === index ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.tab === index ? ACCENT : TEXT_PRIMARY)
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
    SectionCard({ title: '关于这款游戏' }) {
      Column({ space: 10 }) {
        if (game.notes !== null && game.notes.length > 0) {
          Text(game.notes)
            .fontSize(13)
            .lineHeight(22)
            .fontColor(TEXT_PRIMARY)
            .width('100%')
        } else {
          Row({ space: 12 }) {
            Text('还没有备注。记下整体印象、通关感想，或下一步想玩什么。')
              .fontSize(12)
              .lineHeight(20)
              .fontColor(TEXT_SECONDARY)
              .layoutWeight(1)
            Button('添加备注')
              .fontSize(11)
              .height(30)
              .backgroundColor(CHIP_BG)
              .fontColor(ACCENT)
              .onClick(() => {
                const route: GameRoute = { id: game.id };
                this.pathStack.pushPathByName('gameEdit', route);
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
      }
      .width('100%')
    }

    SectionCard({ title: '基本信息' }) {
      Column({ space: 10 }) {
        Row({ space: 10 }) {
          this.factTile('平台', game.platformNames.length === 0 ? '未填写' : game.platformNames.join(' · '))
          this.factTile('发行年份', game.releaseYear === null ? '未填写' : `${game.releaseYear} 年`)
        }
        .width('100%')

        Row({ space: 10 }) {
          this.factTile('开始日期', game.startedAt === null ? '未填写' : CivilDate.formatFull(game.startedAt))
          this.factTile('完成日期', game.completedAt === null ? '未填写' : CivilDate.formatFull(game.completedAt))
        }
        .width('100%')

        Row({ space: 10 }) {
          this.factTile('来源', this.sourceLabel(game))
          this.factTile('导入时长', game.importedPlaytimeSeconds > 0
            ? formatCompactPlaytime(game.importedPlaytimeSeconds) : '无')
        }
        .width('100%')

        Row({ space: 10 }) {
          this.factTile('游玩记录', `${this.sessions.length} 次`)
          this.factTile('添加时间',
            CivilDate.formatFull(CivilDate.fromDate(new Date(Date.parse(game.createdAt)))))
        }
        .width('100%')
      }
      .width('100%')
    }

    if (game.tags.length > 0 || game.genres.length > 0) {
      SectionCard({ title: '标签与类型' }) {
        Column({ space: 12 }) {
          if (game.tags.length > 0) {
            this.chipGroup('标签', game.tags, false)
          }
          if (game.genres.length > 0) {
            this.chipGroup('类型', game.genres, true)
          }
        }
        .width('100%')
      }
    }
  }

  @Builder
  factTile(label: string, value: string) {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(10)
        .fontColor(TEXT_TERTIARY)
      Text(value)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(TEXT_PRIMARY)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor(CARD_ALT_BG)
    .borderRadius(12)
  }

  @Builder
  chipGroup(label: string, values: string[], accent: boolean) {
    Column({ space: 6 }) {
      Text(label)
        .fontSize(10)
        .fontColor(TEXT_TERTIARY)
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(values, (value: string) => {
          Text(value)
            .fontSize(11)
            .fontColor(accent ? ACCENT : TEXT_PRIMARY)
            .backgroundColor(accent ? ACCENT_SOFT_BG : CHIP_BG)
            .borderRadius(9)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .margin({ right: 6, bottom: 6 })
        }, (value: string) => value)
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  steamCard(game: Game) {
    SectionCard({ title: 'Steam' }) {
      Column({ space: 10 }) {
        if (game.sourceGameId !== null) {
          Row({ space: 10 }) {
            Text(`App ID ${game.sourceGameId}`)
              .fontSize(11)
              .fontColor(TEXT_TERTIARY)
            Text('SteamDB')
              .fontSize(11)
              .fontColor(ACCENT)
              .onClick(() => this.openExternal(`https://steamdb.info/app/${game.sourceGameId}/`))
            Text('时长图表')
              .fontSize(11)
              .fontColor(ACCENT)
              .onClick(() => this.openExternal(`https://steamdb.info/app/${game.sourceGameId}/charts/`))
            Blank()
            Button(this.metadataBusy ? '更新中…' : '刷新元数据')
              .fontSize(10)
              .height(28)
              .backgroundColor(CHIP_BG)
              .fontColor(ACCENT)
              .onClick(() => this.refreshMetadata(true))
          }
          .width('100%')

          if (this.metadataAt.length > 0) {
            Text(`元数据更新于 ${formatTimestamp(this.metadataAt)}`)
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }
          if (this.metadataMessage.length > 0) {
            Text(this.metadataMessage)
              .fontSize(10)
              .fontColor(TEXT_SECONDARY)
          }

          Row({ space: 8 }) {
            Button('更换封面')
              .fontSize(10)
              .height(28)
              .backgroundColor(CHIP_BG)
              .fontColor(ACCENT)
              .onClick(() => this.openArtwork(SGDB_GRID))
            Button('更换横幅')
              .fontSize(10)
              .height(28)
              .backgroundColor(CHIP_BG)
              .fontColor(ACCENT)
              .onClick(() => this.openArtwork(SGDB_HERO))
            if (game.artworkAttribution !== null) {
              Button('恢复官方图')
                .fontSize(10)
                .height(28)
                .backgroundColor(CHIP_BG)
                .fontColor(TEXT_SECONDARY)
                .onClick(() => this.resetArtwork())
            }
            Blank()
          }
          .width('100%')

          if (game.artworkAttribution !== null) {
            Row({ space: 6 }) {
              Text(game.artworkAttribution)
                .fontSize(10)
                .fontColor(TEXT_TERTIARY)
              if (game.artworkSourceURL !== null) {
                Text('来源')
                  .fontSize(10)
                  .fontColor(ACCENT)
                  .onClick(() => this.openExternal(game.artworkSourceURL as string))
              }
            }
          } else if (!this.hasSGDBKey) {
            Text('在设置里填写 SteamGridDB API Key 可更换社区艺术图。')
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }

          if (this.artworkOpen) {
            Column({ space: 8 }) {
              Row({ space: 6 }) {
                Button('封面')
                  .fontSize(10)
                  .height(28)
                  .backgroundColor(this.artworkKind === SGDB_GRID ? ACCENT : CHIP_BG)
                  .fontColor(this.artworkKind === SGDB_GRID ? '#FFFFFF' : TEXT_SECONDARY)
                  .onClick(() => this.openArtwork(SGDB_GRID))
                Button('横幅')
                  .fontSize(10)
                  .height(28)
                  .backgroundColor(this.artworkKind === SGDB_HERO ? ACCENT : CHIP_BG)
                  .fontColor(this.artworkKind === SGDB_HERO ? '#FFFFFF' : TEXT_SECONDARY)
                  .onClick(() => this.openArtwork(SGDB_HERO))
                Blank()
                Button('关闭')
                  .fontSize(10)
                  .height(28)
                  .backgroundColor(CHIP_BG)
                  .fontColor(TEXT_SECONDARY)
                  .onClick(() => {
                    this.artworkOpen = false;
                  })
              }
              .width('100%')

              if (this.artworkLoading) {
                Row({ space: 8 }) {
                  LoadingProgress().width(18).height(18).color(ACCENT)
                  Text('正在获取…').fontSize(10).fontColor(TEXT_SECONDARY)
                }
                .width('100%')
              } else if (this.artworkError.length > 0) {
                Column({ space: 6 }) {
                  Text(this.artworkError)
                    .fontSize(10)
                    .fontColor(DANGER_TEXT)
                  Button('重试')
                    .fontSize(10)
                    .height(28)
                    .backgroundColor(CHIP_BG)
                    .fontColor(ACCENT)
                    .onClick(() => this.loadArtwork(true))
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
              } else if (this.artworkImages.length === 0) {
                Text('SteamGridDB 还没有这张游戏的艺术图。')
                  .fontSize(10)
                  .fontColor(TEXT_TERTIARY)
              } else {
                Scroll() {
                  Row({ space: 8 }) {
                    ForEach(this.artworkImages, (image: SGDBImage) => {
                      Column({ space: 3 }) {
                        Image(previewURL(image))
                          .width(this.artworkKind === SGDB_GRID ? 92 : 150)
                          .height(this.artworkKind === SGDB_GRID ? 138 : 80)
                          .objectFit(ImageFit.Cover)
                          .borderRadius(8)
                        if (image.author !== undefined && image.author.name !== undefined) {
                          Text(image.author.name)
                            .fontSize(9)
                            .fontColor(TEXT_TERTIARY)
                            .maxLines(1)
                        }
                      }
                      .onClick(() => this.selectArtwork(image))
                    }, (image: SGDBImage) => `${image.id}`)
                  }
                }
                .scrollable(ScrollDirection.Horizontal)
                .scrollBar(BarState.Off)
                .width('100%')
              }
            }
            .width('100%')
            .padding(10)
            .backgroundColor(CARD_ALT_BG)
            .borderRadius(10)
          }
        }

        Text('Steam 不提供历史逐次会话：导入的累计时长只计入总览，不会生成游玩日期。')
          .fontSize(10)
          .fontColor(TEXT_TERTIARY)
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
                .fontColor([DANGER_TEXT])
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
              Divider().color(DIVIDER)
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
          .backgroundColor(CHIP_BG)
          .borderRadius(17)
          .margin({ top: 8 })
          .onClick(() => {
        this.showSessionSheet = true;
      })
        }
        .width('100%')
      }
    }
  }
}
