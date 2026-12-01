import { ACCENT, TEXT_TERTIARY } from '../common/Theme';

/** Bottom tab item: filled system symbol + label, brand color when active. */
@Component
export struct MainTabIcon {
  @Prop title: ResourceStr = '';
  @Prop icon: Resource = $r('sys.symbol.clock');
  @Prop active: boolean = false;

  build() {
    Column() {
      Row() {
        Blank().width(3)
        SymbolGlyph(this.icon)
          .fontSize(22)
          .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          .fontColor([this.active ? ACCENT : $r('sys.color.font_secondary')])
      }
      .width(28)
      .height(26)
      .justifyContent(FlexAlign.Start)
      .alignItems(VerticalAlign.Center)

      Text(this.title)
        .fontSize(10)
        .fontColor(this.active ? ACCENT : $r('sys.color.font_secondary'))
        .maxLines(1)
    }
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .height('100%')
    .padding({ top: 6, bottom: 4 })
  }
}
