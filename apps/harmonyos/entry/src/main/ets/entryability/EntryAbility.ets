import { SETTINGS_TAB_INDEX } from '../ConfigurationTabs';
import { UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describeTrayError, trayState } from '../TrayState';

export default class EntryAbility extends UIAbility {
  onCreate(): void {
    statusBarManager.on('statusBarIconClick', () => { void this.showConfiguration(); });
    statusBarManager.on('rightMenuClick', (event) => {
      if (event.data?.['menuCode'] === 'settings') {
        AppStorage.setOrCreate('clientTab', SETTINGS_TAB_INDEX);
        void this.showConfiguration();
      }
    });
  }

  onNewWant(want: Want): void {
    if (want.parameters?.['openConfiguration'] === true) { void this.showConfiguration(); }
  }

  onDestroy(): void {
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
    } catch (error) {
      hilog.error(0, 'OpenVoice', 'Show configuration failed: %{public}s', describeTrayError(error as Error));
    }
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
