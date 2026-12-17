import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';

class AudioCapture {
  private capturer: audio.AudioCapturer | undefined;
  private stopping: boolean = false;
  private closing: boolean = false;
  private startOperation: Promise<void> | undefined;
  private stopOperation: Promise<void> | undefined;
  private onPCM: ((buffer: ArrayBuffer) => void) | undefined;
  private onFailure: ((message: string) => void) | undefined;

  get isRecording(): boolean {
    return this.capturer?.state === audio.AudioState.STATE_RUNNING && !this.stopping;
  }

  async start(onPCM: (buffer: ArrayBuffer) => void,
    onFailure?: (message: string) => void): Promise<void> {
    if (this.closing) {
      throw new Error('Application is exiting');
    }
    if (this.startOperation) {
      return this.startOperation;
    }
    if (this.stopOperation) {
      throw new Error('Audio capture is already changing state');
    }
    if (this.isRecording) {
      return;
    }
    if (this.capturer) {
      throw new Error('Previous audio capture must be released before starting');
    }

    this.onPCM = onPCM;
    this.onFailure = onFailure;
    this.startOperation = this.startInternal();
    try {
      await this.startOperation;
    } finally {
      this.startOperation = undefined;
    }
  }

  async stop(): Promise<void> {
    if (this.startOperation) {
      await this.startOperation.catch(() => undefined);
    }
    if (this.stopOperation) {
      return this.stopOperation;
    }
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

  private async startInternal(): Promise<void> {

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
      capturer.on('readData', this.onReadData);
      capturer.on('stateChange', this.onStateChange);
      capturer.on('audioInterrupt', this.onAudioInterrupt);
      await capturer.start();
      this.ensureNotClosing();

      if (capturer.state !== audio.AudioState.STATE_RUNNING) {
        throw new Error('Audio capture was interrupted during startup');
      }
    } catch (error) {
      this.stopping = true;
      let cleanupMessage: string = '';
      try {
        await this.release(capturer);
      } catch (cleanupError) {
        cleanupMessage = `; cleanup failed: ${String(cleanupError)}`;
      } finally {
        this.stopping = this.capturer !== undefined;
      }
      const details = error as BusinessError;
      const message = `Audio capture start failed (${details.code ?? -1}): ${details.message ?? String(error)}${cleanupMessage}`;
      throw new Error(message);
    }
  }

  private async stopInternal(): Promise<void> {
    const capturer = this.capturer;
    if (!capturer) {
      return;
    }

    this.stopping = true;
    try {
      await this.release(capturer);
    } finally {
      this.stopping = this.capturer !== undefined;
    }
  }

  private ensureNotClosing(): void {
    if (this.closing) {
      throw new Error('Application is exiting');
    }
  }

  private readonly onReadData = (buffer: ArrayBuffer): void => {
    this.onPCM?.(buffer);
  };

  private readonly onStateChange = (state: audio.AudioState): void => {
    if ((state === audio.AudioState.STATE_STOPPED || state === audio.AudioState.STATE_PAUSED) &&
      this.capturer && !this.stopping) {
      void this.handleInterruption(`Audio capture interrupted (state ${state}).`);
    }
  };

  private readonly onAudioInterrupt = (event: audio.InterruptEvent): void => {
    if (!this.stopping && event.eventType === audio.InterruptType.INTERRUPT_TYPE_BEGIN &&
      (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
        event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP ||
        event.hintType === audio.InterruptHint.INTERRUPT_HINT_MUTE)) {
      void this.handleInterruption(`Microphone interrupted (hint ${event.hintType}).`);
    }
  };

  private async handleInterruption(message: string): Promise<void> {
    const onFailure = this.onFailure;
    onFailure?.(message);
    try {
      await this.stop();
    } catch (error) {
      onFailure?.('Audio capture cleanup failed: ' + String(error));
    }
  }

  private async release(capturer: audio.AudioCapturer | undefined): Promise<void> {
    let failure: Error | undefined;
    if (capturer) {
      try {
        capturer.off('readData', this.onReadData);
        capturer.off('stateChange', this.onStateChange);
        capturer.off('audioInterrupt');
      } catch (error) {
        failure = error as Error;
      }
      try {
        if (capturer.state === audio.AudioState.STATE_RUNNING ||
          capturer.state === audio.AudioState.STATE_PAUSED) {
          await capturer.stop();
        }
      } catch (error) {
        failure = error as Error;
      }
      try {
        await capturer.release();
        if (this.capturer === capturer) {
          this.capturer = undefined;
        }
      } catch (error) {
        if (!failure) {
          failure = error as Error;
        }
      }
    }

    if (!this.capturer) {
      this.onPCM = undefined;
      this.onFailure = undefined;
    }
    if (failure) {
      throw failure;
    }
  }
}

export const audioCapture: AudioCapture = new AudioCapture();
