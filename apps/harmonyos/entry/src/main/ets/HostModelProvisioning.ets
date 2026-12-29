import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LOG_DOMAIN, LOG_TAG } from './BuildInfo';

export const HOST_DIR_NAME: string = 'host';
export const CONFIG_FILE_NAME: string = 'config.json';

export interface ModelFile {
  key: string;
  name: string;
  fileName: string;
}

// Required model files, matching the full HarmonyOS branch's HostRuntime
// model config (context.filesDir + fileName).
export const REQUIRED_MODEL_FILES: ModelFile[] = [
  { key: 'asr', name: 'ASR model', fileName: 'Qwen3-ASR-1.7B-Q8_0.gguf' },
  {
    key: 'encoder',
    name: 'ASR projector',
    fileName: 'mmproj-Qwen3-ASR-1.7B-Q8_0.gguf'
  },
  { key: 'llm', name: 'LLM model', fileName: 'verified-Qwen3-4B-Instruct-2507-Q4_K_M.gguf' }
];

export interface ProvisioningResult {
  ok: boolean;
  missing: string[];          // model keys that are missing
  missingPaths: string[];     // absolute paths of missing files
  message: string;            // human-readable diagnostic
}

export function modelDir(baseDir: string): string {
  return baseDir + '/' + HOST_DIR_NAME;
}

export function configPath(baseDir: string): string {
  return modelDir(baseDir) + '/' + CONFIG_FILE_NAME;
}

export function modelPath(baseDir: string, fileName: string): string {
  // Model files live next to the host directory, i.e. baseDir + fileName
  // (matching HostRuntime.launch: context.filesDir + fileName).
  return baseDir + '/' + fileName;
}

export function checkModelFiles(baseDir: string, configuredPaths?: string[]): ProvisioningResult {
  const missing: string[] = [];
  const missingPaths: string[] = [];
  for (let i = 0; i < REQUIRED_MODEL_FILES.length; ++i) {
    const mf = REQUIRED_MODEL_FILES[i];
    const configured = configuredPaths ? configuredPaths[i] : undefined;
    if (configuredPaths && (typeof configured !== 'string' || !configured.length)) {
      throw new Error('Invalid ' + mf.key + ' path in host/config.json');
    }
    const path = configured === undefined ? modelPath(baseDir, mf.fileName) :
      configured.startsWith('/') ? configured : modelPath(modelDir(baseDir), configured);
    try {
      if (!fileIo.accessSync(path)) {
        missing.push(mf.key);
        missingPaths.push(path);
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Model file check failed for %{public}s: %{public}s',
        mf.fileName, String(error));
      missing.push(mf.key);
      missingPaths.push(path);
    }
  }
  const ok = missing.length === 0;
  const message = ok
    ? 'All required model files are present.'
    : 'Missing model files: ' + missing.join(', ');
  return { ok, missing, missingPaths, message };
}

export function requireModelFiles(baseDir: string, configuredPaths?: string[]): void {
  const result = checkModelFiles(baseDir, configuredPaths);
  if (!result.ok) {
    throw new Error('Host model files not deployed. ' + describeMissing(result));
  }
}

export function describeMissing(result: ProvisioningResult): string {
  if (result.ok) { return 'No missing model files.'; }
  const lines = result.missing.map((key, i) => {
    const mf = REQUIRED_MODEL_FILES.find((m) => m.key === key);
    const path = result.missingPaths[i] ?? '';
    return '- ' + (mf?.name ?? key) + ' (' + path + ')';
  });
  return 'Missing model files:\n' + lines.join('\n');
}
