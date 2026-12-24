import { common } from '@kit.AbilityKit';
import { display, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LOG_DOMAIN, LOG_TAG } from './BuildInfo';

let contentHeight = 240;

export async function layoutOverlay(target: window.Window): Promise<void> {
  const area = await display.getDefaultDisplaySync().getAvailableArea();
  const width = Math.min(640, area.width);
  const margin = Math.min(80, Math.floor(area.height / 10));
  const height = Math.min(contentHeight, area.height - margin);
  await target.resize(width, height);
  await target.moveWindowTo(area.left + Math.floor((area.width - width) / 2),
    area.top + area.height - height - margin);
}

export function fitOverlay(height: number): void {
  if (height <= 0 || height === contentHeight) { return; }
  contentHeight = height;
  if (overlayWindow) {
    void layoutOverlay(overlayWindow).catch((error: Error) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Overlay layout failed: %{public}s', String(error));
    });
  }
}

let overlayWindow: window.Window | undefined;
let overlayContext: common.UIAbilityContext | undefined;
let visibilityTask: Promise<void> = Promise.resolve();
let resolveReady: ((target: window.Window) => void) | undefined;
let rejectReady: ((reason: Error) => void) | undefined;
let feedbackTimer: number = -1;
let feedbackGeneration: number = 0;

export function clearOverlayFeedback(): void {
  ++feedbackGeneration;
  if (feedbackTimer >= 0) { clearTimeout(feedbackTimer); feedbackTimer = -1; }
  AppStorage.setOrCreate('overlayFeedbackKind', '');
  AppStorage.setOrCreate('overlayFeedbackText', '');
}

export function hasOverlayFeedback(): boolean { return feedbackTimer >= 0; }

export async function refreshOverlayInteraction(): Promise<void> {
  if (!overlayWindow) { return; }
  const phase = AppStorage.get<string>('dictationState');
  await overlayWindow.setWindowTouchable((phase === 'recording' || phase === 'draft') &&
    (AppStorage.get<string>('overlayFeedbackKind') ?? '') === '');
}

export async function showPermissionHint(text: string): Promise<void> {
  clearOverlayFeedback();
  AppStorage.set('overlayFeedbackKind', 'permission');
  AppStorage.set('overlayFeedbackText', text);
  await showOverlayWindow();
}

export async function showOverlayFeedback(kind: string, text: string): Promise<void> {
  clearOverlayFeedback();
  AppStorage.set('overlayFeedbackKind', kind);
  AppStorage.set('overlayFeedbackText', text);
  const generation = feedbackGeneration;
  feedbackTimer = setTimeout(() => {
    clearOverlayFeedback();
    const phase = AppStorage.get<string>('dictationState');
    const operation = phase === 'recording' || phase === 'connecting' || phase === 'finishing' || phase === 'draft' ?
      refreshOverlayInteraction() : hideOverlayWindow();
    void operation.catch((error: Error) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Overlay feedback cleanup failed: %{public}s', String(error));
    });
  }, kind === 'result' ? 2000 : 4000);
  await refreshOverlayInteraction();
  if (generation === feedbackGeneration) { await setOverlayVisible(true); }
}

const ready = new Promise<window.Window>((resolve, reject) => {
  resolveReady = resolve;
  rejectReady = reject;
});

export function waitForOverlayWindow(): Promise<window.Window> {
  return overlayWindow ? Promise.resolve(overlayWindow) : ready;
}

export function setOverlayAbility(context: common.UIAbilityContext, target: window.Window): void {
  overlayContext = context;
  overlayWindow = target;
  resolveReady?.(target);
  resolveReady = undefined;
  rejectReady = undefined;
}

export function failOverlaySetup(reason: Error): void {
  rejectReady?.(reason);
  rejectReady = undefined;
  resolveReady = undefined;
}

export async function showOverlayWindow(): Promise<void> {
  await refreshOverlayInteraction();
  await setOverlayVisible(true);
}

export async function hideOverlayWindow(): Promise<void> {
  await setOverlayVisible(false);
}

function setOverlayVisible(visible: boolean): Promise<void> {
  const operation = visibilityTask.catch(() => {}).then(async () => {
    if (!overlayWindow || !overlayContext) {
      if (!visible) return;
      throw new Error('Overlay ability is not ready');
    }
    if (overlayWindow.isWindowShowing() === visible) return;
    if (visible) await overlayContext.showAbility();
    else await overlayContext.hideAbility();
  });
  visibilityTask = operation;
  return operation;
}

export function clearOverlayWindow(target: window.Window): void {
  if (overlayWindow === target) {
    clearOverlayFeedback();
    overlayWindow = undefined;
    overlayContext = undefined;
  }
}
