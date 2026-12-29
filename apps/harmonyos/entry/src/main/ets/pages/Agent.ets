import { Answer, clearConversation, stopDictation } from '../DictateSession';

@Entry
@Component
struct Agent {
  @StorageLink('answers') rows: Answer[] = [];
  @StorageLink('question') question: string = '';
  @StorageLink('answerPreview') preview: string = '';
  @StorageLink('dictationPartial') partial: string = '';
  @StorageLink('dictationState') phase: string = 'idle';
  @StorageLink('voiceMode') mode: string = 'transcribe';
  @StorageLink('dictationError') error: string = '';
  @StorageLink('resetPending') resetting: boolean = false;

  @Builder private exchange(question: string, answer: string) {
    Column({ space: 12 }) {
      Text(question).alignSelf(ItemAlign.End).fontColor('#FFFFFF').backgroundColor('#465394')
        .padding(12).borderRadius(15).constraintSize({ maxWidth: '88%' })
      Text(answer).fontSize(16).lineHeight(24).copyOption(CopyOptions.LocalDevice)
        .alignSelf(ItemAlign.Start)
    }.width('100%')
  }

  build() {
    Column({ space: 18 }) {
      Row({ space: 8 }) {
        Text('Agent').fontSize(24).fontWeight(FontWeight.Bold)
        Blank()
        if (this.mode === 'agent' && this.phase === 'recording') {
          Button('Stop').onClick(() => { void stopDictation(); })
        }
        Button('Clear').enabled(!this.resetting && this.phase !== 'connecting' && this.phase !== 'finishing')
          .onClick(() => { clearConversation(); })
      }.width('100%')
      if (this.mode === 'agent' && this.error && this.phase !== 'idle') {
        Text(this.error).fontColor('#B45309')
      }
      List({ space: 24 }) {
        if (this.mode === 'agent' && (this.phase === 'recording' || this.phase === 'finishing' ||
          this.phase === 'connecting')) {
          ListItem() {
            this.exchange(this.question || this.partial || (this.phase === 'recording' ? 'Listening…' : 'Processing…'),
              this.preview || (this.question ? 'Thinking…' : ''))
          }
        }
        ForEach(this.rows.slice().reverse(), (row: Answer) => {
          ListItem() {
            this.exchange(row.question, row.answer || 'No answer returned.')
          }
        }, (row: Answer) => row.id)
      }.layoutWeight(1).width('100%')
      Text('Use Agent from the tray to ask or stop · Latest answers first').fontSize(13)
    }.padding(24).height('100%').width('100%')
  }
}
