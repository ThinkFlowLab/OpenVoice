export type RecordingOverlayStatus = 'listening' | 'preview' | 'processing' | 'result' | 'error';
export type RecordingOverlayAction = 'stop' | 'cancel' | 'confirm';

export interface RecordingOverlayActions {
  onStop?: () => void;
  onCancel?: () => void;
  onConfirm?: () => void;
}

export interface RecordingOverlayControls {
  stop: boolean;
  cancel: boolean;
  confirm: boolean;
}

export function getRecordingOverlayControls(status: RecordingOverlayStatus,
  actions: RecordingOverlayActions): RecordingOverlayControls {
  switch (status) {
    case 'listening': return { stop: actions.onStop !== undefined, cancel: false, confirm: false };
    case 'preview': return { stop: false, cancel: actions.onCancel !== undefined, confirm: actions.onConfirm !== undefined };
    case 'processing':
    case 'result':
    case 'error': return { stop: false, cancel: false, confirm: false };
    default: throw new Error('Unsupported recording overlay status: ' + status);
  }
}


export function getRecordingOverlayStatusColor(status: RecordingOverlayStatus): string {
  switch (status) {
    case 'error': return '#FFB4AB';
    case 'listening':
    case 'preview':
    case 'processing':
    case 'result': return '#D7DCEC';
    default: throw new Error('Unsupported recording overlay status: ' + status);
  }
}
export function invokeRecordingOverlayAction(action: RecordingOverlayAction,
  actions: RecordingOverlayActions): void {
  switch (action) {
    case 'stop': actions.onStop?.(); return;
    case 'cancel': actions.onCancel?.(); return;
    case 'confirm': actions.onConfirm?.(); return;
    default: throw new Error('Unsupported recording overlay action: ' + action);
  }
}