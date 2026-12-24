import { common } from '@kit.AbilityKit';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';

export function describeTrayError(error: Error): string {
  const code = (error as BusinessError).code;
  const message = error.message ?? String(error);
  return code === undefined ? message : `${message} (code ${code})`;
}

export function trayMenus(): statusBarManager.StatusBarGroupMenu[] {
  const settings: statusBarManager.StatusBarMenuAction = { abilityName: 'EntryAbility', moduleName: 'entry', notifyOnly: true };
  const recording: statusBarManager.StatusBarMenuAction = { abilityName: 'OverlayAbility', moduleName: 'entry', notifyOnly: true };
  const menus: statusBarManager.StatusBarGroupMenu[] = [[{ title: 'Settings', menuCode: 'settings', menuAction: settings }]];
  if (AppStorage.get<boolean>('recordingOverlayReady')) {
    const phase = AppStorage.get<string>('dictationState');
    const mode = AppStorage.get<string>('voiceMode');
    const actionTitle = (key: string, name: string): string => {
      const shortcut = AppStorage.get<string>(key + 'Shortcut');
      const prefix = phase === 'recording' && mode === key ? 'Stop ' : '';
      return prefix + name + (shortcut ? ' ? ' + shortcut : '');
    };
    menus.unshift([{ title: actionTitle('transcribe', 'Transcribe'), menuCode: 'transcribe', menuAction: recording },
      { title: actionTitle('translate', 'Translate'), menuCode: 'translate', menuAction: recording },
      { title: actionTitle('agent', 'Agent'), menuCode: 'agent', menuAction: recording }]);
    menus.splice(1, 0, [{ title: 'Translate Window', menuCode: 'translations', menuAction: recording },
      { title: 'Agent Window', menuCode: 'conversation', menuAction: recording }]);
  }
  return menus;
}

export class TrayState {
  registered: boolean = false;

  refresh(context: common.Context): void {
    if (!this.registered) return;
    try {
      statusBarManager.updateStatusBarMenu(context, trayMenus());
    } catch (error) {
      hilog.error(0, 'OpenVoice', 'Tray update failed: %{public}s', describeTrayError(error as Error));
    }
  }
}

export const trayState: TrayState = new TrayState();
