import { http } from '@kit.NetworkKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { Translation } from '../DictateSession';

interface TranslationRequest {
  text: string;
  output_language: string;
}

interface TranslationResponse {
  text: string;
}

@Entry
@Component
struct Translate {
  @StorageLink('translations') rows: Translation[] = [];
  @StorageLink('dictationState') phase: string = 'idle';
  @State editing: string = '';
  @State source: string = '';
  @State busy: boolean = false;
  @State notice: string = '';

  private locked(): boolean {
    return this.busy || ['connecting', 'recording', 'finishing'].includes(this.phase);
  }

  private async retry(row: Translation): Promise<void> {
    if (this.locked() || !this.source.trim()) { return; }
    this.busy = true;
    this.notice = '';
    const request = http.createHttp();
    try {
      const body: TranslationRequest = { text: this.source.trim(), output_language: row.language };
      const response = await request.request('http://127.0.0.1:8765/v1/translate', {
        method: http.RequestMethod.POST, header: { 'Content-Type': 'application/json' },
        extraData: JSON.stringify(body), usingProxy: false, readTimeout: 180000,
        expectDataType: http.HttpDataType.STRING
      });
      if (response.responseCode !== 200) { throw new Error('Translation failed: HTTP ' + response.responseCode); }
      const result = JSON.parse(response.result as string) as TranslationResponse;
      if (!result.text.trim()) { throw new Error('No translation returned.'); }
      const updated: Translation = { id: row.id, language: row.language, source: body.text, text: result.text };
      this.rows = this.rows.map((item: Translation) => item.id === row.id ? updated : item);
      this.editing = '';
    } catch (error) {
      this.notice = String(error);
    } finally {
      request.destroy();
      this.busy = false;
    }
  }

  build() {
    Column({ space: 16 }) {
      Row() {
        Text('Translate').fontSize(24).fontWeight(FontWeight.Bold)
        Blank()
        Button('Clear').enabled(!this.locked()).onClick(() => {
          this.rows = []; this.editing = ''; this.notice = '';
        })
      }.width('100%')
      if (this.notice) { Text(this.notice).fontColor('#B45309') }
      if (!this.rows.length) { Text('Use Translate from your editor to see translations here.') }
      List({ space: 16 }) {
        ForEach(this.rows.slice().reverse(), (row: Translation) => {
          ListItem() {
            Column({ space: 10 }) {
              Row({ space: 16 }) {
                if (this.editing === row.id) {
                  TextArea({ text: this.source }).layoutWeight(1).enabled(!this.locked())
                    .onChange((value: string) => { this.source = value; })
                } else {
                  Text(row.source).layoutWeight(1).copyOption(CopyOptions.LocalDevice)
                }
                Text(row.text || 'Translation failed').layoutWeight(1).copyOption(CopyOptions.LocalDevice)
              }.width('100%')
              Row({ space: 8 }) {
                Text(row.language).fontSize(13)
                Blank()
                if (this.editing === row.id) {
                  Button('Cancel').enabled(!this.busy).onClick(() => { this.editing = ''; })
                  Button(this.busy ? 'Translating…' : 'Translate again')
                    .enabled(!this.locked() && this.source.trim().length > 0)
                    .onClick(() => { void this.retry(row); })
                } else {
                  Button('Edit source').enabled(!this.locked() && !this.editing)
                    .onClick(() => { this.source = row.source; this.editing = row.id; })
                  Button('Copy').enabled(row.text.length > 0).onClick(() => {
                    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, row.text);
                    const property = data.getProperty();
                    property.shareOption = pasteboard.ShareOption.LOCALDEVICE;
                    data.setProperty(property);
                    pasteboard.getSystemPasteboard().setData(data)
                      .catch((error: Error) => { this.notice = String(error); });
                  })
                }
              }.width('100%')
              Divider()
            }.width('100%')
          }
        }, (row: Translation) => JSON.stringify(row))
      }.layoutWeight(1).width('100%')
    }.padding(24).width('100%').height('100%')
  }
}
