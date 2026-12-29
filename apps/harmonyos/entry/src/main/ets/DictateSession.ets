import { common } from '@kit.AbilityKit';
import { webSocket } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { openAgent } from './entryability/AgentAbility';
import { audioCapture } from './AudioCapture';
import { InitialAudioBuffer } from './InitialAudioBuffer';
import { clearDraft, collectDraft, initializeDraft, readDraft } from './ConfirmationDraft';
import { refreshMicrophonePermission, requestMicrophonePermission } from './MicrophonePermission';
import { BUILD_LABEL, LOG_DOMAIN, LOG_TAG } from './BuildInfo';
import { clearOverlayFeedback, hasOverlayFeedback, hideOverlayWindow, refreshOverlayInteraction,
  showOverlayFeedback, showOverlayWindow, showPermissionHint } from './OverlayState';
import { hasTextInjectionAuthorization, insertTextToCurrentField, requestTextInjectionAuthorization } from './TextInsertion';
import { hostRuntime } from './HostRuntime';

export type VoiceMode = 'transcribe' | 'translate' | 'agent';

export interface Answer {
  id: string;
  question: string;
  answer: string;
}

interface Turn {
  role: string;
  content: string;
}

function history(): Turn[] {
  const turns: Turn[] = [];
  const answers = AppStorage.get<Answer[]>('answers') ?? [];
  answers.filter((item: Answer) => item.answer.length > 0).slice(-10).forEach((item: Answer) => {
    turns.push({ role: 'user', content: Array.from(item.question).slice(0, 8000).join('') });
    turns.push({ role: 'assistant', content: Array.from(item.answer).slice(0, 8000).join('') });
  });
  return turns;
}

export function clearConversation(): void {
  AppStorage.set<Answer[]>('answers', []);
  AppStorage.set('question', '');
  AppStorage.set('answerPreview', '');
  current?.resetConversation();
}

export interface Translation {
  id: string;
  source: string;
  text: string;
  language: string;
}

interface ListenResult {
  raw?: string;
  warnings?: string[];
  request_id: string;
  text: string;
}

interface ListenError {
  code: string;
  message: string;
}

interface ListenEvent {
  type: string;
  request_id?: string;
  utterance?: number;
  text?: string;
  raw?: string;
  result?: ListenResult;
  error?: ListenError;
}

interface ListenAudio {
  encoding: string;
  sample_rate: number;
  channels: number;
}

interface ListenOptions {
  mode: string;
  language: string;
  speed: string;
  output_language?: string;
  clean_up?: boolean;
  history?: Turn[];
}

interface ListenVad {
  model: string;
  end_silence_ms: number;
  partials: boolean;
}

interface ListenStart {
  type: string;
  audio: ListenAudio;
  options: ListenOptions;
  vad: ListenVad;
}

let current: ListenSession | undefined;
let sequence: number = 0;
let requesting: boolean = false;
let permissionRequest: ((granted: boolean) => void) | undefined;
let cancelled: boolean = false;

function resultWindowFocused(): boolean {
  return AppStorage.get<boolean>('TranslateFocused') === true || AppStorage.get<boolean>('AgentFocused') === true;
}

function requestPasteAccess(): Promise<boolean> {
  return new Promise<boolean>((resolve) => {
    permissionRequest = resolve;
    const result = requestTextInjectionAuthorization(() => {
      stateListener?.();
      if (AppStorage.get<string>('inputInjectionStatus') !== 'requesting') {
        resolve(hasTextInjectionAuthorization());
      }
    });
    if (result !== 0) { resolve(false); }
  });
}
let exiting: boolean = false;
let stateListener: (() => void) | undefined;

export function setDictationStateListener(listener: (() => void) | undefined): void { stateListener = listener; }

export async function confirmDraft(): Promise<void> {
  if (requesting || exiting || AppStorage.get<string>('dictationState') !== 'draft') { return; }
  const text = readDraft();
  if (!text) { return; }
  if (resultWindowFocused()) {
    await showOverlayFeedback('error', 'Focus your destination editor, then confirm again.');
    return;
  }
  requesting = true;
  cancelled = false;
  clearOverlayFeedback();
  AppStorage.set('dictationState', 'finishing');
  stateListener?.();
  let inserted = false;
  try {
    await insertTextToCurrentField(text, () => !cancelled && !exiting && !resultWindowFocused());
    inserted = true;
    if (!cancelled) { await showOverlayFeedback('result', text); }
  } catch (error) {
    if (!cancelled) { await showOverlayFeedback('error', (error as Error).message); }
  } finally {
    if (inserted || cancelled) {
      clearDraft();
      AppStorage.set('dictationError', '');
    }
    AppStorage.set('dictationState', cancelled ? 'idle' : inserted ? 'complete' : 'draft');
    requesting = false;
    stateListener?.();
    if (cancelled) { await hideOverlayWindow(); }
    else if (!inserted) { await refreshOverlayInteraction(); }
  }
}

// One entry for hotkey, tray and configuration actions.
export async function requestDictation(context: common.UIAbilityContext, mode: VoiceMode = 'transcribe'): Promise<void> {
  if (exiting) return;
  if (current) {
    if (current.mode === mode) await current.stop();
    return;
  }
  if (requesting) return;
  if (AppStorage.get<string>('dictationState') === 'draft') {
    if (mode === AppStorage.get<string>('voiceMode')) { await confirmDraft(); }
    else { await showOverlayFeedback('error', 'Insert or discard the current draft first.'); }
    return;
  }
  requesting = true;
  cancelled = false;
  try {
    AppStorage.set('voiceMode', mode);
    AppStorage.set('dictationError', '');
    if (mode !== 'agent' && resultWindowFocused()) {
      await showOverlayFeedback('error', 'Focus the destination editor before starting.');
      return;
    }
    if (!hostRuntime.isReady) {
      AppStorage.set('dictationState', 'error');
      AppStorage.set('dictationError', AppStorage.get<string>('hostMessage') ?? 'Local Host is not ready.');
      stateListener?.();
      await showOverlayFeedback('error', AppStorage.get<string>('dictationError') ?? 'Local Host is not ready.');
      return;
    }
    const granted = await refreshMicrophonePermission(context);
    if (exiting || cancelled) { return; }
    if (!granted) {
      await showPermissionHint('Allow microphone access to transcribe your speech locally on this PC.');
      if (exiting || cancelled) { return; }
      const allowed = await requestMicrophonePermission(context);
      stateListener?.();
      if (exiting || cancelled) { return; }
      if (!allowed) {
        await showOverlayFeedback('error', 'Microphone access required. Check Settings > Permissions.');
        return;
      }
    }
    if (mode !== 'agent' && !hasTextInjectionAuthorization()) {
      if (AppStorage.get<string>('inputInjectionStatus') === 'requesting') {
        await showOverlayFeedback('error', 'Finish authorization, then try again.');
        return;
      }
      await showPermissionHint('Allow Ctrl+V to paste speech into your active app. This replaces the clipboard. OpenVoice does not capture or record your screen.');
      if (exiting || cancelled) { return; }
      const allowed = await requestPasteAccess();
      if (exiting || cancelled) { return; }
      if (!allowed) {
        await showOverlayFeedback('error', 'Text insertion requires authorization. Check Settings > Permissions.');
        return;
      }
    }
    if (!hostRuntime.isReady) {
      await showOverlayFeedback('error', 'Local Host is not ready. Try again when ready.');
      return;
    }
    AppStorage.set('clientNotice', '');
    await toggleDictation(context, mode);
  } catch (error) {
    if (!cancelled && !exiting) {
      const message = (error as Error).message;
      AppStorage.set('dictationState', 'error');
      AppStorage.set('dictationError', message);
      await showOverlayFeedback('error', message);
    }
  } finally {
    permissionRequest = undefined;
    requesting = false;
    if (AppStorage.get<string>('overlayFeedbackKind') === 'permission') {
      clearOverlayFeedback();
      await hideOverlayWindow();
    }
  }
}

export async function shutdownDictation(): Promise<void> {
  exiting = true;
  await cancelDictation();
}

export function initializeDictation(): void {
  exiting = false;
  initializeDraft();
  AppStorage.setOrCreate('voiceMode', 'transcribe');
  AppStorage.setOrCreate<Answer[]>('answers', []);
  AppStorage.setOrCreate('question', '');
  AppStorage.setOrCreate('answerPreview', '');
  AppStorage.setOrCreate('resetPending', false);
  AppStorage.setOrCreate<Translation[]>('translations', []);
  AppStorage.setOrCreate('dictationState', 'idle');
  AppStorage.setOrCreate('dictationError', '');
  AppStorage.setOrCreate('dictationPartial', '');
  AppStorage.setOrCreate('dictationTranscript', '');
  AppStorage.setOrCreate('dictationEvents', '');
  AppStorage.setOrCreate('dictationSentBytes', 0);
}

export function isDictationActive(): boolean {
  return current !== undefined;
}

export async function toggleDictation(context: common.UIAbilityContext, mode: VoiceMode = 'transcribe'): Promise<void> {
  if (current) {
    if (current.mode === mode) { await current.stop(); }
    return;
  }
  if (mode !== 'agent' && !hasTextInjectionAuthorization()) {
    AppStorage.set('dictationState', 'error');
    AppStorage.set('dictationError', 'Approve input injection in the configuration window before Dictate.');
    await showOverlayFeedback('error', 'Approve input injection in Settings before transcribing.');
    return;
  }
  const session = new ListenSession(context, mode);
  current = session;
  await session.start();
}

export async function cancelDictation(): Promise<void> {
  cancelled = true;
  permissionRequest?.(false);
  if (AppStorage.get<string>('dictationState') === 'draft') {
    clearOverlayFeedback();
    clearDraft();
    AppStorage.set('dictationError', '');
    AppStorage.set('dictationState', 'idle');
    stateListener?.();
    await hideOverlayWindow();
    return;
  }
  if (current) { await current.end('idle', 'Cancelled'); }
  else if (hasOverlayFeedback()) { clearOverlayFeedback(); await hideOverlayWindow(); }
}

export async function stopDictation(): Promise<void> {
  await current?.stop();
}

// One /v1/listen session. Audio and event queues belong to this instance so
// callbacks from a closed connection cannot act on a subsequent recording.
class ListenSession {
  private readonly context: common.UIAbilityContext;
  private readonly socket: webSocket.WebSocket = webSocket.createWebSocket();
  private readonly id: number = ++sequence;
  private active: boolean = true;
  private phase: string = 'connecting';
  private doneReceived: boolean = false;
  private timer: number = -1;
  private connectionTimer: number = -1;
  private silenceTimer: number = -1;
  private previewSegment: number = 0;
  private speechActive: boolean = false;
  private ready: Promise<void> = Promise.resolve();
  private readyResolve: (() => void) | undefined;
  private readyReject: ((error: Error) => void) | undefined;
  private audioQueue: Promise<void> = Promise.resolve();
  private eventQueue: Promise<void> = Promise.resolve();
  private insertion: Promise<void> | undefined;
  private readonly pcm = new InitialAudioBuffer();
  private sentBytes: number = 0;
  private readonly requests: Set<string> = new Set<string>();
  private readonly utterances: Set<number> = new Set<number>();
  private readonly failedUtterances: Set<number> = new Set<number>();
  private readonly trace: string[] = [];

  readonly mode: VoiceMode;
  private readonly confirming: boolean = AppStorage.get<string>('insertMode') === 'afterConfirm';
  private readonly language: string = AppStorage.get<string>('targetLanguage') ?? 'en';

  constructor(context: common.UIAbilityContext, mode: VoiceMode) {
    this.context = context;
    this.mode = mode;
  }

  async start(): Promise<void> {
    clearOverlayFeedback();
    AppStorage.set('dictationError', '');
    AppStorage.set('dictationPartial', '');
    AppStorage.set('dictationTranscript', '');
    AppStorage.set('dictationEvents', '');
    AppStorage.set('dictationSentBytes', 0);
    this.setPhase('connecting');
    try {
      if (this.mode === 'agent') { await openAgent(this.context); }
      if (!this.active) { return; }
      await showOverlayWindow();
      if (!this.active) { return; }
      this.ready = new Promise<void>((resolve, reject) => {
        this.readyResolve = resolve;
        this.readyReject = reject;
      });
      // Capture starts independently; every queued frame waits for the same ready gate.
      void this.ready.catch((error: Error) => { void this.fail(error); });
      this.socket.on('open', () => {
        if (!this.active) { return; }
        this.log('open');
        const start: ListenStart = {
          type: 'start',
          audio: { encoding: 'pcm_s16le', sample_rate: 16000, channels: 1 },
          options: { mode: 'polish', language: 'auto', speed: 'accurate' },
          vad: { model: 'silero', end_silence_ms: 512, partials: true }
        };
        if (this.mode === 'translate') {
          start.options.mode = 'translate';
          start.options.output_language = this.language;
          this.log('translate output_language=' + this.language);
          start.options.clean_up = true;
        } else if (this.mode === 'agent') {
          start.options.mode = 'respond';
          start.options.history = history();
        }
        void this.socket.send(JSON.stringify(start)).then((sent: boolean) => {
          if (!sent) { void this.fail(new Error('Unable to initialize local Host session')); }
        }).catch((error: Error) => { void this.fail(error); });
      });
      this.socket.on('message', (_error, data: string | ArrayBuffer) => {
        if (!this.active) { return; }
        try {
          if (typeof data !== 'string') { throw new Error('Host sent a non-text event'); }
          const event = JSON.parse(data) as ListenEvent;
          if (typeof event.type !== 'string') { throw new Error('Host event has no type'); }
          this.log(event.type + ' utterance=' + String(event.utterance ?? '-') +
            (event.type === 'ready' ? ' request=' + String(event.request_id) : ''));
          // A normal close can arrive while final insertion is still awaiting the clipboard.
          if (event.type === 'done') { this.doneReceived = true; }
          if (event.type === 'error') {
            if (typeof event.utterance !== 'number') {
              void this.fail(new Error(event.error?.message ?? 'Host session failed'));
              return;
            }
            this.failedUtterances.add(event.utterance);
          }
          if (this.phase === 'finishing') { this.waitForFinish(); }
          this.eventQueue = this.eventQueue.then(() => this.handle(event))
            .catch((error: Error) => this.fail(error));
        } catch (error) {
          void this.fail(error as Error);
        }
      });
      this.socket.on('error', (error) => {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'WebSocket error: %{public}s', JSON.stringify(error));
        void this.fail(new Error('Local Host connection failed. Start local Host and retry.'));
      });
      this.socket.on('close', () => {
        if (this.active && !this.doneReceived) {
          void this.fail(new Error('Local Host disconnected before done.'));
        }
      });
      this.connectionTimer = setTimeout(() => {
        void this.fail(new Error('Local Host did not accept the session within 15 seconds.'));
      }, 15000);
      // Preserve the non-default port in Origin for the Host's same-origin check.
      void this.socket.connect('ws://127.0.0.1:8765/v1/listen', {
        proxy: 'no-proxy', supportOriginPort: true
      })
        .then((connected: boolean) => {
          if (!connected) { void this.fail(new Error('Unable to connect to local Host.')); }
          if (!this.active) { void this.socket.close().catch(() => {}); }
        }).catch((error: Error) => { void this.fail(error); });
      if (!this.active) { return; }
      await audioCapture.start(this.context, (buffer: ArrayBuffer) => this.sendAudio(buffer),
        (message: string) => { void this.fail(new Error(message)); });
      if (!this.active) return;
      this.setPhase('recording');
      this.waitForSpeech();
    } catch (error) {
      await this.fail(error as Error);
    }
  }

  resetConversation(): void {
    if (!this.active || this.mode !== 'agent' || this.phase !== 'recording' ||
      AppStorage.get<boolean>('resetPending')) { return; }
    AppStorage.set('resetPending', true);
    this.audioQueue = this.audioQueue.then(async () => {
      await this.ready;
      if (this.active && !(await this.socket.send('{"type":"reset"}'))) {
        throw new Error('Could not reset the conversation.');
      }
    }).catch((error: Error) => this.fail(error));
  }

  async stop(): Promise<void> {
    if (this.phase === 'connecting') {
      await this.end('idle', 'Cancelled');
      return;
    }
    if (!this.active || this.phase !== 'recording') { return; }
    this.setPhase('finishing');
    this.clearSilenceTimer();
    this.waitForFinish();
    try {
      await audioCapture.stop();
      await this.audioQueue;
      await this.ready;
      if (!this.active) { return; }
      if (!(await this.socket.send('{"type":"stop"}'))) {
        throw new Error('Unable to send stop to local Host');
      }
      if (!this.active) { return; }
      this.log('stop sent bytes=' + this.sentBytes.toString());
    } catch (error) {
      await this.fail(error as Error);
    }
  }

  private sendAudio(buffer: ArrayBuffer): void {
    if (!this.active || this.phase === 'finishing') { return; }
    if (buffer.byteLength % 2 !== 0 || buffer.byteLength > 64000) {
      void this.fail(new Error('Invalid PCM frame size'));
      return;
    }
    try {
      this.pcm.append(buffer);
    } catch (error) {
      void this.fail(error as Error);
      return;
    }
    this.audioQueue = this.audioQueue.then(async () => {
      try {
        await this.ready;
        if (!this.active) { return; }
        const frame = this.pcm.peek();
        if (!frame) return;
        if (!(await this.socket.send(frame))) { throw new Error('Unable to send PCM to local Host'); }
        if (!this.active) { return; }
        this.sentBytes += frame.byteLength;
        AppStorage.set('dictationSentBytes', this.sentBytes);
      } finally {
        this.pcm.take();
      }
    }).catch((error: Error) => this.fail(error));
  }

  private async handle(event: ListenEvent): Promise<void> {
    if (!this.active) { return; }
    if (this.mode === 'agent' && AppStorage.get<boolean>('resetPending') &&
      ['delta', 'transcript', 'final'].includes(event.type)) { return; }
    // Final recognition can arrive after a newer segment has already produced a preview.
    const currentPreview = event.utterance === undefined || event.utterance >= this.previewSegment;
    switch (event.type) {
      case 'reset':
        AppStorage.set('resetPending', false);
        AppStorage.set('dictationPartial', '');
        break;
      case 'delta':
        if (this.mode === 'agent') {
          AppStorage.set('answerPreview', (AppStorage.get<string>('answerPreview') ?? '') + (event.text ?? ''));
        }
        break;
      case 'ready':
        if (!this.readyResolve) { throw new Error('Duplicate Host ready event'); }
        this.clearConnectionTimer();
        this.readyResolve();
        this.readyResolve = undefined;
        this.readyReject = undefined;
        break;
      case 'partial':
        if (currentPreview && this.phase === 'recording' && event.text?.trim()) {
          this.previewSegment = event.utterance ?? this.previewSegment;
          AppStorage.set('dictationPartial', event.text);
        }
        break;
      case 'transcript':
        if (this.mode === 'agent') { AppStorage.set('question', event.raw ?? ''); }
        if (currentPreview && event.raw?.trim()) {
          this.previewSegment = event.utterance ?? this.previewSegment;
          AppStorage.set('dictationPartial', event.raw);
        }
        break;
      case 'speech_end':
        this.speechActive = false;
        this.waitForSpeech();
        break;
      case 'speech_dropped':
        this.speechActive = false;
        if (currentPreview) { AppStorage.set('dictationPartial', ''); }
        this.waitForSpeech();
        break;
      case 'final': {
        const result = event.result;
        if (!result || typeof result.text !== 'string' || typeof result.request_id !== 'string' ||
          typeof event.utterance !== 'number') { throw new Error('Invalid Host final event'); }
        if (this.requests.has(result.request_id) || this.utterances.has(event.utterance) ||
          this.failedUtterances.has(event.utterance)) { break; }
        this.requests.add(result.request_id);
        this.utterances.add(event.utterance);
        const text = result.text.trim();
        const translationFailed = this.mode === 'translate' && (result.warnings?.includes('translate_failed') || !text);
        if (currentPreview && (this.mode === 'agent' || this.confirming || translationFailed || !text)) {
          AppStorage.set('dictationPartial', '');
        }
        if (this.mode === 'agent') {
          const question = result.raw?.trim() ?? '';
          const answer = result.warnings?.includes('respond_failed') ? '' : text;
          AppStorage.set('question', '');
          AppStorage.set('answerPreview', '');
          if (question) {
            const rows = AppStorage.get<Answer[]>('answers') ?? [];
            const row: Answer = { id: result.request_id, question, answer };
            AppStorage.set('answers', rows.concat(row));
            if (!answer) { await showOverlayFeedback('error', 'No answer returned.'); }
          }
          break;
        }
        if (this.mode === 'translate') {
          const source = result.raw?.trim() ?? '';
          if (source) {
            const rows = AppStorage.get<Translation[]>('translations') ?? [];
            const row: Translation = { id: result.request_id, source, text: translationFailed ? '' : text, language: this.language };
            AppStorage.set('translations', rows.concat(row).slice(-200));
          }
          if (translationFailed) {
            if (source) { await showOverlayFeedback('error', 'Translation failed. Nothing pasted: ' + source); }
            break;
          }
        }
        if (text.length === 0) { break; }
        const previous = AppStorage.get<string>('dictationTranscript') ?? '';
        AppStorage.set('dictationTranscript', previous.length > 0 ? previous + '\n' + text : text);
        if (this.confirming) {
          collectDraft(text);
          break;
        }
        this.insertion = insertTextToCurrentField(text, () => this.active && !resultWindowFocused());
        try {
          await this.insertion;
          if (this.active) {
            if (currentPreview) { AppStorage.set('dictationPartial', ''); }
            this.log('inserted utterance=' + event.utterance.toString() + ' chars=' + text.length);
            await showOverlayFeedback('result', text);
          }
        } finally {
          this.insertion = undefined;
        }
        break;
      }
      case 'error':
        if (currentPreview) { AppStorage.set('dictationPartial', ''); }
        if (this.mode === 'agent') {
          AppStorage.set('answerPreview', '');
          AppStorage.set('question', '');
        }
        AppStorage.set('dictationError', event.error?.message ?? 'Host utterance failed');
        await showOverlayFeedback('error', event.error?.message ?? 'This sentence could not be transcribed.');
        break;
      case 'done':
        await this.end('complete', '');
        break;
      case 'speech_start':
        this.speechActive = true;
        this.clearSilenceTimer();
        break;
      default:
        throw new Error('Unsupported Dictate event: ' + event.type);
    }
  }

  private setPhase(phase: string): void {
    this.phase = phase;
    AppStorage.set('dictationState', phase);
    stateListener?.();
    void refreshOverlayInteraction().catch((error: Error) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Overlay interaction update failed: %{public}s', String(error));
    });
  }

  private waitForFinish(): void {
    this.clearTimer();
    // CPU cold prompt processing can exceed macOS's 30-second finish timeout.
    this.timer = setTimeout(() => {
      void this.fail(new Error('Local Host made no finishing progress for 180 seconds.'));
    }, 180000);
  }

  private clearTimer(): void {
    if (this.timer >= 0) { clearTimeout(this.timer); this.timer = -1; }
  }

  private clearConnectionTimer(): void {
    if (this.connectionTimer >= 0) { clearTimeout(this.connectionTimer); this.connectionTimer = -1; }
  }

  private waitForSpeech(): void {
    this.clearSilenceTimer();
    if (!this.active || this.phase !== 'recording' || this.speechActive) { return; }
    this.silenceTimer = setTimeout(() => { void this.stop(); }, 8000);
  }

  private clearSilenceTimer(): void {
    if (this.silenceTimer >= 0) { clearTimeout(this.silenceTimer); this.silenceTimer = -1; }
  }

  private async fail(error: Error): Promise<void> {
    await this.end('error', error.message ?? String(error));
  }

  async end(state: string, message: string): Promise<void> {
    if (!this.active) { return; }
    const discard = state === 'idle';
    this.active = false; // Invalidate queued events and guarded clipboard operations first.
    this.pcm.close();
    this.clearTimer();
    this.clearConnectionTimer();
    this.clearSilenceTimer();
    this.readyReject?.(new Error(message));
    this.readyReject = undefined;
    this.readyResolve = undefined;
    this.log(state);
    try {
      try {
        void this.socket.close().catch(() => {});
        this.socket.off('open');
        this.socket.off('message');
        this.socket.off('error');
        this.socket.off('close');
      } finally {
        await audioCapture.stop();
        await this.insertion?.catch(() => {});
      }
      if (state === 'idle' || cancelled) { clearOverlayFeedback(); }
      if (state !== 'error' && (state === 'idle' || cancelled || !readDraft()) && !hasOverlayFeedback()) {
        await hideOverlayWindow();
      }
    } catch (error) {
      const cleanupError = 'Session cleanup failed: ' + String(error);
      message = state === 'error' && message ? message + '\n' + cleanupError : cleanupError;
      state = 'error';
    } finally {
      if (state === 'complete' && cancelled) { state = 'idle'; }
      if ((state === 'complete' || state === 'error') && !discard && !cancelled && readDraft()) {
        state = 'draft';
      }
      if (this.mode === 'agent') {
        AppStorage.set('resetPending', false);
        AppStorage.set('answerPreview', '');
        AppStorage.set('question', '');
      }
      if (state !== 'draft') { clearDraft(); }
      AppStorage.set('dictationError', message);
      this.setPhase(state);
      AppStorage.set('dictationPartial', '');
      if (current === this) { current = undefined; }
    }
    if (state === 'error') { await showOverlayFeedback('error', message); }
    else if (state === 'draft' && message) {
      clearOverlayFeedback();
      await showOverlayWindow();
    }
  }

  private log(message: string): void {
    const line = 'session=' + this.id.toString() + ' ' + message;
    this.trace.push(line);
    if (this.trace.length > 40) { this.trace.shift(); }
    AppStorage.set('dictationEvents', this.trace.join('\n'));
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s %{public}s', BUILD_LABEL, line);
  }
}
