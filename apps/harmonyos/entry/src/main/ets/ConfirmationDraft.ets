export const DRAFT_TEXT_KEY: string = 'draftText';

// CJK-aware join: no space inserted when either side touches CJK characters,
// matching the full HarmonyOS draft accumulation behavior.
export function joined(draft: string, text: string): string {
  const unspaced = /[\u3000-\u30ff\u3400-\u9fff\uff00-\uffef]/;
  return !draft || unspaced.test(draft.slice(-1)) || unspaced.test(text[0]) ?
    draft + text : draft + ' ' + text;
}

export function collectDraft(text: string): string {
  const current = readDraft();
  const updated = joined(current, text);
  AppStorage.set(DRAFT_TEXT_KEY, updated);
  return updated;
}

export function readDraft(): string {
  return AppStorage.get<string>(DRAFT_TEXT_KEY) ?? '';
}

export function clearDraft(): void {
  AppStorage.set(DRAFT_TEXT_KEY, '');
}

export function resetDraft(): void {
  clearDraft();
}

export function initializeDraft(): void {
  AppStorage.setOrCreate(DRAFT_TEXT_KEY, '');
}
