import { inputConsumer, KeyCode } from '@kit.InputKit';
import { BusinessError } from '@kit.BasicServicesKit';

export type HotkeyMode = 'transcribe' | 'translate' | 'agent';

interface Shortcut {
  mode: HotkeyMode;
  label: string;
  options: inputConsumer.HotkeyOptions;
  callback: () => void;
}

export class ModeHotkeys {
  private registered: Shortcut[] = [];
  private pending: boolean = false;
  private stopped: boolean = true;

  private shortcut(mode: HotkeyMode, label: string, keys: number[],
    onTrigger: (mode: HotkeyMode) => void): Shortcut {
    return { mode, label, options: { preKeys: keys, finalKey: KeyCode.KEYCODE_SPACE, isRepeat: false },
      callback: () => { if (!this.stopped) { onTrigger(mode); } } };
  }

  async register(onTrigger: (mode: HotkeyMode) => void,
    modes: HotkeyMode[] = ['transcribe', 'translate', 'agent']): Promise<string[]> {
    if (this.pending || this.registered.length > 0) {
      throw new Error('Mode shortcuts are already registered or registration is pending');
    }
    this.pending = true;
    this.stopped = false;
    try {
      const systemHotkeys = await inputConsumer.getAllSystemHotkeys();
      if (this.stopped) { return []; }
      const shortcuts: Shortcut[] = [
        this.shortcut('transcribe', 'Alt+Space', [KeyCode.KEYCODE_ALT_LEFT], onTrigger),
        this.shortcut('translate', 'Alt+Shift+Space',
          [KeyCode.KEYCODE_ALT_LEFT, KeyCode.KEYCODE_SHIFT_LEFT], onTrigger),
        this.shortcut('agent', 'Ctrl+Alt+Space',
          [KeyCode.KEYCODE_CTRL_LEFT, KeyCode.KEYCODE_ALT_LEFT], onTrigger)
      ];
      const status: string[] = [];
      shortcuts.filter((item: Shortcut) => modes.includes(item.mode)).forEach((item: Shortcut) => {
        const label = item.mode + ' · ' + item.label;
        const keys = item.options.preKeys;
        if (systemHotkeys.some((h) => h.finalKey === item.options.finalKey &&
          h.preKeys.length === keys.length && h.preKeys.every((key) => keys.includes(key)))) {
          status.push(label + ' conflicts with a system shortcut');
          return;
        }
        try {
          inputConsumer.on('hotkeyChange', item.options, item.callback);
          this.registered.push(item);
          status.push(label + ' registered');
        } catch (error) {
          status.push(label + ' unavailable: ' + (error as BusinessError).message);
        }
      });
      return status;
    } catch (error) {
      if (this.stopped) { return []; }
      this.stopped = true;
      throw new Error('Hotkey registration failed: ' + (error as BusinessError).message);
    } finally {
      this.pending = false;
    }
  }

  unregister(): string[] {
    this.stopped = true;
    const remaining: Shortcut[] = [];
    const errors: string[] = [];
    this.registered.forEach((item: Shortcut) => {
      try {
        inputConsumer.off('hotkeyChange', item.options, item.callback);
      } catch (error) {
        remaining.push(item);
        errors.push(item.label + ': ' + (error as BusinessError).message);
      }
    });
    this.registered = remaining;
    return errors;
  }
}
