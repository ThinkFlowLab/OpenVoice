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
  const context = { abilityInfo: { bundleName: 'dev.openvoice.pc' } }, taskEvents = [], callbacks = new Map();
  const background = {
    on(type, fn) { assert.equal(type, 'continuousTaskCancel'); callbacks.set(type, fn); },
    off(type, fn) { assert.equal(callbacks.get(type), fn); callbacks.delete(type); },
    async startBackgroundRunning(owner, modes, want) {
      assert.equal(owner, context); assert.deepEqual(Array.from(modes), ['audioRecording']);
      assert.equal(want, 'recording want');
      assert.equal(resources.at(-1).state, state.running);
      taskEvents.push('start'); return { continuousTaskId: 101 };
    },
    async stopBackgroundRunning(owner, taskId) { assert.equal(owner, context); assert.equal(taskId, 101); taskEvents.push('stop'); }
  };
  const wantAgent = {
    OperationType: { START_ABILITY: 0 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
    async getWantAgent(options) {
      assert.deepEqual(JSON.parse(JSON.stringify(options)), {
        wants: [{ bundleName: 'dev.openvoice.pc', abilityName: 'BootstrapAbility' }],
        actionType: 0, requestCode: 1, actionFlags: [1]
      });
      return 'recording want';
    }
  };
  const module = { exports: {} };
  vm.runInNewContext(`(function(require, module, exports) { ${js}\n})`, { Error })(name => {
    if (name === '@kit.AbilityKit') return { wantAgent };
    if (name === '@kit.BackgroundTasksKit') return { backgroundTaskManager: background };
    assert.equal(name, '@kit.AudioKit'); return { audio: api };
  }, module, module.exports);
  return { capture: module.exports.audioCapture, api, resources, state, context, background, callbacks, taskEvents };
}

test('coalesced starts own one capturer; PCM delivery, duplicate stop and repeated capture preserve ownership', async () => {
  const h = harness(), buffers = [];
  await Promise.all([h.capture.start(h.context, buffer => buffers.push(buffer)), h.capture.start(h.context, () => assert.fail('duplicate callback'))]);
  assert.equal(h.resources.length, 1);
  const first = h.resources[0], buffer = new ArrayBuffer(32);
  first.listeners.get('readData')(buffer);
  assert.equal(buffers[0], buffer);
  assert.equal(h.capture.isRecording, true);
  await Promise.all([h.capture.stop(), h.capture.stop()]);
  assert.equal(first.stops, 1); assert.equal(first.releases, 1); assert.equal(first.listeners.size, 0);
  await h.capture.start(h.context, () => {});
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
  await assert.rejects(h.capture.start(h.context, () => {}), /microphone unavailable/);
  assert.equal(h.resources[0].releases, 1);
  h.api.createAudioCapturer = create;
  await h.capture.start(h.context, () => {}); await h.capture.stop();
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
  const starting = h.capture.start(h.context, () => {}), closing = h.capture.shutdown();
  const rejected = assert.rejects(starting, /Application is exiting.*cleanup failed/);
  gate.resolve(); await rejected; await closing;
  assert.equal(h.resources[0].starts, 0); assert.equal(h.resources[0].releases, 1);
  await assert.rejects(h.capture.start(h.context, () => {}), /Application is exiting/);
});

test('stop during creation releases without starting and permits a later capture', async () => {
  const h = harness(), create = h.api.createAudioCapturer, gate = deferred();
  h.api.createAudioCapturer = async options => { await gate.promise; return create(options); };
  const starting = h.capture.start(h.context, () => {}), stopping = h.capture.stop();
  gate.resolve();
  await Promise.all([starting, stopping]);
  assert.equal(h.resources[0].starts, 0);
  assert.equal(h.resources[0].releases, 1);
  await h.capture.start(h.context, () => {});
  assert.equal(h.resources[1].starts, 1);
  await h.capture.stop();
});

test('stop waits for pending start; start is rejected while resource release is pending', async () => {
  const h = harness(), create = h.api.createAudioCapturer, startGate = deferred(), releaseGate = deferred();
  h.api.createAudioCapturer = async options => {
    const resource = await create(options), start = resource.start, release = resource.release;
    resource.start = async function() { await startGate.promise; return start.call(this); };
    resource.release = async function() { await releaseGate.promise; return release.call(this); };
    return resource;
  };
  const starting = h.capture.start(h.context, () => {});
  await flush(); // Native start is already pending.
  const stopping = h.capture.stop();
  assert.equal(h.resources[0].releases, 0);
  startGate.resolve(); await starting; await flush();
  await assert.rejects(h.capture.start(h.context, () => {}), /changing state/);
  releaseGate.resolve(); await stopping;
  assert.equal(h.resources[0].releases, 1);
});

for (const type of ['stateChange', 'audioInterrupt']) {
  test(`${type} interruption reports failure and releases capture`, async () => {
    const h = harness(), errors = [];
    await h.capture.start(h.context, () => {}, message => errors.push(message));
    const resource = h.resources[0];
    resource.listeners.get(type)(type === 'stateChange' ? h.state.paused : { eventType: 1, hintType: 2 });
    await flush();
    assert.equal(errors.length, 1); assert.match(errors[0], /interrupted/);
    assert.equal(resource.releases, 1); assert.equal(h.capture.isRecording, false);
  });
}

test('a stop error does not skip release and a failed release remains owned for retry', async () => {
  const h = harness();
  await h.capture.start(h.context, () => {});
  const resource = h.resources[0], release = resource.release;
  resource.stop = async () => { throw new Error('stop failed'); };
  let failedReleaseAttempts = 0;
  resource.release = async () => { failedReleaseAttempts++; throw new Error('release failed'); };
  await assert.rejects(h.capture.stop(), /stop failed/);
  assert.equal(failedReleaseAttempts, 1);
  await assert.rejects(h.capture.start(h.context, () => {}), /released before starting|changing state/);
  resource.stop = async () => { resource.state = h.state.stopped; };
  resource.release = release;
  await h.capture.stop();
  assert.equal(resource.releases, 1);
});

test('stop gates PCM before cleanup, retains failed resources for retry, and gates a pending start', async () => {
  const h = harness(), delivered = [];
  await h.capture.start(h.context, buffer => delivered.push(buffer));
  const resource = h.resources[0], readData = resource.listeners.get('readData');
  const originalOff = resource.off, originalStop = resource.stop, originalRelease = resource.release;
  const offCalls = [];
  let failOff = true, failStop = true, failRelease = true;
  resource.off = function(type, listener) {
    offCalls.push(type);
    if (type === 'readData' && failOff) { failOff = false; throw new Error('read listener detach failed'); }
    return originalOff.call(this, type, listener);
  };
  resource.stop = async function() {
    if (failStop) { failStop = false; throw new Error('stop failed'); }
    return originalStop.call(this);
  };
  resource.release = async function() {
    if (failRelease) { failRelease = false; throw new Error('release failed'); }
    return originalRelease.call(this);
  };

  await assert.rejects(h.capture.shutdown(), /read listener detach failed/);
  assert.deepEqual(offCalls, ['readData', 'stateChange', 'audioInterrupt']);
  assert.equal(h.capture.isRecording, false);
  readData(new ArrayBuffer(64));
  assert.equal(delivered.length, 0);
  resource.off = originalOff;
  await h.capture.stop();
  assert.equal(resource.releases, 1);
  assert.equal(resource.listeners.size, 0);

  const idle = harness();
  await Promise.all([idle.capture.stop(), idle.capture.stop()]);
  await idle.capture.start(idle.context, () => {});
  assert.equal(idle.capture.isRecording, true);
  await idle.capture.stop();

  const pending = harness(), gate = deferred();
  let pendingResource;
  const create = pending.api.createAudioCapturer;
  pending.api.createAudioCapturer = async options => {
    pendingResource = await create(options);
    const start = pendingResource.start;
    pendingResource.start = async function() { await gate.promise; return start.call(this); };
    return pendingResource;
  };
  const pendingDelivered = [];
  const starting = pending.capture.start(pending.context, buffer => pendingDelivered.push(buffer));
  await flush();
  assert.ok(pendingResource);
  const pendingRead = pendingResource.listeners.get('readData');
  const stopping = pending.capture.stop();
  assert.equal(pending.capture.isRecording, false);
  pendingRead(new ArrayBuffer(64));
  assert.equal(pendingDelivered.length, 0);
  gate.resolve();
  await starting;
  await stopping;
  assert.equal(pendingDelivered.length, 0);
  assert.equal(pendingResource.releases, 1);
});

test('callbacks retained from an old capture cannot deliver PCM or interrupt the next capture', async () => {
  const h = harness(), nextBuffers = [];
  await h.capture.start(h.context, () => {});
  const first = h.resources[0];
  const oldRead = first.listeners.get('readData');
  const oldState = first.listeners.get('stateChange');
  const oldInterrupt = first.listeners.get('audioInterrupt');
  await h.capture.stop();

  await h.capture.start(h.context, buffer => nextBuffers.push(buffer));
  const second = h.resources[1];
  oldRead(new ArrayBuffer(64));
  oldState(h.state.paused);
  oldInterrupt({ eventType: 1, hintType: 2 });
  await flush();

  assert.equal(nextBuffers.length, 0);
  assert.equal(second.releases, 0);
  assert.equal(h.capture.isRecording, true);
  second.listeners.get('readData')(new ArrayBuffer(32));
  assert.equal(nextBuffers.length, 1);
  await h.capture.stop();
  assert.equal(second.releases, 1);
});

test('running interruption marks capture stopped before notifying and rejects reentrant start once', async () => {
  const h = harness(), failures = [];
  let retry;
  await h.capture.start(h.context, () => {}, message => {
    failures.push(message);
    assert.equal(h.capture.isRecording, false);
    retry = h.capture.start(h.context, () => {});
  });
  const resource = h.resources[0];
  const interrupt = resource.listeners.get('audioInterrupt');
  const stateChange = resource.listeners.get('stateChange');
  interrupt({ eventType: 1, hintType: 2 });
  interrupt({ eventType: 1, hintType: 3 });
  stateChange(h.state.paused);

  assert.ok(retry);
  await assert.rejects(retry, /already changing state/);
  await flush();
  assert.equal(failures.length, 1);
  assert.equal(h.capture.isRecording, false);
  assert.equal(resource.releases, 1);
});

test('late interruption cleanup failure cannot stop the next capture', async () => {
  const h = harness(), messages = [], retried = deferred();
  const stop = h.capture.stop.bind(h.capture);
  let staleStop;
  await h.capture.start(h.context, () => {}, message => {
    messages.push(message);
    if (message.includes('cleanup failed')) staleStop = stop();
  });
  const first = h.resources[0], off = first.off;
  first.off = function(type, listener) {
    if (type === 'readData') throw new Error('detach failed');
    return off.call(this, type, listener);
  };
  h.capture.stop = () => {
    h.capture.stop = stop;
    const cleanup = stop();
    // Queue a retry at the cleanup boundary before the interruption's error handler.
    void cleanup.catch(() => { retried.resolve(h.capture.start(h.context, () => {})); });
    return cleanup;
  };

  first.listeners.get('audioInterrupt')({ eventType: 1, hintType: 2 });
  await retried.promise;
  await staleStop;
  assert.equal(first.releases, 1);
  assert.equal(h.resources[1].releases, 0);
  assert.equal(h.capture.isRecording, true);
  assert.equal(messages.length, 1);
  await stop();
});

test('shutdown receives the pending interruption cleanup error without notifying the owner again', async () => {
  const h = harness(), messages = [];
  await h.capture.start(h.context, () => {}, message => messages.push(message));
  const resource = h.resources[0], release = resource.release;
  resource.release = async () => { throw new Error('release failed'); };

  resource.listeners.get('audioInterrupt')({ eventType: 1, hintType: 2 });
  await assert.rejects(h.capture.shutdown(), /release failed/);
  assert.equal(messages.length, 1);
  assert.match(messages[0], /interrupted/);
  resource.release = release;
  await h.capture.stop();
  assert.equal(resource.releases, 1);
});

test('startup PAUSED and MUTE interruptions reject start without calling onFailure', async () => {
  for (const kind of ['paused', 'mute']) {
    const h = harness(), failures = [];
    const create = h.api.createAudioCapturer;
    let resource;
    h.api.createAudioCapturer = async options => {
      resource = await create(options);
      resource.start = async function() {
        this.starts++;
        if (kind === 'paused') {
          this.state = h.state.paused;
          this.listeners.get('stateChange')(h.state.paused);
        } else {
          this.state = h.state.running;
          this.listeners.get('audioInterrupt')({ eventType: 1, hintType: 3 });
        }
      };
      return resource;
    };

    await assert.rejects(h.capture.start(h.context, () => {}, message => failures.push(message)),
      /Audio capture was interrupted during startup/);
    assert.equal(failures.length, 0);
    assert.equal(h.capture.isRecording, false);
    assert.equal(resource.releases, 1);
  }
});

test('background task startup failure releases audio/listener and permits retry', async () => {
  const h = harness(), start = h.background.startBackgroundRunning;
  h.background.startBackgroundRunning = async () => { throw new Error('task startup failed'); };
  await assert.rejects(h.capture.start(h.context, () => {}), /task startup failed/);
  assert.equal(h.resources[0].releases, 1); assert.equal(h.callbacks.size, 0);
  h.background.startBackgroundRunning = start;
  await h.capture.start(h.context, () => {}); await h.capture.stop();
  assert.deepEqual(h.taskEvents, ['start', 'stop']); assert.equal(h.callbacks.size, 0);
});

test('only cancellation of the owned task stops capture; cancelled task is not stopped twice', async () => {
  const h = harness(), errors = [];
  await h.capture.start(h.context, () => {}, message => errors.push(message));
  const cancel = h.callbacks.get('continuousTaskCancel');
  cancel({ id: 999, reason: 3 }); await flush();
  assert.equal(h.capture.isRecording, true); assert.equal(errors.length, 0);
  cancel({ id: 101, reason: 3 }); await flush();
  assert.equal(h.capture.isRecording, false); assert.equal(h.resources[0].releases, 1);
  assert.match(errors[0], /Background recording cancelled/);
  assert.deepEqual(h.taskEvents, ['start']); assert.equal(h.callbacks.size, 0);
});

test('shutdown during background startup reaps both audio and the task when startup returns', async () => {
  const h = harness(), gate = deferred(), start = h.background.startBackgroundRunning;
  h.background.startBackgroundRunning = async (...args) => { await gate.promise; return start(...args); };
  const opening = h.capture.start(h.context, () => {});
  await flush();
  const closing = h.capture.shutdown(), rejected = assert.rejects(opening, /Application is exiting/);
  gate.resolve(); await rejected; await closing;
  assert.deepEqual(h.taskEvents, ['start', 'stop']); assert.equal(h.resources[0].releases, 1);
  assert.equal(h.callbacks.size, 0);
});

for (const operation of ['off', 'stopBackgroundRunning']) {
  test(`failed ${operation} still releases audio and retains only cleanup requiring retry`, async () => {
    const h = harness();
    await h.capture.start(h.context, () => {});
    const original = h.background[operation];
    h.background[operation] = () => { throw new Error(operation + ' failed'); };
    await assert.rejects(h.capture.stop(), new RegExp(operation + ' failed'));
    assert.equal(h.resources[0].releases, 1);
    await assert.rejects(h.capture.start(h.context, () => {}), /changing state/);
    h.background[operation] = original;
    await h.capture.stop();
    assert.equal(h.resources[0].releases, 1); assert.equal(h.callbacks.size, 0);
    assert.deepEqual(h.taskEvents, ['start', 'stop']);
  });
}


test('EntryAbility declares audioRecording and the normal background-running permission', () => {
  const config = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/module.json5'), 'utf8')).module;
  assert.ok(config.requestPermissions.some(item => item.name === 'ohos.permission.KEEP_BACKGROUND_RUNNING'));
  assert.ok(config.abilities.find(item => item.name === 'EntryAbility').backgroundModes.includes('audioRecording'));
});
