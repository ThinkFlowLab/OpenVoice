import { pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import textInput from 'libtextinject.so';

let inserting: boolean = false;

export function requestTextInjectionAuthorization(onChanged?: () => void): number {
  if (hasTextInjectionAuthorization()) { onChanged?.(); return 0; }
  if (AppStorage.get<string>('inputInjectionStatus') === 'requesting') { return 0; }
  AppStorage.setOrCreate('inputInjectionStatus', 'requesting');
  const result = textInput.requestInjectionAuthorization((_status: number) => {
    refreshTextInjectionAuthorization();
    onChanged?.();
  });
  if (result !== 0) {
    refreshTextInjectionAuthorization();
    onChanged?.();
    AppStorage.setOrCreate('clientNotice', 'Input injection request returned ' + result.toString() + '. Check Permissions.');
  }
  hilog.info(0, 'OpenVoice', 'Input injection request result=%{public}d', result);
  return result;
}

export function hasTextInjectionAuthorization(): boolean {
  const result = textInput.getInjectionStatus();
  AppStorage.setOrCreate('inputInjectionStatus', result.result !== 0 ? 'query-failed' :
    result.status === 2 ? 'granted' : result.status === 1 ? 'requesting' : 'not-granted');
  return result.result === 0 && result.status === 2;
}

export function refreshTextInjectionAuthorization(): void {
  hasTextInjectionAuthorization();
}

export async function insertTextToCurrentField(text: string, canInsert: () => boolean = () => true): Promise<void> {
  if (text.length === 0) {
    throw new Error('Text to insert must not be empty.');
  }
  if (inserting) {
    throw new Error('A text insertion is already running.');
  }
  inserting = true;
  try {
    if (!canInsert()) { throw new Error('Text insertion was cancelled.'); }
    // Check immediately before touching the clipboard. If authorization is
    // missing or was revoked, leave the user's clipboard unchanged.
    if (!hasTextInjectionAuthorization()) {
      throw new Error('Input injection is not authorized. The clipboard has not been changed.');
    }

    const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    const property = pasteData.getProperty();
    property.shareOption = pasteboard.ShareOption.LOCALDEVICE;
    pasteData.setProperty(property);
    await pasteboard.getSystemPasteboard().setData(pasteData);

    if (!canInsert()) { throw new Error('Text insertion was cancelled after the clipboard update.'); }

    AppStorage.setOrCreate('textInsertionStatus', 'Clipboard updated. Sending Ctrl + V to the focused app.');
    const result = textInput.injectCtrlV();
    hilog.info(0, 'OpenVoice', 'Ctrl+V injection result=%{public}d', result);
    if (result !== 0) {
      const message = 'Ctrl + V failed with code ' + result.toString() +
        '. The clipboard now contains the text to insert. Unexpected injection failures cannot be rolled back without clipboard read access.';
      AppStorage.setOrCreate('textInsertionStatus', message);
      throw new Error(message);
    }

    AppStorage.setOrCreate('textInsertionStatus',
      'Ctrl + V sent. Check the focused app. The text remains on the system clipboard.');
  } catch (error) {
    const message = error instanceof Error ? error.message : JSON.stringify(error);
    hilog.error(0, 'OpenVoice', 'Text insertion failed: %{public}s', message);
    throw new Error(message);
  } finally {
    inserting = false;
  }
}
