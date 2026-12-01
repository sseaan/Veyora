import { common } from '@kit.AbilityKit';
import { Game } from '../domain/Models';
import { GameStore } from '../data/GameStore';
import { SessionStore, SessionDraft, emptySessionDraft } from '../data/SessionStore';
import { CivilDate } from '../domain/CivilDate';
import { isoOfDate, formatPlaytime } from '../domain/Time';
import {
  ACCENT, ACCENT_SOFT_BG, ACCENT_SOFT_BORDER, CARD_BG, CHIP_BG, DANGER_TEXT, SHEET_CARD_BG, TEXT_PRIMARY,
  TEXT_SECONDARY, TEXT_TERTIARY
} from '../common/Theme';
import { SyncService } from '../services/sync/SyncService';

/**
 * Bottom-sheet card for recording a play session. Opened from the timeline's
 * create action and from a game's detail page; editing an existing session still
 * uses the full page so history stays one tap away.
 */
@Component
export struct SessionCreateSheet {
  @Prop @Watch('onInitialGameChanged') initialGameId: string = '';
  onSaved: () => void = () => {};
  onClose: () => void = () => {};
  onAddGame: () => void = () => {};

  @State games: Game[] = [];
  @State loaded: boolean = false;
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
  @State saving: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  onInitialGameChanged(): void {
    if (this.initialGameId.length === 0) {
      return;
    }
    this.gameId = this.initialGameId;
    const game: Game | null = this.game();
    if (game !== null && game.platformNames.length > 0) {
      this.platformName = game.platformNames[0];
    }
  }

  private async load(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    try {
      this.games = await GameStore.list(context);
      if (this.initialGameId.length > 0) {
        this.gameId = this.initialGameId;
      } else if (this.games.length > 0) {
        this.gameId = this.games[0].id;
      }
      const game: Game | null = this.game();
      if (game !== null && game.platformNames.length > 0) {
        this.platformName = game.platformNames[0];
      }
    } catch (error) {
      this.error = (error as Error).message;
    } finally {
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
    TimePickerDialog.show({
      selected: isStart ? this.startDate() : this.endDate(),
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
    if (this.saving) {
      return;
    }
    this.error = '';
    if (this.gameId.length === 0) {
      this.error = '先选择一个游戏';
      return;
    }
    if (this.durationSeconds() <= 0) {
      this.error = this.useExact ? '结束时间必须晚于开始时间' : '时长必须大于 0';
      return;
    }
    this.saving = true;
    const context: common.Context = getContext(this) as common.Context;
    const platform: string = this.platformName.trim();
    const note: string = this.note.trim();
    try {
      const draft: SessionDraft = emptySessionDraft(this.gameId, this.playedOn);
      draft.durationSeconds = this.durationSeconds();
      draft.startedAt = this.useExact ? isoOfDate(this.startDate()) : null;
      draft.endedAt = this.useExact ? isoOfDate(this.endDate()) : null;
      draft.platformName = platform.length > 0 ? platform : null;
      draft.note = note.length > 0 ? note : null;
      await SessionStore.create(context, draft);
      SyncService.requestSync(context);
      SyncService.bumpLibrary();
      this.onSaved();
    } catch (error) {
      this.error = (error as Error).message;
    } finally {
      this.saving = false;
    }
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        Row() {
          Column()
            .width(38)
            .height(4)
            .borderRadius(2)
            .backgroundColor(TEXT_TERTIARY)
            .opacity(0.35)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)

        Row({ space: 12 }) {
          Column({ space: 3 }) {
            Text('记录游玩')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(TEXT_PRIMARY)
            Text(this.game() === null ? '选择一个游戏' : (this.game() as Game).title)
              .fontSize(11)
              .fontColor(TEXT_SECONDARY)
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Button() {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(17)
              .fontColor([TEXT_SECONDARY])
          }
          .width(36)
          .height(36)
          .type(ButtonType.Circle)
          .backgroundColor(SHEET_CARD_BG)
          .onClick(() => this.onClose())
        }
        .width('100%')

        if (this.loaded && this.games.length === 0) {
          Column({ space: 12 }) {
            Text('还没有游戏')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(TEXT_PRIMARY)
            Text('先添加一个游戏，再来记录这次游玩。')
              .fontSize(12)
              .fontColor(TEXT_SECONDARY)
            Button('去添加游戏')
              .height(36)
              .fontSize(13)
              .backgroundColor(ACCENT)
              .fontColor('#FFFFFF')
              .borderRadius(18)
              .onClick(() => this.onAddGame())
          }
          .width('100%')
          .padding(18)
          .backgroundColor(SHEET_CARD_BG)
          .borderRadius(20)
          .alignItems(HorizontalAlign.Center)
        } else {
          this.contextCard()
          this.durationCard()
          this.optionalCard()
        }

        if (this.error.length > 0) {
          Text(this.error)
            .fontSize(11)
            .fontColor(DANGER_TEXT)
            .width('100%')
        }

        if (this.games.length > 0) {
          Button(this.saving ? '保存中…' : '保存记录')
            .width('100%')
            .height(46)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(ACCENT)
            .fontColor('#FFFFFF')
            .borderRadius(23)
            .enabled(!this.saving)
            .onClick(() => this.save())
          Text('手动记录：不会生成 Steam 历史会话，导入时长仍单独统计。')
            .fontSize(9)
            .fontColor(TEXT_TERTIARY)
            .width('100%')
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 6, bottom: 28 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .scrollBar(BarState.Off)
  }

  @Builder
  contextCard() {
    Column({ space: 12 }) {
      Row() {
        Text('游戏')
          .fontSize(11)
          .fontColor(TEXT_SECONDARY)
        Blank()
        Select(this.games.map((item: Game) => {
          const option: SelectOption = { value: item.title };
          return option;
        }))
          .selected(this.gameIndex())
          .value(this.game() === null ? '选择游戏' : (this.game() as Game).title)
          .font({ size: 12 })
          .fontColor(TEXT_PRIMARY)
          .selectedOptionFontColor(ACCENT)
          .optionFontColor(TEXT_PRIMARY)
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
        Text('游玩日期')
          .fontSize(11)
          .fontColor(TEXT_SECONDARY)
        Blank()
        Text(CivilDate.formatFull(this.playedOn))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_PRIMARY)
          .backgroundColor(CHIP_BG)
          .borderRadius(9)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .onClick(() => this.pickDate())
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(SHEET_CARD_BG)
    .borderRadius(20)
  }

  @Builder
  durationCard() {
    Column({ space: 12 }) {
      Text('本次时长')
        .fontSize(11)
        .fontColor(TEXT_SECONDARY)
        .width('100%')

      if (!this.useExact) {
        Row({ space: 14 }) {
          this.stepper('小时', this.hours, (delta: number) => {
            this.hours = Math.max(0, Math.min(24, this.hours + delta));
          })
          this.stepper('分钟', this.minutes, (delta: number) => {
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
              .borderRadius(15)
              .onClick(() => {
                this.hours = Math.floor(preset / 60);
                this.minutes = preset % 60;
              })
          }, (preset: number) => preset.toString())
          Blank()
          Text(formatPlaytime(this.durationSeconds() > 0 ? this.durationSeconds() : 0))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(TEXT_SECONDARY)
        }
        .width('100%')
      }

      Row() {
        Text('记录精确开始/结束时间')
          .fontSize(11)
          .fontColor(TEXT_SECONDARY)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.useExact })
          .onChange((value: boolean) => {
            this.useExact = value;
          })
      }
      .width('100%')

      if (this.useExact) {
        Row({ space: 8 }) {
          this.timeChip('开始', this.startHour, this.startMinute, true)
          this.timeChip('结束', this.endHour, this.endMinute, false)
          Blank()
        }
        .width('100%')
      }

      Row() {
        Text('合计')
          .fontSize(10)
          .fontColor(TEXT_TERTIARY)
        Blank()
        Text(this.durationSeconds() > 0 ? formatPlaytime(this.durationSeconds()) : '无效时长')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.durationSeconds() > 0 ? TEXT_SECONDARY : DANGER_TEXT)
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(SHEET_CARD_BG)
    .borderRadius(20)
  }

  @Builder
  stepper(label: string, value: number, onChange: (delta: number) => void) {
    Column({ space: 6 }) {
      Text(label)
        .fontSize(10)
        .fontColor(TEXT_TERTIARY)
      Row({ space: 8 }) {
        Button() {
          SymbolGlyph($r('sys.symbol.minus'))
            .fontSize(15)
            .fontColor([ACCENT])
        }
        .width(34)
        .height(34)
        .type(ButtonType.Circle)
        .backgroundColor(ACCENT_SOFT_BG)
        .border({ width: 0.5, color: ACCENT_SOFT_BORDER })
        .onClick(() => onChange(-1))

        Text(`${value}`)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_PRIMARY)
          .width(44)
          .height(34)
          .textAlign(TextAlign.Center)
          .backgroundColor(CARD_BG)
          .borderRadius(10)

        Button() {
          SymbolGlyph($r('sys.symbol.plus'))
            .fontSize(15)
            .fontColor([ACCENT])
        }
        .width(34)
        .height(34)
        .type(ButtonType.Circle)
        .backgroundColor(ACCENT_SOFT_BG)
        .border({ width: 0.5, color: ACCENT_SOFT_BORDER })
        .onClick(() => onChange(1))
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  timeChip(label: string, hour: number, minute: number, isStart: boolean) {
    Row({ space: 5 }) {
      Text(label)
        .fontSize(10)
        .fontColor(TEXT_TERTIARY)
      Text(`${this.pad(hour)}:${this.pad(minute)}`)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(TEXT_PRIMARY)
    }
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .backgroundColor(CHIP_BG)
    .borderRadius(9)
    .onClick(() => this.pickTime(isStart))
  }

  @Builder
  optionalCard() {
    Column({ space: 10 }) {
      Text('可选信息')
        .fontSize(11)
        .fontColor(TEXT_SECONDARY)
        .width('100%')
      TextInput({ text: this.platformName, placeholder: '平台，例如 Steam' })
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
        .height(84)
        .fontSize(12)
        .fontColor(TEXT_PRIMARY)
        .placeholderColor(TEXT_TERTIARY)
        .backgroundColor(CHIP_BG)
        .borderRadius(10)
        .onChange((value: string) => {
          this.note = value;
        })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(SHEET_CARD_BG)
    .borderRadius(20)
  }
}
