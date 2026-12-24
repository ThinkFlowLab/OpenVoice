import { hostRuntime } from '../HostRuntime';
import { SETTINGS_TAB_INDEX } from '../ConfigurationTabs';
import { refreshMicrophonePermission } from '../MicrophonePermission';
import { UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describeTrayError, trayState } from '../TrayState';
import { initializeTargetLanguage } from '../TranslationPreferences';

export default class EntryAbility extends UIAbility {
  onCreate(): void {
    hostRuntime.initialize(this.context);
    AppStorage.setOrCreate('translationNotice', initializeTargetLanguage(this.context));
    statusBarManager.on('statusBarIconClick', () => { void this.showConfiguration(); });
    statusBarManager.on('rightMenuClick', (event) => {
      if (event.data?.['menuCode'] === 'settings') {
        AppStorage.setOrCreate('clientTab', SETTINGS_TAB_INDEX);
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

  private refreshMicrophoneStatus(): void {
    void refreshMicrophonePermission(this.context).catch((error: Error) => {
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
