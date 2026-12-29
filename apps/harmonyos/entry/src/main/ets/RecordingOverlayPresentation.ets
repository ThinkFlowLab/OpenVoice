import { getRecordingOverlayControls, getRecordingOverlayStatusColor, invokeRecordingOverlayAction, RecordingOverlayAction,
  RecordingOverlayActions, RecordingOverlayControls, RecordingOverlayStatus } from './RecordingOverlayModel';

@Component
export struct RecordingOverlayPresentation {
  @Prop status: RecordingOverlayStatus = 'listening';
  @Prop modeTitle: string = '';
  @Prop shortcut: string = '';
  @Prop statusText: string = '';
  @Prop contentText: string = '';
  @Prop actions: RecordingOverlayActions = {};
  onHeightChange: (height: number) => void = (_height: number): void => {};

  private run(action: RecordingOverlayAction): void {
    invokeRecordingOverlayAction(action, this.actions);
  }

  private controls(): RecordingOverlayControls {
    return getRecordingOverlayControls(this.status, this.actions);
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Image($r('app.media.app_icon')).width(24).height(24)
          Text(this.modeTitle).fontSize(16).fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF').layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.controls().stop) {
            Button('Stop').fontSize(13).onClick(() => { this.run('stop'); })
          } else if (this.status !== 'preview' && this.shortcut.length > 0) {
            Text(this.shortcut).fontSize(12).fontColor('#D7DCEC')
          }
        }.width('100%')
        Text(this.statusText).fontSize(13)
          .fontColor(getRecordingOverlayStatusColor(this.status)).width('100%')
        if (this.status === 'preview') {
          Scroll() {
            Text(this.contentText).fontSize(15).fontColor('#FFFFFF').width('100%')
          }.width('100%').constraintSize({ maxHeight: 160 })
          Row({ space: 10 }) {
            if (this.controls().cancel) {
              Button('Discard').layoutWeight(1).fontSize(13).onClick(() => { this.run('cancel'); })
            }
            if (this.controls().confirm) {
              Button('Insert').layoutWeight(1).fontSize(13).onClick(() => { this.run('confirm'); })
            }
          }.width('100%')
        } else {
          Text(this.contentText).fontSize(15).fontColor('#FFFFFF')
            .maxLines(this.status === 'result' || this.status === 'error' ? 4 : 6)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        }
      }.alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Center)
        .width('100%').padding(18)
        .onSizeChange((_oldSize, size) => {
          this.onHeightChange(Math.ceil(this.getUIContext().vp2px(size.height as number)));
        })
    }.width('100%').height('100%').scrollBar(BarState.Off)
      .backgroundColor('#303754').borderRadius(24)
  }
}