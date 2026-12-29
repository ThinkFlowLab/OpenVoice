import { initializeInsertMode } from '../InsertionPreferences';
import { openAgent } from './AgentAbility';
import { openTranslate } from './TranslateAbility';
import { audioCapture } from '../AudioCapture';
import { VoiceMode, initializeDictation, requestDictation, setDictationStateListener, shutdownDictation } from '../DictateSession';
import { ModeHotkeys } from '../Hotkeys';
import { waitForOverlayWindow } from '../OverlayState';
import { refreshTextInjectionAuthorization } from '../TextInsertion';
import { hostRuntime } from '../HostRuntime';
import { MODEL_TAB_INDEX, SETTINGS_TAB_INDEX } from '../ConfigurationTabs';
import { refreshMicrophonePermission } from '../MicrophonePermission';
import { contextConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describeTrayError, trayState } from '../TrayState';
import { initializeTargetLanguage } from '../TranslationPreferences';

export default class EntryAbility extends UIAbility {
  private readonly hotkeys = new ModeHotkeys();
  private destroyed: boolean = false;

  onCreate(): void {
    AppStorage.setOrCreate('insertionNotice', initializeInsertMode(this.context));
    initializeDictation();
    setDictationStateListener(() => trayState.refresh(this.context));
    hostRuntime.onStateChange = () => trayState.refresh(this.context);
    hostRuntime.initialize(this.context);
    AppStorage.setOrCreate('translationNotice', initializeTargetLanguage(this.context));
    statusBarManager.on('statusBarIconClick', () => { void this.showConfiguration(); });
    statusBarManager.on('rightMenuClick', (event) => {
      const mode = event.data?.['menuCode'] as string | undefined;
      if (mode === 'transcribe' || mode === 'translate' || mode === 'agent') {
        void this.toggleMode(mode);
      } else if (mode === 'translations') {
        void openTranslate(this.context).catch((error: Error) =>
          hilog.error(0, 'OpenVoice', 'Open Translate window failed: %{public}s', error.message));
      } else if (mode === 'conversation') {
        void openAgent(this.context).catch((error: Error) =>
          hilog.error(0, 'OpenVoice', 'Open Agent window failed: %{public}s', error.message));
      } else if (mode === 'settings' || mode === 'permissions' || mode === 'host') {
        AppStorage.setOrCreate('clientTab', mode === 'host' ? MODEL_TAB_INDEX : SETTINGS_TAB_INDEX);
        void this.showConfiguration();
      }
    });
  }

  onForeground(): void {
    this.refreshMicrophoneStatus();
  }

  onNewWant(want: Want): void {
    if (want.parameters?.['openConfiguration'] === true) { void this.showConfiguration(); }
  }

  onDestroy(): void {
    this.destroyed = true;
    AppStorage.setOrCreate('recordingOverlayReady', false);
    setDictationStateListener(undefined);
    this.hotkeys.unregister().forEach((error: string) =>
      hilog.error(0, 'OpenVoice', 'Hotkey cleanup: %{public}s', error));
    void shutdownDictation().catch((error: Error) =>
      hilog.error(0, 'OpenVoice', 'Session cleanup: %{public}s', error.message));
    void audioCapture.shutdown().catch((error: Error) =>
      hilog.error(0, 'OpenVoice', 'Audio cleanup: %{public}s', error.message));
    hostRuntime.onStateChange = undefined;
    hostRuntime.shutdown();
    statusBarManager.off('statusBarIconClick');
    statusBarManager.off('rightMenuClick');
    trayState.registered = false;
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    stage.loadContent('pages/Index', (error) => {
      if (error.code) {
        hilog.error(0, 'OpenVoice', 'Failed to load main window: %{public}d', error.code);
        return;
      }
      void this.prepareOverlay();
      stage.getMainWindow().then((mainWindow) => {
        mainWindow.on('windowWillClose', () => this.hideConfiguration());
      }).catch((windowError: Error) => {
        hilog.error(0, 'OpenVoice', 'Main window lookup failed: %{public}s', describeTrayError(windowError));
      });
    });
  }

  private async showConfiguration(): Promise<void> {
    try {
      await this.context.showAbility();
      this.refreshMicrophoneStatus();
    } catch (error) {
      hilog.error(0, 'OpenVoice', 'Show configuration failed: %{public}s', describeTrayError(error as Error));
    }
  }

  private async prepareOverlay(): Promise<void> {
    try {
      await Promise.all([
        waitForOverlayWindow(),
        this.context.startAbility({
          bundleName: this.context.abilityInfo.bundleName, moduleName: 'entry', abilityName: 'OverlayAbility'
        }, {
          processMode: contextConstant.ProcessMode.ATTACH_TO_STATUS_BAR_ITEM,
          startupVisibility: contextConstant.StartupVisibility.STARTUP_HIDE,
          windowCreateParams: { excludeFromDock: true, excludeFromRecent: true }
        })
      ]);
      if (this.destroyed) return;
      AppStorage.setOrCreate('recordingOverlayReady', true);
      trayState.refresh(this.context);
      const shortcuts = await this.hotkeys.register(mode => { void this.toggleMode(mode); });
      if (this.destroyed) return;
      AppStorage.setOrCreate('hotkeyStatus', shortcuts.join(' ? '));
      AppStorage.setOrCreate('transcribeShortcut',
        shortcuts.some(item => item.startsWith('transcribe') && item.endsWith(' registered')) ? 'Alt+Space' : '');
      AppStorage.setOrCreate('translateShortcut',
        shortcuts.some(item => item.startsWith('translate') && item.endsWith(' registered')) ? 'Alt+Shift+Space' : '');
      AppStorage.setOrCreate('agentShortcut',
        shortcuts.some(item => item.startsWith('agent') && item.endsWith(' registered')) ? 'Ctrl+Alt+Space' : '');
      trayState.refresh(this.context);
    } catch (error) {
      if (!this.destroyed) {
        AppStorage.setOrCreate('hotkeyStatus', (error as Error).message);
        hilog.error(0, 'OpenVoice', 'Overlay or shortcut setup failed: %{public}s', (error as Error).message);
      }
    }
  }

  private async toggleMode(mode: VoiceMode): Promise<void> {
    if (this.destroyed) return;
    try {
      await requestDictation(this.context, mode);
    } catch (error) {
      hilog.error(0, 'OpenVoice', 'Voice action failed: %{public}s', (error as Error).message);
    }
  }

  private refreshMicrophoneStatus(): void {
    try {
      refreshTextInjectionAuthorization();
    } catch (error) {
      hilog.error(0, 'OpenVoice', 'Input authorization check failed: %{public}s', (error as Error).message);
    }
    void refreshMicrophonePermission(this.context).then(() => {
      if (!this.destroyed) trayState.refresh(this.context);
    }).catch((error: Error) => {
      hilog.error(0, 'OpenVoice', 'Microphone permission check failed: %{public}s', error.message);
    });
  }

  private async hideConfiguration(): Promise<boolean> {
    try {
      await this.context.hideAbility();
    } catch (error) {
      hilog.error(0, 'OpenVoice', 'Hide configuration failed: %{public}s', describeTrayError(error as Error));
    }
    return true;
  }
}
