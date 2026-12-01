import { common } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { Game, GAME_STATUSES, statusLabel } from '../domain/Models';
import { GameStore, GameDraft, emptyGameDraft } from '../data/GameStore';
import { CivilDate } from '../domain/CivilDate';
import { SectionCard } from '../components/Widgets';
import {
  ACCENT, CHIP_BG, DANGER_TEXT, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY,
  TEXT_TERTIARY
} from '../common/Theme';
import { SyncService } from '../services/sync/SyncService';
import { immersiveTitleBar } from '../common/TitleBarOptions';

@Component
export struct GameEditPage {
  @Prop gameId: string = '';
  @Consume('pathStack') pathStack: NavPathStack;
  @State loaded: boolean = false;
  @State title: string = '';
  @State platforms: string = 'Steam';
  @State status: string = 'backlog';
  @State hasRating: boolean = false;
  @State rating: number = 8;
  @State tags: string = '';
  @State genres: string = '';
  @State releaseYear: string = '';
  @State hasStarted: boolean = false;
  @State startedAt: string = '';
  @State hasCompleted: boolean = false;
  @State completedAt: string = '';
  @State notes: string = '';
  @State coverURL: string = '';
  @State importedPlaytime: number = 0;
  @State source: string = 'local';
  @State sourceGameId: string = '';
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    if (this.gameId.length === 0) {
      this.loaded = true;
      return;
    }
    const context: common.Context = getContext(this) as common.Context;
    try {
      const game: Game | null = await GameStore.get(context, this.gameId);
      if (game !== null) {
        this.title = game.title;
        this.platforms = game.platformNames.join(', ');
        this.status = game.status;
        this.hasRating = game.rating !== null;
        this.rating = game.rating === null ? 8 : game.rating;
        this.tags = game.tags.join(', ');
        this.genres = game.genres.join(', ');
        this.releaseYear = game.releaseYear === null ? '' : game.releaseYear.toString();
        this.hasStarted = game.startedAt !== null;
        this.startedAt = game.startedAt === null ? '' : game.startedAt;
        this.hasCompleted = game.completedAt !== null;
        this.completedAt = game.completedAt === null ? '' : game.completedAt;
        this.notes = game.notes === null ? '' : game.notes;
        this.coverURL = game.coverURL === null ? '' : game.coverURL;
        this.importedPlaytime = game.importedPlaytimeSeconds;
        this.source = game.source;
        this.sourceGameId = game.sourceGameId === null ? '' : game.sourceGameId;
      }
      this.loaded = true;
    } catch (error) {
      this.error = (error as Error).message;
      this.loaded = true;
    }
  }

  private splitList(text: string): string[] {
    const values: string[] = text.split(',');
    const extra: string[] = [];
    for (let i = 0; i < values.length; i++) {
      const pieces: string[] = values[i].split('，');
      for (let j = 0; j < pieces.length; j++) {
        const trimmed: string = pieces[j].trim();
        if (trimmed.length > 0) {
          extra.push(trimmed);
        }
      }
    }
    return extra;
  }

  private pickDate(current: string, apply: (value: string) => void): void {
    const selected: Date = current.length > 0 ? CivilDate.toLocalDate(current) : new Date();
    DatePickerDialog.show({
      start: new Date(1950, 0, 1),
      end: new Date(2100, 11, 31),
      selected: selected,
      onDateAccept: (value: Date) => {
        apply(CivilDate.fromDate(value));
      }
    });
  }

  private async save(): Promise<void> {
    this.error = '';
    if (this.title.trim().length === 0) {
      this.error = '标题不能为空';
      return;
    }
    let year: number | null = null;
    if (this.releaseYear.trim().length > 0) {
      year = Number(this.releaseYear.trim());
      if (Number.isNaN(year)) {
        this.error = '发行年份必须是数字';
        return;
      }
    }
    const context: common.Context = getContext(this) as common.Context;
    const platformList: string[] = this.splitList(this.platforms);
    const completed: string | null = this.hasCompleted ? this.completedAt : null;
    try {
      if (this.gameId.length === 0) {
        const draft: GameDraft = emptyGameDraft(this.title.trim());
        draft.platformNames = platformList.length > 0 ? platformList : ['Steam'];
        draft.status = this.status;
        draft.rating = this.hasRating ? this.rating : null;
        draft.tags = this.splitList(this.tags);
        draft.genres = this.splitList(this.genres);
        draft.releaseYear = year;
        draft.startedAt = this.hasStarted ? this.startedAt : null;
        draft.completedAt = completed;
        draft.notes = this.notes.trim().length > 0 ? this.notes.trim() : null;
        await GameStore.create(context, draft);
      } else {
        await GameStore.update(context, this.gameId, (game: Game) => {
          game.title = this.title.trim();
          game.platformNames = platformList.length > 0 ? platformList : ['Steam'];
          game.status = this.status;
          game.rating = this.hasRating ? this.rating : null;
          game.tags = this.splitList(this.tags);
          game.genres = this.splitList(this.genres);
          game.releaseYear = year;
          game.startedAt = this.hasStarted ? this.startedAt : null;
          game.completedAt = completed;
          game.notes = this.notes.trim().length > 0 ? this.notes.trim() : null;
          game.coverURL = this.coverURL.trim().length > 0 ? this.coverURL.trim() : null;
        });
      }
      SyncService.requestSync(context);
      SyncService.bumpLibrary();
      this.pathStack.pop();
    } catch (error) {
      this.error = (error as Error).message;
    }
  }

  build() {
    HdsNavDestination() {
      if (!this.loaded) {
        Column() {
          LoadingProgress().width(36).height(36)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Column({ space: 12 }) {
            SectionCard({ title: '基本信息' }) {
              Column({ space: 12 }) {
                this.field('标题', this.title, '例如：Hades', (value: string) => {
                  this.title = value;
                })

                if (this.source === 'steam') {
                  Row() {
                    Text('来源').fontSize(11).fontColor(TEXT_TERTIARY)
                    Blank()
                    Text(`Steam · App ${this.sourceGameId}`).fontSize(11).fontColor(TEXT_SECONDARY)
                  }
                  .width('100%')
                }

                this.field('平台（用逗号分隔）', this.platforms, 'Steam, Switch', (value: string) => {
                  this.platforms = value;
                })

                Row() {
                  Text('状态').fontSize(11).fontColor(TEXT_SECONDARY)
                  Blank()
                  Select(GAME_STATUSES.map((status: string) => {
                    const option: SelectOption = { value: statusLabel(status) };
                    return option;
                  }))
                    .selected(GAME_STATUSES.indexOf(this.status))
                    .value(statusLabel(this.status))
                    .font({ size: 12 })
                    .fontColor(TEXT_PRIMARY)
                    .selectedOptionFontColor(ACCENT)
                    .optionFontColor(TEXT_PRIMARY)
                    .height(32)
                    .backgroundColor(CHIP_BG)
                    .borderRadius(10)
                    .onSelect((index: number) => {
                      this.status = GAME_STATUSES[index];
                      if (this.status === 'completed' && !this.hasCompleted) {
                        this.hasCompleted = true;
                        this.completedAt = CivilDate.today();
                      }
                    })
                }
                .width('100%')

                Row() {
                  Text('评分').fontSize(11).fontColor(TEXT_SECONDARY)
                  Blank()
                  Toggle({ type: ToggleType.Switch, isOn: this.hasRating })
                    .onChange((value: boolean) => {
                      this.hasRating = value;
                    })
                }
                .width('100%')

                if (this.hasRating) {
                  Row({ space: 8 }) {
                    Slider({ value: this.rating, min: 0, max: 10, step: 0.5 })
                      .layoutWeight(1)
                      .onChange((value: number) => {
                        this.rating = value;
                      })
                    Text(this.rating.toFixed(1))
                      .fontSize(12)
                      .fontColor(TEXT_SECONDARY)
                      .width(34)
                  }
                  .width('100%')
                }

                this.field('发行年份', this.releaseYear, '可选，例如 2020', (value: string) => {
                  this.releaseYear = value;
                })
              }
              .width('100%')
            }

            SectionCard({ title: '分类' }) {
              Column({ space: 12 }) {
                this.field('标签（用逗号分隔）', this.tags, 'roguelike, 短流程', (value: string) => {
                  this.tags = value;
                })
                this.field('类型（用逗号分隔）', this.genres, 'Action, RPG', (value: string) => {
                  this.genres = value;
                })
                if (this.gameId.length > 0) {
                  this.field('封面 URL', this.coverURL, 'https://…', (value: string) => {
                    this.coverURL = value;
                  })
                }
              }
              .width('100%')
            }

            SectionCard({ title: '日期' }) {
              Column({ space: 10 }) {
                Row() {
                  Text('开始日期').fontSize(11).fontColor(TEXT_SECONDARY)
                  Blank()
                  Toggle({ type: ToggleType.Switch, isOn: this.hasStarted })
                    .onChange((value: boolean) => {
                      this.hasStarted = value;
                      if (value && this.startedAt.length === 0) {
                        this.startedAt = CivilDate.today();
                      }
                    })
                }
                .width('100%')
                if (this.hasStarted) {
                  Text(this.startedAt.length > 0 ? CivilDate.formatFull(this.startedAt) : '选择日期')
                    .fontSize(12)
                    .fontColor(TEXT_PRIMARY)
                    .backgroundColor(CHIP_BG)
                    .borderRadius(9)
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .onClick(() => this.pickDate(this.startedAt, (value: string) => {
                      this.startedAt = value;
                    }))
                }

                Row() {
                  Text('完成日期').fontSize(11).fontColor(TEXT_SECONDARY)
                  Blank()
                  Toggle({ type: ToggleType.Switch, isOn: this.hasCompleted })
                    .onChange((value: boolean) => {
                      this.hasCompleted = value;
                      if (value && this.completedAt.length === 0) {
                        this.completedAt = CivilDate.today();
                      }
                    })
                }
                .width('100%')
                if (this.hasCompleted) {
                  Text(this.completedAt.length > 0 ? CivilDate.formatFull(this.completedAt) : '选择日期')
                    .fontSize(12)
                    .fontColor(TEXT_PRIMARY)
                    .backgroundColor(CHIP_BG)
                    .borderRadius(9)
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .onClick(() => this.pickDate(this.completedAt, (value: string) => {
                      this.completedAt = value;
                    }))
                }
              }
              .width('100%')
            }

            SectionCard({ title: '备注' }) {
              TextArea({ text: this.notes, placeholder: '关于这个游戏的整体备注' })
                .height(110)
                .fontSize(12)
                .fontColor(TEXT_PRIMARY)
                .placeholderColor(TEXT_TERTIARY)
                .backgroundColor(CHIP_BG)
                .onChange((value: string) => {
                  this.notes = value;
                })
            }

            if (this.importedPlaytime > 0) {
              Text(`导入时长 ${this.importedPlaytime} 秒不会被编辑覆盖`)
                .fontSize(10)
                .fontColor(TEXT_TERTIARY)
            }

            if (this.error.length > 0) {
              Text(this.error)
                .fontSize(11)
                .fontColor(DANGER_TEXT)
            }

            Button(this.gameId.length === 0 ? '创建游戏' : '保存')
              .width('100%')
              .height(44)
              .backgroundColor(ACCENT)
              .fontColor('#FFFFFF')
              .fontSize(14)
              .onClick(() => this.save())
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 88, bottom: 28 })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
      }
    }
    .titleBar(immersiveTitleBar(this.gameId.length === 0 ? '新建游戏' : '编辑游戏'))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .backgroundColor(PAGE_BG)
  }

  @Builder
  field(label: string, value: string, placeholder: string, onChange: (value: string) => void) {
    Column({ space: 6 }) {
      Text(label)
        .fontSize(11)
        .fontColor(TEXT_SECONDARY)
      TextInput({ text: value, placeholder: placeholder })
        .height(40)
        .fontSize(13)
        .fontColor(TEXT_PRIMARY)
        .placeholderColor(TEXT_TERTIARY)
        .backgroundColor(CHIP_BG)
        .borderRadius(10)
        .onChange(onChange)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}
