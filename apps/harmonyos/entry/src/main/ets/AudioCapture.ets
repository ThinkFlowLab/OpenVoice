import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';

interface CaptureListeners {
  capturer: audio.AudioCapturer;
  readData: (buffer: ArrayBuffer) => void;
  stateChange: (state: audio.AudioState) => void;
  audioInterrupt: (event: audio.InterruptEvent) => void;
}

class AudioCapture {
  private capturer: audio.AudioCapturer | undefined;
  private listeners: CaptureListeners | undefined;
  private generation: number = 0;
  private recording: boolean = false;
  private interruption: string | undefined;
  private stopping: boolean = false;
  private closing: boolean = false;
  private backgroundOwner: common.UIAbilityContext | undefined;
  private backgroundTaskId: number | undefined;
  private onTaskCancelled: ((info: backgroundTaskManager.ContinuousTaskCancelInfo) => void) | undefined;
  private startOperation: Promise<void> | undefined;
  private stopOperation: Promise<void> | undefined;

  get isRecording(): boolean {
    return this.recording && this.capturer?.state === audio.AudioState.STATE_RUNNING && !this.stopping;
  }

  async start(context: common.UIAbilityContext, onPCM: (buffer: ArrayBuffer) => void,
    onFailure?: (message: string) => void): Promise<void> {
    if (this.closing) throw new Error('Application is exiting');
    if (this.stopping || this.stopOperation) throw new Error('Audio capture is already changing state');
    if (this.startOperation) return this.startOperation;
    if (this.isRecording) return;
    if (this.capturer) throw new Error('Previous audio capture must be released before starting');

    const generation = ++this.generation;
    this.interruption = undefined;
    this.recording = false;
    this.startOperation = this.startInternal(context, generation, onPCM, onFailure);
    try {
      await this.startOperation;
    } finally {
      this.startOperation = undefined;
    }
  }

  async stop(): Promise<void> {
    if (this.stopOperation) return this.stopOperation;
    this.stopping = true;
    this.recording = false;
    if (this.startOperation) await this.startOperation.catch(() => undefined);
    if (this.stopOperation) return this.stopOperation;
    this.stopOperation = this.stopInternal();
    try {
      await this.stopOperation;
    } finally {
      this.stopOperation = undefined;
    }
  }

  async shutdown(): Promise<void> {
    this.closing = true;
    await this.stop();
  }

  private async startInternal(context: common.UIAbilityContext, generation: number, onPCM: (buffer: ArrayBuffer) => void,
    onFailure?: (message: string) => void): Promise<void> {
    let capturer: audio.AudioCapturer | undefined;
    try {
      this.ensureNotClosing();
      capturer = await audio.createAudioCapturer({
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
          channels: audio.AudioChannel.CHANNEL_1,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        capturerInfo: {
          source: audio.SourceType.SOURCE_TYPE_MIC,
          capturerFlags: 0
        }
      });
      this.capturer = capturer;
      this.ensureNotClosing();
      if (this.stopping) return;
      const currentCapturer = capturer;
      const listeners: CaptureListeners = {
        capturer: currentCapturer,
        readData: (buffer: ArrayBuffer): void => {
          if (this.isCurrent(currentCapturer, generation) && this.recording && !this.stopping && !this.closing) {
            onPCM(buffer);
          }
        },
        stateChange: (state: audio.AudioState): void => {
          if (!this.isCurrent(currentCapturer, generation) || this.stopping || this.closing) {
            return;
          }
          if (state === audio.AudioState.STATE_STOPPED || state === audio.AudioState.STATE_PAUSED) {
            this.handleInterruption(currentCapturer, generation, 'Audio capture interrupted (state ' + state + ').',
              onFailure);
          }
        },
        audioInterrupt: (event: audio.InterruptEvent): void => {
          if (!this.isCurrent(currentCapturer, generation) || this.stopping || this.closing) {
            return;
          }
          if (event.eventType === audio.InterruptType.INTERRUPT_TYPE_BEGIN &&
            (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
              event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP ||
              event.hintType === audio.InterruptHint.INTERRUPT_HINT_MUTE)) {
            this.handleInterruption(currentCapturer, generation, 'Microphone interrupted (hint ' + event.hintType + ').',
              onFailure);
          }
        }
      };
      this.listeners = listeners;
      this.ensureNotClosing();
      capturer.on('readData', listeners.readData);
      capturer.on('stateChange', listeners.stateChange);
      capturer.on('audioInterrupt', listeners.audioInterrupt);
      await capturer.start();
      this.ensureNotClosing();

      if (this.interruption) {
        throw new Error('Audio capture was interrupted during startup: ' + this.interruption);
      }
      if (capturer.state !== audio.AudioState.STATE_RUNNING) {
        throw new Error('Audio capture was interrupted during startup');
      }
      if (this.stopping) return;
      const recordingWant = await wantAgent.getWantAgent({
        wants: [{ bundleName: context.abilityInfo.bundleName, abilityName: 'BootstrapAbility' }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 1,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      this.ensureNotClosing();
      if (this.interruption) throw new Error(this.interruption);
      if (this.stopping) return;
      const onTaskCancelled = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
        if (!this.isCurrent(currentCapturer, generation) || info.id !== this.backgroundTaskId) return;
        this.backgroundTaskId = undefined;
        this.handleInterruption(currentCapturer, generation,
          'Background recording cancelled (reason ' + info.reason + ').', onFailure);
      };
      backgroundTaskManager.on('continuousTaskCancel', onTaskCancelled);
      this.onTaskCancelled = onTaskCancelled;
      this.backgroundOwner = context;
      const task = await backgroundTaskManager.startBackgroundRunning(context, ['audioRecording'], recordingWant);
      this.backgroundTaskId = task.continuousTaskId;
      this.ensureNotClosing();
      if (this.interruption) throw new Error(this.interruption);
      if (!this.stopping) this.recording = true;
    } catch (error) {
      this.recording = false;
      this.stopping = true;
      let cleanupMessage: string = '';
      try {
        await this.release(capturer);
      } catch (cleanupError) {
        cleanupMessage = '; cleanup failed: ' + String(cleanupError);
      } finally {
        this.stopping = this.capturer !== undefined || this.onTaskCancelled !== undefined ||
          this.backgroundTaskId !== undefined;
      }
      const details = error as BusinessError;
      const message = 'Audio capture start failed (' + (details.code ?? -1) + '): ' +
        (details.message ?? String(error)) + cleanupMessage;
      throw new Error(message);
    }
  }

  private async stopInternal(): Promise<void> {
    const capturer = this.capturer;
    if (!capturer && this.backgroundTaskId === undefined && !this.onTaskCancelled) {
      this.stopping = false;
      return;
    }

    this.recording = false;
    this.stopping = true;
    try {
      await this.release(capturer);
    } finally {
      this.stopping = this.capturer !== undefined || this.onTaskCancelled !== undefined ||
          this.backgroundTaskId !== undefined;
    }
  }

  private ensureNotClosing(): void {
    if (this.closing) throw new Error('Application is exiting');
  }

  private isCurrent(capturer: audio.AudioCapturer, generation: number): boolean { return this.capturer === capturer && this.generation === generation; }

  private handleInterruption(capturer: audio.AudioCapturer, generation: number, message: string,
    onFailure?: (message: string) => void): void {
    if (!this.isCurrent(capturer, generation) || this.stopping || this.closing) {
      return;
    }
    if (!this.recording) {
      this.interruption = this.interruption ?? message;
      this.stopping = true;
      return;
    }

    this.recording = false;
    this.stopping = true;
    const cleanup = this.stop().catch((error: Error) => {
      // release() may have cleared the capturer before reporting an error.
      if (this.generation === generation && !this.closing) {
        onFailure?.('Audio capture cleanup failed: ' + error.message);
      }
    });
    onFailure?.(message);
    void cleanup;
  }

  private async release(capturer: audio.AudioCapturer | undefined): Promise<void> {
    let failure: Error | undefined;
    if (this.onTaskCancelled) {
      try {
        backgroundTaskManager.off('continuousTaskCancel', this.onTaskCancelled);
        this.onTaskCancelled = undefined;
      } catch (error) {
        failure = error as Error;
      }
    }
    if (capturer) {
      const listeners = this.listeners?.capturer === capturer ? this.listeners : undefined;
      if (listeners) {
        try {
          capturer.off('readData', listeners.readData);
        } catch (error) {
          if (!failure) failure = error as Error;
        }
        try {
          capturer.off('stateChange', listeners.stateChange);
        } catch (error) {
          if (!failure) {
            failure = error as Error;
          }
        }
        try {
          // AudioCapturer only supports type-wide unsubscription for audioInterrupt.
          capturer.off('audioInterrupt');
        } catch (error) {
          if (!failure) {
            failure = error as Error;
          }
        }
      }
      try {
        if (capturer.state === audio.AudioState.STATE_RUNNING ||
          capturer.state === audio.AudioState.STATE_PAUSED) {
          await capturer.stop();
        }
      } catch (error) {
        if (!failure) {
          failure = error as Error;
        }
      }
      try {
        await capturer.release();
        if (this.capturer === capturer) {
          this.capturer = undefined;
          this.listeners = undefined;
          this.recording = false;
          this.interruption = undefined;
        }
      } catch (error) {
        if (!failure) {
          failure = error as Error;
        }
      }
    }
    if (this.backgroundTaskId !== undefined && this.backgroundOwner) {
      try {
        await backgroundTaskManager.stopBackgroundRunning(this.backgroundOwner, this.backgroundTaskId);
        this.backgroundTaskId = undefined;
      } catch (error) {
        if (!failure) failure = error as Error;
      }
    }
    if (this.backgroundTaskId === undefined && !this.onTaskCancelled) this.backgroundOwner = undefined;
    if (failure) {
      throw failure;
    }
  }
}

export const audioCapture: AudioCapture = new AudioCapture();
