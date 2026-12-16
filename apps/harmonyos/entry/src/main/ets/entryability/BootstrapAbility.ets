import { contextConstant, UIAbility, Want } from '@kit.AbilityKit';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { loadTrayIcons, releaseTrayIcons } from '../TrayIcons';
import { describeTrayError, trayState } from '../TrayState';

const ENTRY_WANT: Want = {
  bundleName: 'dev.openvoice.pc', moduleName: 'entry', abilityName: 'EntryAbility',
  parameters: { openConfiguration: true }
};

export default class BootstrapAbility extends UIAbility {
  onCreate(): void {
    void this.openConfiguration().catch(async (error: Error) => {
      hilog.error(0, 'OpenVoice', 'Tray bootstrap failed: %{public}s', describeTrayError(error));
      try {
        await this.context.terminateSelf();
      } catch (cleanupError) {
        hilog.error(0, 'OpenVoice', 'Bootstrap termination failed: %{public}s', describeTrayError(cleanupError as Error));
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
      await releaseTrayIcons([icons.white, icons.black]);
      throw new Error(`Unable to register the tray: ${describeTrayError(error as Error)}`);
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
      try {
        statusBarManager.removeFromStatusBar(this.context);
        await releaseTrayIcons([icons.white, icons.black]);
      } catch (cleanupError) {
        hilog.error(0, 'OpenVoice', 'Tray cleanup failed: %{public}s', describeTrayError(cleanupError as Error));
      }
      throw new Error(`Unable to attach the configuration ability: ${describeTrayError(error as Error)}`);
    }
    hilog.info(0, 'OpenVoice', 'Configuration ability attached to system tray');
    await this.context.terminateSelf();
  }
}
