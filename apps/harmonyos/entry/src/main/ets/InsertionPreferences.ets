import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describeTrayError } from './TrayState';

export const INSERTION_PREFERENCES_NAME: string = 'insertion';
export const INSERT_MODE_KEY: string = 'insertMode';
export const DEFAULT_INSERT_MODE: InsertMode = 'asYouSpeak';

export type InsertMode = 'asYouSpeak' | 'afterConfirm';

export const INSERT_MODES: InsertMode[] = ['asYouSpeak', 'afterConfirm'];

export function resolveInsertMode(value: preferences.ValueType | undefined | null): InsertMode {
  if (typeof value !== 'string') {
    return DEFAULT_INSERT_MODE;
  }
  const index = INSERT_MODES.indexOf(value as InsertMode);
  return index >= 0 ? (value as InsertMode) : DEFAULT_INSERT_MODE;
}

export function getInsertMode(): InsertMode {
  return resolveInsertMode(AppStorage.get<InsertMode>(INSERT_MODE_KEY));
}

export function initializeInsertMode(context: common.Context): string {
  try {
    const settings = preferences.getPreferencesSync(context, { name: INSERTION_PREFERENCES_NAME });
    const stored = settings.getSync(INSERT_MODE_KEY, DEFAULT_INSERT_MODE);
    const mode = resolveInsertMode(stored);
    AppStorage.setOrCreate(INSERT_MODE_KEY, mode);
    return '';
  } catch (error) {
    const detail = describeTrayError(error as Error);
    hilog.error(0, 'OpenVoice', 'Failed to load insertion mode: %{public}s', detail);
    AppStorage.setOrCreate(INSERT_MODE_KEY, DEFAULT_INSERT_MODE);
    return 'Could not load the saved insertion mode; using "insert as you speak": ' + detail;
  }
}

export function saveInsertMode(context: common.Context, mode: InsertMode): string {
  const current = getInsertMode();
  if (!INSERT_MODES.includes(mode)) {
    return 'Could not save the insertion mode: invalid selection';
  }
  let settings: preferences.Preferences | undefined = undefined;
  let wrote = false;
  try {
    settings = preferences.getPreferencesSync(context, { name: INSERTION_PREFERENCES_NAME });
    settings.putSync(INSERT_MODE_KEY, mode);
    wrote = true;
    settings.flushSync();
    AppStorage.setOrCreate(INSERT_MODE_KEY, mode);
    return '';
  } catch (error) {
    if (settings !== undefined && wrote) {
      try {
        settings.putSync(INSERT_MODE_KEY, current);
      } catch (rollbackError) {
        hilog.error(0, 'OpenVoice', 'Failed to restore the cached insertion mode: %{public}s',
          describeTrayError(rollbackError as Error));
      }
    }
    const detail = describeTrayError(error as Error);
    hilog.error(0, 'OpenVoice', 'Failed to save insertion mode: %{public}s', detail);
    return 'Could not save the insertion mode: ' + detail;
  }
}
