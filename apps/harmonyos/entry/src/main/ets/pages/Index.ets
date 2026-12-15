@Entry
@Component
struct Index {
  build() {
    Column({ space: 16 }) {
      Image($r('app.media.app_icon')).width(80).height(80)
      Text($r('app.string.app_name')).fontSize(32).fontWeight(FontWeight.Medium)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
