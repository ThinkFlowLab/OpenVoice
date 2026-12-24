// Initial audio buffer: captures PCM while the WebSocket is connecting and
// delivers it in order once ready. Mirrors the full HarmonyOS branch's
// DictateSession.sendAudio buffer semantics (16 kHz mono PCM16, 5 s = 160000 B).

export const INITIAL_AUDIO_BUFFER_LIMIT_BYTES: number = 160000;

// 16 kHz * 2 bytes/sample * 1000 ms/s = 32 bytes per millisecond.
export const BYTES_PER_MS: number = 32;

export class InitialAudioBuffer {
  private readonly limit: number;
  private readonly queue: ArrayBuffer[] = [];
  private queuedBytes: number = 0;
  private closed: boolean = false;

  constructor(limit: number = INITIAL_AUDIO_BUFFER_LIMIT_BYTES) {
    this.limit = limit;
  }

  append(buffer: ArrayBuffer): void {
    if (this.closed) { throw new Error('Initial audio buffer is closed'); }
    if (buffer.byteLength % 2 !== 0) {
      throw new Error('Invalid PCM frame size: odd byte length');
    }
    if (this.queuedBytes + buffer.byteLength > this.limit) {
      throw new Error('Initial audio buffer capacity exceeded: five seconds of audio buffered');
    }
    // Copy: the audio capturer owns and reuses the callback buffer.
    const frame = buffer.slice(0);
    this.queue.push(frame);
    this.queuedBytes += frame.byteLength;
  }

  peek(): ArrayBuffer | undefined {
    return this.queue[0];
  }

  take(): ArrayBuffer | undefined {
    const frame = this.queue.shift();
    if (frame !== undefined) { this.queuedBytes -= frame.byteLength; }
    return frame;
  }

  drain(deliver: (frame: ArrayBuffer) => void): void {
    let frame: ArrayBuffer | undefined;
    while ((frame = this.take()) !== undefined) { deliver(frame); }
  }

  getQueuedBytes(): number {
    return this.queuedBytes;
  }

  isEmpty(): boolean {
    return this.queue.length === 0;
  }

  clear(): void {
    this.queue.length = 0;
    this.queuedBytes = 0;
  }

  reset(): void {
    this.clear();
  }

  close(): void {
    this.closed = true;
    this.clear();
  }
}
