import { DEFAULT_INSERT_MODE, saveInsertMode } from '../InsertionPreferences';
import { openAgent } from '../entryability/AgentAbility';
import { openTranslate } from '../entryability/TranslateAbility';
import { VoiceMode, cancelDictation, requestDictation } from '../DictateSession';
import { requestTextInjectionAuthorization } from '../TextInsertion';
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
  @StorageLink('dictationState') private phase: string = 'idle';
  @StorageLink('voiceMode') private voiceMode: string = 'transcribe';
  @StorageLink('inputInjectionStatus') private injection: string = 'not-granted';
  @StorageLink('insertionNotice') private insertionNotice: string = '';
  @StorageLink('insertMode') private insertMode: string = DEFAULT_INSERT_MODE;
  @StorageLink('clientNotice') private clientNotice: string = '';
  @StorageLink('hostMessage') private hostMessage: string = 'Preparing the local Host?';
  @StorageLink('hotkeyStatus') private hotkeyStatus: string = 'Registering shortcuts?';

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

  private async startMode(mode: VoiceMode): Promise<void> {
    try {
      if (this.phase !== 'recording' && this.phase !== 'connecting') await this.context().hideAbility();
      await requestDictation(this.context(), mode);
    } catch (error) {
      this.clientNotice = (error as Error).message;
    }
  }

  private inputAuthorization(): void {
    try {
      const result = requestTextInjectionAuthorization();
      if (result !== 0) this.clientNotice = 'Input authorization returned ' + result.toString() + '.';
    } catch (error) {
      this.clientNotice = (error as Error).message;
    }
  }

  @Builder private modeButton(mode: VoiceMode, label: string) {
    Button(this.voiceMode !== mode ? label : this.phase === 'recording' ? 'Stop ' + label :
      this.phase === 'draft' ? 'Insert ' + label : label)
      .enabled(this.phase !== 'finishing' && (
        (this.phase !== 'recording' && this.phase !== 'draft' && this.phase !== 'connecting') || this.voiceMode === mode))
      .onClick(() => { void this.startMode(mode); })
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
      Text('Saved for the next translation session.')
        .fontSize(12)
        .fontColor('#667085')
      Button('Translate Window').onClick(() => {
        void openTranslate(this.context()).catch((error: Error) => { this.clientNotice = error.message; });
      })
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
  @Builder private insertionSettings() {
    Column({ space: 8 }) {
      Row({ space: 12 }) {
        Toggle({ type: ToggleType.Switch, isOn: this.insertMode === 'afterConfirm' })
          .onChange((on: boolean) => {
            this.insertionNotice = saveInsertMode(this.context(), on ? 'afterConfirm' : 'asYouSpeak');
          })
        Text('Confirm before inserting transcriptions and translations')
      }
      if (this.insertionNotice.length) {
        Text(this.insertionNotice).fontSize(13).fontColor('#B42318').width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder private settings() {
    Scroll() {
      Column({ space: 24 }) {
        this.section('Hotkeys', this.hotkeyStatus)
        this.section('Transcribe', 'Speech is captured and processed by the local Host.')
        this.insertionSettings()
        this.section('Agent', 'Ask by voice. Answers stay in the conversation until you clear it or quit.')
        Button('Agent Window').onClick(() => {
          void openAgent(this.context()).catch((error: Error) => { this.clientNotice = error.message; });
        })
        this.translationSettings()
        this.section('Pause Detection', 'Pause and silence controls are not available yet.')
        Divider()
        this.section('Permissions', 'Microphone access is managed here. Input injection sends Ctrl+V and replaces the clipboard.')
        Text('Microphone access: ' + this.microphoneStatusLabel()).fontSize(14)
        Button('Enable microphone').enabled(this.microphoneStatus !== 'requesting' &&
          this.microphoneStatus !== 'granted').onClick(() => {
          void requestMicrophonePermission(this.getUIContext().getHostContext() as common.UIAbilityContext);
        })
        if (this.microphoneError.length > 0) {
          Text(this.microphoneError).fontSize(13)
        }
        Text('Input injection pastes transcribed or translated text into the active app. OpenVoice does not capture or record your screen.').fontSize(13)
        Text('Input injection: ' + this.injection).fontSize(13)
        Button('Authorize input injection')
          .enabled(this.injection !== 'granted' && this.injection !== 'requesting')
          .onClick(() => { this.inputAuthorization(); })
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
        this.modeButton('transcribe', 'Transcribe')
        this.modeButton('translate', 'Translate')
        this.modeButton('agent', 'Agent')
        if (this.phase === 'recording' || this.phase === 'connecting' || this.phase === 'finishing' || this.phase === 'draft') {
          Button('Cancel').onClick(() => { void cancelDictation(); })
        }
      }.width('100%').padding({ left: 24, right: 24 })

      Text(this.hostMessage + ' ? ' + this.phase).fontSize(13).width('100%').padding({ left: 24, right: 24 })
      if (this.clientNotice.length) {
        Text(this.clientNotice).fontSize(13).fontColor('#B42318').width('100%').padding({ left: 24, right: 24 })
      }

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
