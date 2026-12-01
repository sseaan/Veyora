import { GAME_STATUSES, statusLabel } from '../domain/Models';
import { formatPlaytime } from '../domain/Time';
import { CARD_BG, TEXT_PRIMARY, TEXT_TERTIARY, cardShadow } from '../common/Theme';

@Component
export struct DetailStatCell {
  @Prop icon: Resource = $r('sys.symbol.clock');
  @Prop label: string = '';
  @Prop value: string = '';

  build() {
    Column({ space: 5 }) {
      SymbolGlyph(this.icon)
        .fontSize(16)
        .fontColor([TEXT_TERTIARY])
      Text(this.label)
        .fontSize(9)
        .fontColor(TEXT_TERTIARY)
        .maxLines(1)
      Text(this.value)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(TEXT_PRIMARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }
}

/**
 * Stat strip under the hero. It is a component rather than a @Builder so @Prop
 * updates when the page reloads after a session is recorded; builder value
 * parameters do not always refresh.
 */
@Component
export struct DetailHeaderStats {
  @Prop totalSeconds: number = 0;
  @Prop lastPlayed: string = '—';
  @Prop status: string = 'backlog';
  @Prop ratingText: string = '未评分';
  onChangeStatus: (status: string) => void = () => {};

  build() {
    Row() {
      DetailStatCell({
        icon: $r('sys.symbol.clock'),
        label: '累计时长',
        value: formatPlaytime(this.totalSeconds)
      })
      DetailStatCell({
        icon: $r('sys.symbol.calendar'),
        label: '最近游玩',
        value: this.lastPlayed
      })

      Column({ space: 5 }) {
        SymbolGlyph($r('sys.symbol.checkmark_circle'))
          .fontSize(16)
          .fontColor([TEXT_TERTIARY])
        Text('状态')
          .fontSize(9)
          .fontColor(TEXT_TERTIARY)
          .maxLines(1)
        Row({ space: 2 }) {
          Text(statusLabel(this.status))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(TEXT_PRIMARY)
            .maxLines(1)
          SymbolGlyph($r('sys.symbol.chevron_down'))
            .fontSize(9)
            .fontColor([TEXT_TERTIARY])
        }
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .bindMenu(this.statusMenu())

      DetailStatCell({
        icon: $r('sys.symbol.star'),
        label: '评分',
        value: this.ratingText
      })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 14, bottom: 14 })
    .backgroundColor(CARD_BG)
    .borderRadius(18)
    .shadow(cardShadow())
  }

  private statusMenu(): MenuElement[] {
    const items: MenuElement[] = [];
    for (let i = 0; i < GAME_STATUSES.length; i++) {
      const status: string = GAME_STATUSES[i];
      const item: MenuElement = {
        value: statusLabel(status),
        action: () => {
          this.onChangeStatus(status);
        }
      };
      items.push(item);
    }
    return items;
  }
}
