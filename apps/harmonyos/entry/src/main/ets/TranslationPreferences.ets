import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describeTrayError } from './TrayState';

export const PREFERENCES_NAME: string = 'translation';
export const TARGET_LANGUAGE_KEY: string = 'targetLanguage';
export const DEFAULT_TARGET_LANGUAGE: string = 'en';

export interface TranslationLanguage {
  code: string;
  label: string;
}

// Keep in sync with apps/macos/Sources/OpenVoice/LanguagePreset.swift.
export const TRANSLATION_LANGUAGES: TranslationLanguage[] = [
  { code: 'en', label: 'English' },
  { code: 'zh', label: 'Chinese (Simplified)' },
  { code: 'zh-Hant', label: 'Chinese (Traditional)' },
  { code: 'yue', label: 'Cantonese' },
  { code: 'ja', label: 'Japanese' },
  { code: 'ko', label: 'Korean' },
  { code: 'es', label: 'Spanish' },
  { code: 'fr', label: 'French' },
  { code: 'de', label: 'German' },
  { code: 'it', label: 'Italian' },
  { code: 'pt', label: 'Portuguese' },
  { code: 'nl', label: 'Dutch' },
  { code: 'ru', label: 'Russian' },
  { code: 'pl', label: 'Polish' },
  { code: 'cs', label: 'Czech' },
  { code: 'uk', label: 'Ukrainian' },
  { code: 'tr', label: 'Turkish' },
  { code: 'ar', label: 'Arabic' },
  { code: 'he', label: 'Hebrew' },
  { code: 'fa', label: 'Persian' },
  { code: 'hi', label: 'Hindi' },
  { code: 'bn', label: 'Bengali' },
  { code: 'mr', label: 'Marathi' },
  { code: 'gu', label: 'Gujarati' },
  { code: 'ur', label: 'Urdu' },
  { code: 'ta', label: 'Tamil' },
  { code: 'te', label: 'Telugu' },
  { code: 'id', label: 'Indonesian' },
  { code: 'ms', label: 'Malay' },
  { code: 'vi', label: 'Vietnamese' },
  { code: 'th', label: 'Thai' },
  { code: 'my', label: 'Burmese' },
  { code: 'km', label: 'Khmer' },
  { code: 'tl', label: 'Tagalog' }
];

export const TRANSLATION_OPTIONS: SelectOption[] = TRANSLATION_LANGUAGES.map(
  (item: TranslationLanguage): SelectOption => ({ value: item.label })
);

export function resolveTargetLanguage(value: preferences.ValueType | undefined | null): string {
  if (typeof value !== 'string') {
    return DEFAULT_TARGET_LANGUAGE;
  }
  const index = TRANSLATION_LANGUAGES.findIndex((item: TranslationLanguage): boolean => item.code === value);
  return index >= 0 ? value : DEFAULT_TARGET_LANGUAGE;
}

export function findTargetLanguageIndex(code: string): number {
  const index = TRANSLATION_LANGUAGES.findIndex((item: TranslationLanguage): boolean => item.code === code);
  return index >= 0 ? index : 0;
}

export function getTargetLanguageLabel(code: string): string {
  return TRANSLATION_LANGUAGES[findTargetLanguageIndex(code)].label;
}

export function getTargetLanguage(): string {
  return resolveTargetLanguage(AppStorage.get<string>(TARGET_LANGUAGE_KEY));
}

export function initializeTargetLanguage(context: common.Context): string {
  try {
    const settings = preferences.getPreferencesSync(context, { name: PREFERENCES_NAME });
    const stored = settings.getSync(TARGET_LANGUAGE_KEY, DEFAULT_TARGET_LANGUAGE);
    const language = resolveTargetLanguage(stored);
    AppStorage.setOrCreate(TARGET_LANGUAGE_KEY, language);
    return '';
  } catch (error) {
    const detail = describeTrayError(error as Error);
    hilog.error(0, 'OpenVoice', 'Failed to load translation language: %{public}s', detail);
    AppStorage.setOrCreate(TARGET_LANGUAGE_KEY, DEFAULT_TARGET_LANGUAGE);
    return 'Could not load the saved translation language; using English: ' + detail;
  }
}

export function saveTargetLanguage(context: common.Context, index: number): string {
  const current = getTargetLanguage();
  if (!Number.isInteger(index) || index < 0 || index >= TRANSLATION_LANGUAGES.length) {
    return 'Could not save the translation language: invalid selection';
  }
  const language = TRANSLATION_LANGUAGES[index].code;
  let settings: preferences.Preferences | undefined = undefined;
  let wrote = false;
  try {
    settings = preferences.getPreferencesSync(context, { name: PREFERENCES_NAME });
    settings.putSync(TARGET_LANGUAGE_KEY, language);
    wrote = true;
    settings.flushSync();
    AppStorage.setOrCreate(TARGET_LANGUAGE_KEY, language);
    return '';
  } catch (error) {
    if (settings !== undefined && wrote) {
      // Revert the in-memory Preferences cache so failed flushSync does not diverge from disk/AppStorage.
      try {
        settings.putSync(TARGET_LANGUAGE_KEY, current);
      } catch (rollbackError) {
        hilog.error(0, 'OpenVoice', 'Failed to restore the cached translation language: %{public}s',
          describeTrayError(rollbackError as Error));
      }
    }
    const detail = describeTrayError(error as Error);
    hilog.error(0, 'OpenVoice', 'Failed to save translation language: %{public}s', detail);
    return 'Could not save the translation language: ' + detail;
  }
}
