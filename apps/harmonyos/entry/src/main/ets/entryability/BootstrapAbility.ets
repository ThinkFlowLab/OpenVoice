import { contextConstant, UIAbility, Want } from '@kit.AbilityKit';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { loadTrayIcons } from '../TrayIcons';
import { trayState } from '../TrayState';

const ENTRY_WANT: Want = {
  bundleName: 'dev.openvoice.pc', moduleName: 'entry', abilityName: 'EntryAbility',
  parameters: { openConfiguration: true }
};

export default class BootstrapAbility extends UIAbility {
  onCreate(): void {
    void this.openConfiguration().catch(async (error: Error) => {
      hilog.error(0, 'OpenVoice', 'Tray bootstrap failed: %{public}s', JSON.stringify(error));
      try {
        await this.context.terminateSelf();
      } catch (cleanupError) {
        hilog.error(0, 'OpenVoice', 'Bootstrap termination failed: %{public}s', JSON.stringify(cleanupError));
      }
    });
  }

  private async openConfiguration(): Promise<void> {
    if (trayState.registered) {
      await this.context.startAbility(ENTRY_WANT);
      await this.context.terminateSelf();
      return;
    }
    const icons = await loadTrayIcons(this.context);
    const item: statusBarManager.StatusBarItem = {
      icons,
      quickOperation: { title: 'OpenVoice', height: 1, abilityName: '' },
      hoverTips: 'OpenVoice',
      statusBarGroupMenu: [[{
        title: 'Settings', menuCode: 'settings',
        menuAction: { abilityName: 'EntryAbility', moduleName: 'entry', notifyOnly: true }
      }]]
    };
    try {
      await new Promise<void>((resolve, reject) => {
        statusBarManager.addToStatusBar(this.context, item, (error) => {
          if (error) { reject(error); return; }
          resolve();
        });
      });
    } catch (error) {
      try {
        await Promise.all([icons.white.release(), icons.black.release()]);
      } finally {
        throw new Error(`Unable to register the tray: ${JSON.stringify(error)}`);
      }
    }
    trayState.registered = true;
    hilog.info(0, 'OpenVoice', 'System tray registered');
    try {
      await this.context.startAbility(ENTRY_WANT, {
        processMode: contextConstant.ProcessMode.ATTACH_TO_STATUS_BAR_ITEM,
        startupVisibility: contextConstant.StartupVisibility.STARTUP_SHOW
      });
    } catch (error) {
      trayState.registered = false;
      try { statusBarManager.removeFromStatusBar(this.context); }
      catch (cleanupError) {
        hilog.error(0, 'OpenVoice', 'Tray cleanup failed: %{public}s', JSON.stringify(cleanupError));
      }
      throw new Error(`Unable to attach the configuration ability: ${JSON.stringify(error)}`);
    }
    hilog.info(0, 'OpenVoice', 'Configuration ability attached to system tray');
    await this.context.terminateSelf();
  }
}
