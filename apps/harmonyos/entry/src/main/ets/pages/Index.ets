@Entry
@Component
struct Index {
  build() {
    Column({ space: 10 }) {
      Text('Veyora')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
      Text('本地优先的游戏记录')
        .fontSize(13)
        .fontColor('#666666')
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
