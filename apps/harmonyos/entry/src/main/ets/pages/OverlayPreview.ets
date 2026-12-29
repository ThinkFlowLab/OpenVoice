import { cancelDictation, confirmDraft, stopDictation } from '../DictateSession';
import { fitOverlay } from '../OverlayState';
import { RecordingOverlayPresentation } from '../RecordingOverlayPresentation';
import { RecordingOverlayStatus } from '../RecordingOverlayModel';

@Entry
@Component
struct OverlayPreview {
  @StorageLink('draftText') draft: string = '';
  @StorageLink('voiceMode') mode: string = 'transcribe';
  @StorageLink('dictationState') phase: string = 'idle';
  @StorageLink('dictationPartial') partial: string = '';
  @StorageLink('dictationError') error: string = '';
  @StorageLink('overlayFeedbackKind') feedback: string = '';
  @StorageLink('overlayFeedbackText') text: string = '';

  private status(): RecordingOverlayStatus {
    if (this.phase === 'draft') return 'preview';
    if (this.feedback === 'error') return 'error';
    if (this.feedback === 'result') return 'result';
    if (this.feedback === 'permission') return 'processing';
    return this.phase === 'recording' ? 'listening' : 'processing';
  }

  private label(): string {
    if (this.phase === 'draft') {
      const hint = 'Focus your editor, then insert at the current caret';
      const error = this.feedback === 'error' ? this.text : '';
      const detail = this.error && error ? this.error + '\n' + error : this.error || error;
      return detail ? detail + '\n' + hint : hint;
    }
    if (this.feedback === 'permission') return 'Permission required';
    if (this.feedback === 'result') return 'Inserted';
    if (this.feedback === 'error') return 'Session error';
    if (this.phase === 'recording') return 'Listening';
    return this.phase === 'finishing' ? 'Finishing' : 'Connecting';
  }

  private content(): string {
    if (this.phase === 'draft') return this.draft;
    if (this.feedback.length) return this.text;
    if (this.partial.length) return this.partial;
    if (this.draft.length) return this.draft;
    if (this.phase === 'recording') return 'Speak naturally. Use Stop when finished.';
    return this.phase === 'finishing' ? 'Processing on this PC?' : 'Preparing your session?';
  }

  build() {
    Column() {
      RecordingOverlayPresentation({
        status: this.status(),
        modeTitle: this.mode === 'agent' ? 'OpenVoice ? Agent' :
          this.mode === 'translate' ? 'OpenVoice ? Translate' : 'OpenVoice ? Transcribe',
        shortcut: AppStorage.get<string>(this.mode + 'Shortcut') ?? '',
        statusText: this.label(),
        contentText: this.content(),
        actions: {
          onStop: (): void => { void stopDictation(); },
          onCancel: (): void => { void cancelDictation(); },
          onConfirm: (): void => { void confirmDraft(); }
        },
        onHeightChange: fitOverlay
      })
    }.width('100%').height('100%')
  }
}
