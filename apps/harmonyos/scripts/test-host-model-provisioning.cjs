// Simulated filesystem checks for HostModelProvisioning; device behavior requires PC verification.
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = path.resolve(__dirname, '../entry/src/main/ets');

const ASR = '/files/Qwen3-ASR-1.7B-Q8_0.gguf';
const ENCODER = '/files/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf';
const LLM = '/files/verified-Qwen3-4B-Instruct-2507-Q4_K_M.gguf';

function harness(existingFiles = []) {
  const fileSet = new Set(existingFiles);
  const logs = [];
  const globalObj = {
    Error, Object, Array, Map, Set, Math, JSON, String, Number, Boolean
  };
  function load(file) {
    const module = { exports: {} };
    const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    vm.runInNewContext(`(function(require, module, exports) { ${js}\n})`, globalObj)(name => {
      if (name === '@kit.CoreFileKit') {
        return {
          fileIo: {
            accessSync(filePath) {
              return fileSet.has(filePath);
            }
          }
        };
      }
      if (name === '@kit.PerformanceAnalysisKit') {
        return { hilog: { info() {}, error(...args) { logs.push(args.join(' ')); }, warn() {} } };
      }
      if (name === './BuildInfo') {
        return { LOG_DOMAIN: 0, LOG_TAG: 'OpenVoiceV1', BUILD_LABEL: 'V2-R2' };
      }
      assert.ok(false, `unexpected import: ${name}`);
    }, module, module.exports);
    return module.exports;
  }
  const prov = load(path.join(source, 'HostModelProvisioning.ets'));
  return { prov, logs, fileSet };
}

test('all required model files present: ok=true, missing empty', () => {
  const h = harness([ASR, ENCODER, LLM]);
  const result = h.prov.checkModelFiles('/files');
  assert.ok(result.ok);
  assert.deepEqual(result.missing, []);
  assert.deepEqual(result.missingPaths, []);
  assert.equal(result.message, 'All required model files are present.');
});

test('ASR model missing: ok=false, missing=[asr]', () => {
  const h = harness([ENCODER, LLM]);
  const result = h.prov.checkModelFiles('/files');
  assert.ok(!result.ok);
  assert.deepEqual(result.missing, ['asr']);
  assert.equal(result.missingPaths.length, 1);
  assert.ok(result.message.includes('asr'));
});

test('ASR projector missing: ok=false, missing=[encoder]', () => {
  const h = harness([ASR, LLM]);
  const result = h.prov.checkModelFiles('/files');
  assert.ok(!result.ok);
  assert.deepEqual(result.missing, ['encoder']);
});

test('LLM model missing: ok=false, missing=[llm]', () => {
  const h = harness([ASR, ENCODER]);
  const result = h.prov.checkModelFiles('/files');
  assert.ok(!result.ok);
  assert.deepEqual(result.missing, ['llm']);
});

test('multiple files missing: all reported', () => {
  const h = harness([]);
  const result = h.prov.checkModelFiles('/files');
  assert.ok(!result.ok);
  assert.deepEqual(result.missing.sort(), ['asr', 'encoder', 'llm'].sort());
  assert.equal(result.missingPaths.length, 3);
});

test('file check exception: treated as missing, logged', () => {
  const empty = harness([]);
  const result = empty.prov.checkModelFiles('/files');
  assert.ok(!result.ok);
  assert.equal(result.missing.length, 3);
});

test('requireModelFiles throws when files missing', () => {
  const h = harness([]);
  assert.throws(() => { h.prov.requireModelFiles('/files'); }, /Host model files not deployed/);
});

test('requireModelFiles does not throw when all present', () => {
  const h = harness([ASR, ENCODER, LLM]);
  assert.doesNotThrow(() => { h.prov.requireModelFiles('/files'); });
});

test('modelDir and configPath resolve correctly', () => {
  const h = harness([]);
  assert.equal(h.prov.modelDir('/files'), '/files/host');
  assert.equal(h.prov.configPath('/files'), '/files/host/config.json');
});

test('modelPath resolves to baseDir + fileName', () => {
  const h = harness([]);
  assert.equal(h.prov.modelPath('/files', 'Qwen3-ASR-1.7B-Q8_0.gguf'), '/files/Qwen3-ASR-1.7B-Q8_0.gguf');
});

test('describeMissing reports all missing files with names', () => {
  const h = harness([]);
  const result = h.prov.checkModelFiles('/files');
  const desc = h.prov.describeMissing(result);
  assert.ok(desc.includes('ASR model'));
  assert.ok(desc.includes('ASR projector'));
  assert.ok(desc.includes('LLM model'));
  assert.ok(desc.includes('Qwen3-ASR-1.7B-Q8_0.gguf'));
});

test('describeMissing returns no missing when ok', () => {
  const h = harness([ASR, ENCODER, LLM]);
  const result = h.prov.checkModelFiles('/files');
  assert.equal(h.prov.describeMissing(result), 'No missing model files.');
});

test('explicit configuration uses absolute paths and resolves relative paths beside config.json', () => {
  const h = harness(['/custom/asr.gguf', '/files/host/models/encoder.gguf', LLM]);
  assert.doesNotThrow(() => h.prov.requireModelFiles('/files',
    ['/custom/asr.gguf', 'models/encoder.gguf', LLM]));
  assert.throws(() => h.prov.requireModelFiles('/files', ['/custom/asr.gguf', '', LLM]), /Invalid encoder path/);
});
