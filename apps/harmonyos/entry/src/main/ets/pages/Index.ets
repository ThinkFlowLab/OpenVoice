import { HostRuntimePanel } from '../HostRuntimePanel';
import { common } from '@kit.AbilityKit';
import { requestMicrophonePermission } from '../MicrophonePermission';
import { SETTINGS_TAB_INDEX } from '../ConfigurationTabs';
import {
  DEFAULT_TARGET_LANGUAGE,
  TRANSLATION_OPTIONS,
  findTargetLanguageIndex,
  getTargetLanguageLabel,
  saveTargetLanguage
} from '../TranslationPreferences';

@Entry
@Component
struct Index {
  @StorageLink('microphonePermissionStatus') private microphoneStatus: string = 'unknown';
  @StorageLink('microphonePermissionError') private microphoneError: string = '';

  @StorageLink('clientTab') tab: number = SETTINGS_TAB_INDEX;
  @StorageProp('targetLanguage') @Watch('syncSelection') target: string = DEFAULT_TARGET_LANGUAGE;
  @StorageLink('translationNotice') notice: string = '';
  @State selectedIndex: number = findTargetLanguageIndex(DEFAULT_TARGET_LANGUAGE);
  @State selectedLabel: ResourceStr = getTargetLanguageLabel(DEFAULT_TARGET_LANGUAGE);

  aboutToAppear(): void {
    this.syncSelection();
  }

  private syncSelection(): void {
    this.selectedIndex = findTargetLanguageIndex(this.target);
    this.selectedLabel = getTargetLanguageLabel(this.target);
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private selectLanguage(index: number): void {
    this.notice = saveTargetLanguage(this.context(), index);
    this.syncSelection();
  }

  private microphoneStatusLabel(): string {
    switch (this.microphoneStatus) {
      case 'granted': return 'Allowed';
      case 'denied':
      case 'not-granted': return 'Not allowed';
      case 'query-failed': return "Couldn't check microphone access";
      case 'request-failed': return "Couldn't request microphone access";
      case 'requesting': return 'Requesting microphone access';
      default: return 'Not checked';
    }
  }

  @Builder private unavailable(title: string, detail: string) {
    Column({ space: 14 }) {
      Text(title).fontSize(22).fontWeight(FontWeight.Medium)
      Text(detail).fontSize(14)
      Text('Not available in this release.').fontSize(13).fontColor('#667085')
    }.padding(32).width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder private section(title: string, detail: string) {
    Column({ space: 8 }) {
      Text(title).fontSize(18).fontWeight(FontWeight.Medium)
      Text(detail).fontSize(14)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder private modelTab() {
    Column({ space: 16 }) {
      this.section('Model', 'Local CPU models')
      HostRuntimePanel()
      Text('Speech · Qwen3-ASR-1.7B').fontSize(16)
      Text('Text · Qwen3-4B-Instruct-2507').fontSize(16)
      Text('Download, removal and provider configuration are not available yet.').fontSize(13)
    }.padding(24).width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder private translationSettings() {
    Column({ space: 8 }) {
      Text('Translation').fontSize(18).fontWeight(FontWeight.Medium)
      Text('Detect the source language automatically and translate into:')
        .fontSize(14)
      Select(TRANSLATION_OPTIONS)
        .selected($$this.selectedIndex)
        .value($$this.selectedLabel)
        .onSelect((index: number) => { this.selectLanguage(index); })
      Text('Saved for the next translation session. Live translation is not connected in this release yet.')
        .fontSize(12)
        .fontColor('#667085')
      if (this.notice.length > 0) {
        Text(this.notice)
          .fontSize(13)
          .fontColor('#B42318')
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
  @Builder private settings() {
    Scroll() {
      Column({ space: 24 }) {
        this.section('Hotkeys', 'Global hotkeys are not available yet.')
        this.section('Transcribe', 'Speech transcription is not available yet.')
        this.section('Agent', 'Agent conversation is not available yet.')
        this.translationSettings()
        this.section('Pause Detection', 'Pause and silence controls are not available yet.')
        Divider()
        this.section('Permissions', 'Microphone access is managed here. Input injection is not integrated yet.')
        Text('Microphone access: ' + this.microphoneStatusLabel()).fontSize(14)
        Button('Enable microphone').enabled(this.microphoneStatus !== 'requesting' &&
          this.microphoneStatus !== 'granted').onClick(() => {
          void requestMicrophonePermission(this.getUIContext().getHostContext() as common.UIAbilityContext);
        })
        if (this.microphoneError.length > 0) {
          Text(this.microphoneError).fontSize(13)
        }
        Text('Input injection pastes transcribed or translated text into the active app. OpenVoice does not capture or record your screen.').fontSize(13)
        this.section('Language', 'Application language selection is not available yet.')
      }.padding(24).width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%')
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Image($r('app.media.app_icon')).width(30).height(30)
        Text($r('app.string.app_name')).fontSize(24).fontWeight(FontWeight.Bold)
      }.width('100%').padding({ left: 24, right: 24, top: 20 })

      Row({ space: 12 }) {
        Button('Transcribe').enabled(false)
        Button('Translate').enabled(false)
        Button('Agent').enabled(false)
      }.width('100%').padding({ left: 24, right: 24 })

      Tabs({ barPosition: BarPosition.Start, index: this.tab }) {
        TabContent() { this.unavailable('Vocabulary', 'Personal words, aliases and shortcuts will appear here. No vocabulary is stored yet.') }
          .tabBar('Vocabulary')
        TabContent() { this.unavailable('History', 'Dictation history is not stored. This page will hold optional local history.') }
          .tabBar('History')
        TabContent() { this.unavailable('Notes & Tools', 'Notes folders and tools are not connected in this release.') }
          .tabBar('Notes & Tools')
        TabContent() { this.modelTab() }.tabBar('Model')
        TabContent() { this.settings() }.tabBar('Settings')
      }.barMode(BarMode.Fixed).layoutWeight(1).onChange((index: number) => { this.tab = index; })
    }.width('100%').height('100%')
  }
}
