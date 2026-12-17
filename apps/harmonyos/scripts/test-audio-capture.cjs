// Real ArkTS capture lifecycle with simulated AudioKit resources; no microphone is opened.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/AudioCapture.ets'), 'utf8');
const js = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
}).outputText;
const flush = () => new Promise(resolve => setImmediate(resolve));
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }

function harness() {
  const resources = [], state = { prepared: 0, running: 1, paused: 2, stopped: 3, released: 4 };
  const api = {
    AudioState: { STATE_RUNNING: state.running, STATE_PAUSED: state.paused, STATE_STOPPED: state.stopped },
    AudioSamplingRate: { SAMPLE_RATE_16000: 16000 }, AudioChannel: { CHANNEL_1: 1 },
    AudioSampleFormat: { SAMPLE_FORMAT_S16LE: 16 }, AudioEncodingType: { ENCODING_TYPE_RAW: 0 },
    SourceType: { SOURCE_TYPE_MIC: 0 }, InterruptType: { INTERRUPT_TYPE_BEGIN: 1 },
    InterruptHint: { INTERRUPT_HINT_PAUSE: 1, INTERRUPT_HINT_STOP: 2, INTERRUPT_HINT_MUTE: 3 },
    async createAudioCapturer(options) {
      assert.deepEqual(JSON.parse(JSON.stringify(options)), {
        streamInfo: { samplingRate: 16000, channels: 1, sampleFormat: 16, encodingType: 0 },
        capturerInfo: { source: 0, capturerFlags: 0 }
      });
      const resource = {
        state: state.prepared, listeners: new Map(), starts: 0, stops: 0, releases: 0,
        on(type, fn) { this.listeners.set(type, fn); },
        off(type, fn) { if (fn && this.listeners.has(type)) assert.equal(this.listeners.get(type), fn); this.listeners.delete(type); },
        async start() { this.starts++; this.state = state.running; },
        async stop() { this.stops++; this.state = state.stopped; },
        async release() { this.releases++; this.state = state.released; this.listeners.clear(); }
      };
      resources.push(resource);
      return resource;
    }
  };
  const module = { exports: {} };
  vm.runInNewContext(`(function(require, module, exports) { ${js}\n})`, { Error })(name => {
    assert.equal(name, '@kit.AudioKit'); return { audio: api };
  }, module, module.exports);
  return { capture: module.exports.audioCapture, api, resources, state };
}

test('coalesced starts own one capturer; PCM delivery, duplicate stop and repeated capture preserve ownership', async () => {
  const h = harness(), buffers = [];
  await Promise.all([h.capture.start(buffer => buffers.push(buffer)), h.capture.start(() => assert.fail('duplicate callback'))]);
  assert.equal(h.resources.length, 1);
  const first = h.resources[0], buffer = new ArrayBuffer(32);
  first.listeners.get('readData')(buffer);
  assert.equal(buffers[0], buffer);
  assert.equal(h.capture.isRecording, true);
  await Promise.all([h.capture.stop(), h.capture.stop()]);
  assert.equal(first.stops, 1); assert.equal(first.releases, 1); assert.equal(first.listeners.size, 0);
  await h.capture.start(() => {});
  await h.capture.stop();
  assert.equal(h.resources.length, 2); assert.equal(h.resources[1].releases, 1);
});

test('start failure releases the created resource and permits a new capture', async () => {
  const h = harness(), create = h.api.createAudioCapturer;
  h.api.createAudioCapturer = async options => {
    const resource = await create(options);
    resource.start = async () => { throw new Error('microphone unavailable'); };
    return resource;
  };
  await assert.rejects(h.capture.start(() => {}), /microphone unavailable/);
  assert.equal(h.resources[0].releases, 1);
  h.api.createAudioCapturer = create;
  await h.capture.start(() => {}); await h.capture.stop();
  assert.equal(h.resources[1].releases, 1);
});

test('shutdown during creation retains ownership even if initial cleanup fails, then retries release', async () => {
  const h = harness(), create = h.api.createAudioCapturer, gate = deferred();
  h.api.createAudioCapturer = async options => {
    const resource = await create(options), release = resource.release;
    let failed = false;
    resource.release = async function() {
      if (!failed) { failed = true; throw new Error('release temporarily failed'); }
      return release.call(this);
    };
    await gate.promise; return resource;
  };
  const starting = h.capture.start(() => {}), closing = h.capture.shutdown();
  const rejected = assert.rejects(starting, /Application is exiting.*cleanup failed/);
  gate.resolve(); await rejected; await closing;
  assert.equal(h.resources[0].starts, 0); assert.equal(h.resources[0].releases, 1);
  await assert.rejects(h.capture.start(() => {}), /Application is exiting/);
});

test('stop waits for pending start; start is rejected while resource release is pending', async () => {
  const h = harness(), create = h.api.createAudioCapturer, startGate = deferred(), releaseGate = deferred();
  h.api.createAudioCapturer = async options => {
    const resource = await create(options), start = resource.start, release = resource.release;
    resource.start = async function() { await startGate.promise; return start.call(this); };
    resource.release = async function() { await releaseGate.promise; return release.call(this); };
    return resource;
  };
  const starting = h.capture.start(() => {}), stopping = h.capture.stop();
  await flush(); assert.equal(h.resources[0].releases, 0);
  startGate.resolve(); await starting; await flush();
  await assert.rejects(h.capture.start(() => {}), /changing state/);
  releaseGate.resolve(); await stopping;
  assert.equal(h.resources[0].releases, 1);
});

for (const type of ['stateChange', 'audioInterrupt']) {
  test(`${type} interruption reports failure and releases capture`, async () => {
    const h = harness(), errors = [];
    await h.capture.start(() => {}, message => errors.push(message));
    const resource = h.resources[0];
    resource.listeners.get(type)(type === 'stateChange' ? h.state.paused : { eventType: 1, hintType: 2 });
    await flush();
    assert.equal(errors.length, 1); assert.match(errors[0], /interrupted/);
    assert.equal(resource.releases, 1); assert.equal(h.capture.isRecording, false);
  });
}

test('a stop error does not skip release and a failed release remains owned for retry', async () => {
  const h = harness();
  await h.capture.start(() => {});
  const resource = h.resources[0], release = resource.release;
  resource.stop = async () => { throw new Error('stop failed'); };
  let failedReleaseAttempts = 0;
  resource.release = async () => { failedReleaseAttempts++; throw new Error('release failed'); };
  await assert.rejects(h.capture.stop(), /stop failed/);
  assert.equal(failedReleaseAttempts, 1);
  await assert.rejects(h.capture.start(() => {}), /released before starting|changing state/);
  resource.stop = async () => { resource.state = h.state.stopped; };
  resource.release = release;
  await h.capture.stop();
  assert.equal(resource.releases, 1);
});
