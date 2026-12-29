import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import runtime from 'libhostruntime.so';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LOG_DOMAIN, LOG_TAG } from './BuildInfo';
import { configPath, modelDir, modelPath, REQUIRED_MODEL_FILES, requireModelFiles } from './HostModelProvisioning';

interface ModelConfig {
  asr: string;
  encoder: string;
  llm: string;
  threads: number;
}

interface BackendHealth { ok: boolean; }
interface HostBackends { asr: BackendHealth; llm: BackendHealth; }
interface HostHealth { status: string; backends: HostBackends; }

// Lifecycle only. Microphone and text insertion remain independent of the Host.
class HostRuntime {
  onStateChange: (() => void) | undefined;
  private preparing: boolean = false;
  private cancelled: boolean = false;
  private context: common.UIAbilityContext | undefined;
  private timer: number = -1;
  private wanted: boolean = false;
  private checking: boolean = false;
  private generation: number = 0;
  private loadingSince: number = 0;
  private restartAt: number = 0;
  private exits: number[] = [];
  private state: string = 'stopped';

  initialize(context: common.UIAbilityContext): void {
    this.context = context;
    AppStorage.setOrCreate('hostState', this.state);
    AppStorage.setOrCreate('hostMessage', 'Local Host is stopped.');
    if (this.timer >= 0) { return; }
    this.timer = setInterval(() => {
      void this.poll().catch((error: Error) => this.fail(error.message));
    }, 1000);
    void this.start(context).catch((error: Error) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Host startup: %{public}s', error.message);
    });
  }

  get isReady(): boolean { return this.state === 'ready' && runtime.hostStatus().pid > 0; }

  private setState(state: string, message: string): void {
    this.state = state;
    AppStorage.setOrCreate('hostState', state);
    AppStorage.setOrCreate('hostMessage', message);
    this.onStateChange?.();
  }

  private fail(message: string): void {
    this.wanted = false;
    this.cancelled = true;
    this.restartAt = 0;
    ++this.generation;
    runtime.stopHost();
    this.setState('failed', message + ' See runtime logs; retry after correcting the problem.');
  }

  private recover(code: number): void {
    const now = Date.now();
    this.exits = this.exits.filter((time: number) => now - time < 60000);
    this.exits.push(now);
    if (this.exits.length >= 3) {
      this.fail('Local Host repeatedly exited (code ' + code.toString() + ').');
      return;
    }
    this.restartAt = now + 1000;
    this.setState('loading', 'Host exited (code ' + code.toString() + '). Restarting…');
  }

  private async poll(): Promise<void> {
    if (this.preparing || this.checking) { return; }
    const native = runtime.hostStatus();
    if (!this.wanted) {
      if (this.state === 'stopping' && native.pid === 0) {
        this.setState('stopped', 'Local Host stopped.');
      }
      return;
    }
    if (native.pid === 0) {
      if (this.restartAt === 0) { this.recover(native.exitCode); return; }
      if (Date.now() < this.restartAt || !this.context) { return; }
      this.restartAt = 0;
      await this.launch(this.context);
      return;
    }
    if (this.state !== 'loading') { return; }
    if (Date.now() - this.loadingSince > 180000) {
      this.fail('Local Host/model loading timed out.');
      return;
    }
    const generation = this.generation;
    const request = http.createHttp();
    this.checking = true;
    let response: http.HttpResponse;
    try {
      response = await request.request('http://127.0.0.1:8765/v1/health', {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING,
        usingProxy: false, connectTimeout: 1000, readTimeout: 4000
      });
    } catch (error) {
      // The HTTP service appears only after both model workers are loaded.
      return;
    } finally {
      request.destroy();
      this.checking = false;
    }
    if (generation !== this.generation || !this.wanted || runtime.hostStatus().pid !== native.pid) { return; }
    if (response.responseCode !== 200 || typeof response.result !== 'string') { return; }
    const health = JSON.parse(response.result) as HostHealth;
    if (health.status === 'ok' && health.backends?.asr?.ok && health.backends?.llm?.ok) {
      this.setState('ready', 'Ready · ASR and text model are resident on this PC.');
    }
  }

  async start(context: common.UIAbilityContext): Promise<number> {
    this.exits = [];
    return this.launch(context);
  }

  private async launch(context: common.UIAbilityContext): Promise<number> {
    if (this.preparing || runtime.hostStatus().pid > 0) {
      throw new Error('Local Host is already starting or running.');
    }
    this.preparing = true;
    this.cancelled = false;
    this.wanted = true;
    this.context = context;
    ++this.generation;
    this.setState('preparing', 'Preparing local Host…');
    try {
      const directory = modelDir(context.filesDir);
      const payload = directory + '/runtime';
      if (!fileIo.accessSync(directory)) {
        fileIo.mkdirSync(directory, true);
      }
      const config = configPath(context.filesDir);
      if (!fileIo.accessSync(config)) {
        const modelConfig: ModelConfig = {
          asr: modelPath(context.filesDir, REQUIRED_MODEL_FILES[0].fileName),
          encoder: modelPath(context.filesDir, REQUIRED_MODEL_FILES[1].fileName),
          llm: modelPath(context.filesDir, REQUIRED_MODEL_FILES[2].fileName),
          threads: 8
        };
        const settings = fileIo.openSync(config,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
        try {
          fileIo.writeSync(settings.fd, JSON.stringify(modelConfig, null, 2));
        } finally {
          fileIo.closeSync(settings);
        }
      }
      const models = JSON.parse(fileIo.readTextSync(config)) as ModelConfig;
      requireModelFiles(context.filesDir, [models.asr, models.encoder, models.llm]);
      const bytes = await context.resourceManager.getRawFileContent('host-runtime.zip');
      const zip = context.cacheDir + '/host-runtime.zip';
      const file = fileIo.openSync(zip, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, bytes.buffer);
      } finally {
        fileIo.closeSync(file);
      }
      // All executable code stays in signed HAP libs, never extracted to app data.
      if (fileIo.accessSync(payload)) {
        fileIo.rmdirSync(payload);
      }
      fileIo.mkdirSync(payload, true);
      try {
        await zlib.decompressFile(zip, payload);
      } finally {
        fileIo.unlinkSync(zip);
      }
      if (this.cancelled) throw new Error('Host startup was cancelled.');
      const pid = runtime.startHost(directory, payload);
      this.loadingSince = Date.now();
      this.setState('loading', 'Loading ASR and text model…');
      return pid;
    } catch (error) {
      if (this.wanted) { this.fail(error instanceof Error ? error.message : String(error)); }
      throw error as Error;
    } finally {
      this.preparing = false;
    }
  }

  stop(): void {
    this.wanted = false;
    this.cancelled = true;
    this.restartAt = 0;
    ++this.generation;
    runtime.stopHost();
    this.setState(runtime.hostStatus().pid > 0 || this.preparing ? 'stopping' : 'stopped', 'Local Host stopped by user.');
  }

  shutdown(): void {
    this.stop();
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    this.context = undefined;
  }
}

export const hostRuntime: HostRuntime = new HostRuntime();
