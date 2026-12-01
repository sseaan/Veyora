import { common } from '@kit.AbilityKit';
import { HdsNavDestination, HdsNavDestinationTitleMode } from '@kit.UIDesignKit';
import { Game, PlaySession } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore, SessionDraft, emptySessionDraft } from '../data/SessionStore';
import { CivilDate } from '../domain/CivilDate';
import { isoOfDate, formatPlaytime, formatTimeOfDay } from '../domain/Time';
import { SectionCard } from '../components/Widgets';
import {
  ACCENT, ACCENT_SOFT_BG, ACCENT_SOFT_BORDER, CARD_BG, CHIP_BG, DANGER_TEXT, PAGE_BG, TEXT_PRIMARY,
  TEXT_SECONDARY, TEXT_TERTIARY
} from '../common/Theme';
import { SessionEditParams } from '../common/Nav';
import { immersiveTitleBar } from '../common/TitleBarOptions';
import { SyncService } from '../services/sync/SyncService';

@Component
export struct SessionEditPage {
  @Prop params: SessionEditParams = { gameId: '', sessionId: '' };
  @Consume('pathStack') pathStack: NavPathStack;
  @State loaded: boolean = false;
  @State games: Game[] = [];
  @State gameId: string = '';
  @State playedOn: string = CivilDate.today();
  @State hours: number = 1;
  @State minutes: number = 0;
  @State useExact: boolean = false;
  @State startHour: number = 20;
  @State startMinute: number = 0;
  @State endHour: number = 21;
  @State endMinute: number = 0;
  @State platformName: string = '';
  @State note: string = '';
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    try {
      this.games = await GameStore.list(context);
      if (this.params.sessionId.length > 0) {
        const session: PlaySession | null = await SessionStore.get(context, this.params.sessionId);
        if (session !== null) {
          this.gameId = session.gameId;
          this.playedOn = session.playedOn;
          this.hours = Math.floor(session.durationSeconds / 3600);
          this.minutes = Math.floor((session.durationSeconds % 3600) / 60);
          this.platformName = session.platformName === null ? '' : session.platformName;
          this.note = session.note === null ? '' : session.note;
          if (session.startedAt !== null && session.endedAt !== null) {
            const start: Date = new Date(Date.parse(session.startedAt));
            const end: Date = new Date(Date.parse(session.endedAt));
            this.useExact = true;
            this.startHour = start.getHours();
            this.startMinute = start.getMinutes();
            this.endHour = end.getHours();
            this.endMinute = end.getMinutes();
          }
        }
      } else if (this.params.gameId.length > 0) {
        this.gameId = this.params.gameId;
      } else if (this.games.length > 0) {
        this.gameId = this.games[0].id;
      }
      const game: Game | null = this.game();
      if (game !== null && game.platformNames.length > 0 && this.platformName.length === 0) {
        this.platformName = game.platformNames[0];
      }
      this.loaded = true;
    } catch (error) {
      this.error = (error as Error).message;
      this.loaded = true;
    }
  }

  private game(): Game | null {
    for (let i = 0; i < this.games.length; i++) {
      if (this.games[i].id === this.gameId) {
        return this.games[i];
      }
    }
    return null;
  }

  private durationSeconds(): number {
    if (this.useExact) {
      const start: number = this.startHour * 60 + this.startMinute;
      const end: number = this.endHour * 60 + this.endMinute;
      return (end - start) * 60;
    }
    return (this.hours * 60 + this.minutes) * 60;
  }

  private startDate(): Date {
    const date: Date = CivilDate.toLocalDate(this.playedOn);
    return new Date(date.getFullYear(), date.getMonth(), date.getDate(), this.startHour, this.startMinute);
  }

  private endDate(): Date {
    const date: Date = CivilDate.toLocalDate(this.playedOn);
    return new Date(date.getFullYear(), date.getMonth(), date.getDate(), this.endHour, this.endMinute);
  }

  private pickDate(): void {
    DatePickerDialog.show({
      start: new Date(2010, 0, 1),
      end: new Date(2100, 11, 31),
      selected: CivilDate.toLocalDate(this.playedOn),
      onDateAccept: (value: Date) => {
        this.playedOn = CivilDate.fromDate(value);
      }
    });
  }

  private pickTime(isStart: boolean): void {
    const selected: Date = isStart ? this.startDate() : this.endDate();
    TimePickerDialog.show({
      selected: selected,
      useMilitaryTime: true,
      onAccept: (value: TimePickerResult) => {
        if (isStart) {
          this.startHour = value.hour;
          this.startMinute = value.minute;
        } else {
          this.endHour = value.hour;
          this.endMinute = value.minute;
        }
      }
    });
  }

  private async save(): Promise<void> {
    this.error = '';
    if (this.gameId.length === 0) {
      this.error = '请选择游戏';
      return;
    }
    if (this.durationSeconds() <= 0) {
      this.error = this.useExact ? '结束时间必须晚于开始时间' : '时长必须大于 0';
      return;
    }
    const context: common.Context = getContext(this) as common.Context;
    const platform: string = this.platformName.trim();
    const note: string = this.note.trim();
    const startedAt: string | null = this.useExact ? isoOfDate(this.startDate()) : null;
    const endedAt: string | null = this.useExact ? isoOfDate(this.endDate()) : null;

    try {
      if (this.params.sessionId.length === 0) {
        const draft: SessionDraft = emptySessionDraft(this.gameId, this.playedOn);
        draft.startedAt = startedAt;
        draft.endedAt = endedAt;
        draft.durationSeconds = this.durationSeconds();
        draft.platformName = platform.length > 0 ? platform : null;
        draft.note = note.length > 0 ? note : null;
        await SessionStore.create(context, draft);
      } else {
        await SessionStore.update(context, this.params.sessionId, (session: PlaySession) => {
          session.gameId = this.gameId;
          session.playedOn = this.playedOn;
          session.startedAt = startedAt;
          session.endedAt = endedAt;
          session.durationSeconds = this.durationSeconds();
          session.platformName = platform.length > 0 ? platform : null;
          session.note = note.length > 0 ? note : null;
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
            SectionCard({ title: '游戏与日期' }) {
              Column({ space: 12 }) {
                Row() {
                  Text('游戏').fontSize(11).fontColor(TEXT_TERTIARY)
                  Blank()
                  Select(this.games.map((item: Game) => {
                    const option: SelectOption = { value: item.title };
                    return option;
                  }))
                    .selected(this.gameIndex())
                    .value(this.game() === null ? '选择游戏' : (this.game() as Game).title)
                    .font({ size: 12 })
                    .height(32)
                    .backgroundColor(CHIP_BG)
                    .borderRadius(10)
                    .onSelect((index: number) => {
                      this.gameId = this.games[index].id;
                      const game: Game = this.games[index];
                      if (game.platformNames.length > 0) {
                        this.platformName = game.platformNames[0];
                      }
                    })
                }
                .width('100%')

                Row() {
                  Text('游玩日期').fontSize(11).fontColor(TEXT_TERTIARY)
                  Blank()
                  Text(CivilDate.formatFull(this.playedOn))
                    .fontSize(12)
                    .fontColor(TEXT_SECONDARY)
                    .onClick(() => this.pickDate())
                }
                .width('100%')
              }
              .width('100%')
            }

            SectionCard({ title: '时长' }) {
              Column({ space: 12 }) {
                if (!this.useExact) {
                  Row({ space: 14 }) {
                    this.stepper('小时', this.hours, 0, 24, (delta: number) => {
                      this.hours = Math.max(0, Math.min(24, this.hours + delta));
                    })
                    this.stepper('分钟', this.minutes, 0, 55, (delta: number) => {
                      this.minutes = Math.max(0, Math.min(55, this.minutes + delta * 5));
                    })
                  }
                  .width('100%')

                  Row({ space: 8 }) {
                    ForEach([30, 60, 90, 120], (preset: number) => {
                      Button(`${preset} 分`)
                        .fontSize(11)
                        .height(30)
                        .backgroundColor(CHIP_BG)
                        .fontColor(ACCENT)
                        .onClick(() => {
                          this.hours = Math.floor(preset / 60);
                          this.minutes = preset % 60;
                        })
                    }, (preset: number) => preset.toString())
                  }
                  .width('100%')
                }

                Row() {
                  Text('记录精确开始/结束时间').fontSize(11).fontColor(TEXT_TERTIARY)
                  Blank()
                  Toggle({ type: ToggleType.Switch, isOn: this.useExact })
                    .onChange((value: boolean) => {
                      this.useExact = value;
                    })
                }
                .width('100%')

                if (this.useExact) {
                  Row() {
                    Text('开始').fontSize(11).fontColor(TEXT_TERTIARY)
                    Blank()
                    Text(`${this.pad(this.startHour)}:${this.pad(this.startMinute)}`)
                      .fontSize(13)
                      .fontColor(TEXT_PRIMARY)
                      .onClick(() => this.pickTime(true))
                  }
                  .width('100%')
                  Row() {
                    Text('结束').fontSize(11).fontColor(TEXT_TERTIARY)
                    Blank()
                    Text(`${this.pad(this.endHour)}:${this.pad(this.endMinute)}`)
                      .fontSize(13)
                      .fontColor(TEXT_PRIMARY)
                      .onClick(() => this.pickTime(false))
                  }
                  .width('100%')
                }

                Row() {
                  Text('本次时长').fontSize(11).fontColor(TEXT_TERTIARY)
                  Blank()
                  Text(this.durationSeconds() > 0 ? formatPlaytime(this.durationSeconds()) : '无效')
                    .fontSize(12)
                    .fontColor(this.durationSeconds() > 0 ? TEXT_SECONDARY : DANGER_TEXT)
                }
                .width('100%')
              }
              .width('100%')
            }

            SectionCard({ title: '可选信息' }) {
              Column({ space: 12 }) {
                Row() {
                  Text('平台').fontSize(11).fontColor(TEXT_TERTIARY)
                  Blank()
                }
                .width('100%')
                TextInput({ text: this.platformName, placeholder: 'Steam' })
                  .height(38)
                  .fontSize(12)
                  .fontColor(TEXT_PRIMARY)
                  .placeholderColor(TEXT_TERTIARY)
                  .backgroundColor(CHIP_BG)
                  .borderRadius(10)
                  .onChange((value: string) => {
                    this.platformName = value;
                  })

                TextArea({ text: this.note, placeholder: '这次游玩做了什么？' })
                  .height(90)
                  .fontSize(12)
                  .fontColor(TEXT_PRIMARY)
                  .placeholderColor(TEXT_TERTIARY)
                  .backgroundColor(CHIP_BG)
                  .onChange((value: string) => {
                    this.note = value;
                  })
              }
              .width('100%')
            }

            if (this.error.length > 0) {
              Text(this.error)
                .fontSize(11)
                .fontColor(DANGER_TEXT)
            }

            Button(this.params.sessionId.length === 0 ? '保存' : '更新')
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
    .titleBar(immersiveTitleBar(this.params.sessionId.length === 0 ? '记录游玩' : '编辑会话'))
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .backgroundColor(PAGE_BG)
  }

  private gameIndex(): number {
    for (let i = 0; i < this.games.length; i++) {
      if (this.games[i].id === this.gameId) {
        return i;
      }
    }
    return 0;
  }

  private pad(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  @Builder
  stepper(label: string, value: number, min: number, max: number, step: (delta: number) => void) {
    Column({ space: 6 }) {
      Text(label)
        .fontSize(11)
        .fontColor(TEXT_SECONDARY)
      Row({ space: 8 }) {
        Button() {
          SymbolGlyph($r('sys.symbol.minus'))
            .fontSize(16)
            .fontColor([ACCENT])
        }
        .width(36)
        .height(36)
        .type(ButtonType.Circle)
        .backgroundColor(ACCENT_SOFT_BG)
        .border({ width: 0.5, color: ACCENT_SOFT_BORDER })
        .onClick(() => step(-1))

        Text(`${value}`)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_PRIMARY)
          .width(46)
          .height(36)
          .textAlign(TextAlign.Center)
          .backgroundColor(CARD_BG)
          .borderRadius(10)

        Button() {
          SymbolGlyph($r('sys.symbol.plus'))
            .fontSize(16)
            .fontColor([ACCENT])
        }
        .width(36)
        .height(36)
        .type(ButtonType.Circle)
        .backgroundColor(ACCENT_SOFT_BG)
        .border({ width: 0.5, color: ACCENT_SOFT_BORDER })
        .onClick(() => step(1))
      }
    }
    .alignItems(HorizontalAlign.Start)
  }
}
