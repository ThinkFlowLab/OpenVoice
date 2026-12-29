// Targeted session-ordering checks using DevEco's TypeScript compiler and Node assertions.
// Platform calls are controlled here; these checks do not establish device behavior.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = path.resolve(__dirname, '../entry/src/main/ets');
const flush = () => new Promise(resolve => setImmediate(resolve));
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };

function harness({ connectFails = false, authorized = true, autoReady = true, authorizationQuery = 0, stopFails = false } = {}) {
  const values = new Map([['audioCaptureState', 'idle']]);
  const timers = new Map();
  const sockets = [];
  const pasted = [];
  let input;
  let injectResult = 0;
  let sendGate;
  let clipboardGate;
  let clipboard = 'original clipboard';
  let nextTimer = 0;
  let authorizationCallback, authorizationRequests = 0;
  let visible = false, touchable = false;
  class Socket {
    callbacks = new Map();
    sent = [];
    on(type, fn) { this.callbacks.set(type, fn); }
    off(type) { this.callbacks.delete(type); }
    emit(type, data) { this.callbacks.get(type)?.(undefined, data); }
    event(event) { this.emit('message', JSON.stringify(event)); }
    async connect(url, options) {
      assert.equal(url, 'ws://127.0.0.1:8765/v1/listen');
      assert.equal(options.proxy, 'no-proxy');
      assert.equal(options.supportOriginPort, true);
      if (connectFails) throw new Error('Connection refused');
      queueMicrotask(() => this.emit('open', {}));
      return true;
    }
    async send(data) {
      this.sent.push(data);
      if (autoReady && typeof data === 'string' && JSON.parse(data).type === 'start') {
        queueMicrotask(() => this.event({ type: 'ready', request_id: 'test-request' }));
      }
      if (typeof data !== 'string' && sendGate) await sendGate.promise;
      return true;
    }
    async close() { return true; }
  }
  const dependencies = {
    '@kit.AbilityKit': {},
    '@kit.NetworkKit': { webSocket: { createWebSocket() { const socket = new Socket(); sockets.push(socket); return socket; } } },
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, error() {} } },
    '@kit.BasicServicesKit': { pasteboard: {
      MIMETYPE_TEXT_PLAIN: 'text/plain', ShareOption: { LOCALDEVICE: 0 },
      createData(_type, text) { return { text, getProperty() { return {}; }, setProperty() {} }; },
      getSystemPasteboard() { return { async setData(data) {
        clipboard = data.text;
        if (clipboardGate) await clipboardGate.promise;
      } }; }
    } },
    'libtextinject.so': { default: {
      getInjectionStatus() { return { result: authorizationQuery, status: authorized ? 2 : 0 }; },
      requestInjectionAuthorization(callback) { authorizationCallback = callback; ++authorizationRequests; return 0; },
      injectCtrlV() { if (!injectResult) pasted.push(clipboard); return injectResult; }
    } },
    './entryability/AgentAbility': { async openAgent() {} },
    './AudioCapture': { audioCapture: {
      async refreshPermission() { return true; },
      async start(_context, onPCM) { input = onPCM; values.set('audioCaptureState', 'recording'); },
      async stop() {
        input = undefined;
        values.set('audioCaptureState', 'idle');
        if (stopFails) throw new Error('Audio stop failed');
      }
    } },
    './BuildInfo': { BUILD_LABEL: 'test', LOG_DOMAIN: 0, LOG_TAG: 'test' },
    './HostRuntime': { hostRuntime: { isReady: true } },
    './MicrophonePermission': { async refreshMicrophonePermission() { return true; }, async requestMicrophonePermission() { return true; } },
    '@kit.ArkUI': {}
  };
  const context = vm.createContext({
    console, Set, Map, ArrayBuffer, Promise,
    AppStorage: { get: key => values.get(key), set: (key, value) => values.set(key, value),
      setOrCreate: (key, value) => values.set(key, value) },
    setTimeout(fn, ms) { const id = ++nextTimer; timers.set(id, { fn, ms }); return id; },
    clearTimeout(id) { timers.delete(id); }
  });
  function load(name) {
    const module = { exports: {} };
    const js = ts.transpileModule(fs.readFileSync(path.join(source, name + '.ets'), 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    vm.runInContext(`(function(require, module, exports) { ${js}\n})`, context)(
      name => { assert.ok(name in dependencies, name); return dependencies[name]; }, module, module.exports);
    return module.exports;
  }
  const insertion = load('TextInsertion');
  dependencies['./TextInsertion'] = insertion;
  const overlay = load('OverlayState');
  overlay.setOverlayAbility({ async showAbility() { visible = true; }, async hideAbility() { visible = false; } },
    { isWindowShowing: () => visible, async setWindowTouchable(value) { touchable = value; } });
  dependencies['./OverlayState'] = overlay;
  dependencies['./InitialAudioBuffer'] = load('InitialAudioBuffer');
  dependencies['./ConfirmationDraft'] = load('ConfirmationDraft');
  const api = load('DictateSession');
  api.initializeDictation();
  return { api, insertion, values, sockets, pasted, timers,
    visible: () => visible, touchable: () => touchable,
    async expire(ms) {
      const [id, timer] = [...timers].find(([, x]) => x.ms === ms);
      timers.delete(id); timer.fn(); await flush(); await flush();
    },
    authorize() { authorized = true; authorizationCallback(2); },
    authorizationRequests: () => authorizationRequests,
    setInjectResult: value => { injectResult = value; },
    audio: data => input(data), setSendGate: gate => { sendGate = gate; },
    setClipboardGate: gate => { clipboardGate = gate; }, clipboard: () => clipboard };
}

const final = (utterance, text, request = `request-${utterance}`) => ({
  type: 'final', utterance, result: { request_id: request, text }
});

// The runtime uses the same bundled compiler; only filesystem/network/native calls are controlled.
function runtimeHarness() {
  const values = new Map();
  const intervals = new Map();
  let pid = 0, starts = 0, now = 0, healthGate;
  const deps = {
    '@kit.AbilityKit': {},
    '@kit.CoreFileKit': { fileIo: {
      accessSync() { return true; }, unlinkSync() {}, mkdirSync() {}, rmdirSync() {},
      openSync() { return { fd: 1 }; }, closeSync() {}, writeSync() {}, OpenMode: {},
      readTextSync() { return JSON.stringify({ asr: '/asr', encoder: '/encoder', llm: '/llm', threads: 8 }); }
    } },
    '@kit.BasicServicesKit': { zlib: { async decompressFile() {} } },
    '@kit.PerformanceAnalysisKit': { hilog: { error() {} } },
    './BuildInfo': {},
    './HostModelProvisioning': { modelDir: base => base + '/host', configPath: base => base + '/host/config.json', requireModelFiles() {} },
    'libhostruntime.so': { default: {
      hostStatus() { return { pid, exitCode: 1 }; },
      startHost() { return (pid = ++starts); }, stopHost() { pid = 0; }
    } },
    '@kit.NetworkKit': { http: { RequestMethod: { GET: 'GET' }, HttpDataType: { STRING: 0 },
      createHttp() { return { destroy() {}, async request() {
        if (healthGate) await healthGate.promise;
        return { responseCode: 200, result: JSON.stringify({ status: 'ok', backends: { asr: { ok: true }, llm: { ok: true } } }) };
      } }; }
    } }
  };
  const context = vm.createContext({
    Date: { now: () => now },
    AppStorage: { get: key => values.get(key), setOrCreate: (key, value) => values.set(key, value) },
    setInterval(fn) { intervals.set(1, fn); return 1; }, clearInterval(id) { intervals.delete(id); }
  });
  const module = { exports: {} };
  const js = ts.transpileModule(fs.readFileSync(path.join(source, 'HostRuntime.ets'), 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
  }).outputText;
  vm.runInContext(`(function(require, module, exports) { ${js}\n})`, context)(name => deps[name], module, module.exports);
  const runtime = module.exports.hostRuntime;
  return { runtime, values, starts: () => starts,
    initialize() { runtime.initialize({ filesDir: '/files', cacheDir: '/cache',
      resourceManager: { async getRawFileContent() { return new Uint8Array(1); } } }); },
    crash() { pid = 0; }, gate(value) { healthGate = value; },
    async tick(ms = 0) { now += ms; intervals.get(1)?.(); await flush(); await flush(); }
  };
}

(async () => {
  {
    const h = harness();
    await h.api.requestDictation({}); await flush();
    const s = h.sockets[0];
    const preview = () => h.values.get('dictationPartial');
    s.event({type:'partial', utterance:1, text:'上海'});
    s.event({type:'partial', utterance:1, text:' '});
    s.event({type:'speech_end', utterance:1}); await flush();
    assert.equal(preview(), '上海');
    s.event({type:'speech_start', utterance:2});
    s.event({type:'partial', utterance:2, text:'明天'});
    s.event({type:'transcript', utterance:1, raw:'去上海'});
    s.event(final(1, '去上海。')); await flush();
    assert.equal(preview(), '明天');
    s.event({type:'speech_end', utterance:2});
    s.event({type:'transcript', utterance:2, raw:'明天回家'}); await flush();
    assert.equal(preview(), '明天回家');
    s.event(final(2, '明天回家。')); await flush();
    await h.expire(2000);
    assert.equal(preview(), '');
    assert.deepEqual(h.pasted, ['去上海。', '明天回家。']);
    s.event({type:'partial', utterance:3, text:'noise'});
    s.event({type:'speech_dropped', utterance:3}); await flush();
    assert.equal(preview(), '');
    await h.api.cancelDictation();
    console.log('PASS preview continuity, overlapping segments, feedback expiry and dropped speech');
  }
  {
    const h = harness();
    h.values.set('insertMode', 'afterConfirm');
    await h.api.requestDictation({}); await flush();
    const s = h.sockets[0];
    ['Hello','world','你好','。'].forEach((text,n) => s.event(final(n+1,text)));
    s.event({type:'done'}); await flush();
    assert.equal(h.values.get('draftText'), 'Hello world你好。');
    assert.equal(h.touchable(), true);
    await h.api.requestDictation({}, 'agent');
    assert.equal(h.sockets.length, 1);
    assert.deepEqual(h.pasted, []);
    await Promise.all([h.api.requestDictation({}), h.api.confirmDraft()]);
    assert.deepEqual(h.pasted, ['Hello world你好。']);
    await h.api.requestDictation({}, 'translate'); await flush();
    const tr = h.sockets[1];
    tr.event({type:'final',utterance:1,result:{request_id:'1',raw:'bad',text:'bad',warnings:['translate_failed']}});
    tr.event({type:'final',utterance:2,result:{request_id:'2',raw:'好',text:'OK'}});
    tr.event({type:'done'}); await flush();
    assert.equal(h.values.get('draftText'), 'OK');
    await h.api.cancelDictation(); await h.api.confirmDraft();
    assert.deepEqual(h.pasted, ['Hello world你好。']);
    assert.equal(h.values.get('draftText'), '');
    console.log('PASS draft joining, mode exclusion, single confirmation, translation warning and discard');
  }
  {
    const h = harness({ authorized: false });
    await h.api.requestDictation({}, 'agent'); await flush();
    const s = h.sockets[0];
    assert.equal(JSON.parse(s.sent[0]).options.mode, 'respond');
    s.event({ type: 'transcript', raw: 'Q' });
    for (const text of ['he','llo']) s.event({ type: 'delta', text });
    await flush();
    assert.equal(h.values.get('answerPreview'), 'hello');
    for (let n = 1; n <= 12; n++) {
      const f = final(n, n === 12 ? '' : 'A'+n);
      f.result.raw = 'Q'+n;
      s.event(f); s.event(f);
    }
    s.event({ type: 'done' }); await flush();
    await h.api.requestDictation({}, 'agent'); await flush();
    const next = h.sockets[1];
    const history = JSON.parse(next.sent[0]).options.history;
    assert.equal(history.length, 20);
    assert.equal(history[0].content, 'Q2');
    assert.equal(history[19].content, 'A11');
    h.api.clearConversation(); await flush();
    assert.equal(JSON.parse(next.sent.at(-1)).type, 'reset');
    next.event({type:'final',utterance:1,result:{request_id:'old',raw:'old',text:'old'}});
    next.event({type:'reset'}); await flush();
    await h.api.cancelDictation();
    next.event({ type:'delta', text:'late' }); await flush();
    assert.equal(h.values.get('answers').length, 0);
    assert.equal(h.values.get('answerPreview'), '');
    assert.deepEqual(h.pasted, []);
    console.log('PASS voice Agent without injection, deltas, history limit, reset and cancellation');
  }
  {
    const h = harness({ authorized: false });
    const start = h.api.requestDictation({}, 'translate');
    await flush(); h.authorize(); await start; await flush();
    const s = h.sockets[0];
    assert.deepEqual(JSON.parse(s.sent[0]).options, { mode: 'translate', language: 'auto',
      speed: 'accurate', output_language: 'en', clean_up: true });
    await h.api.requestDictation({});
    assert.equal(h.values.get('dictationState'), 'recording');
    h.values.set('targetLanguage', 'zh');
    for (const [id, raw, text] of [[1,'你好','Hello'],[1,'你好','Hello'],[2,'失败','失败'],[3,'再见','Bye']]) {
      const f = final(id, text);
      f.result.raw = raw;
      f.result.warnings = id === 2 ? ['translate_failed'] : [];
      s.event(f);
    }
    await flush();
    await h.api.cancelDictation();
    s.event(final(4,'late'));
    await flush();
    assert.deepEqual(h.pasted, ['Hello','Bye']);
    assert.equal(h.values.get('translations')[1].text, '');
    assert.equal(h.values.get('translations')[0].language, 'en');
    await h.api.requestDictation({}, 'translate'); await flush();
    assert.equal(JSON.parse(h.sockets[1].sent[0]).options.output_language, 'zh');
    await h.api.cancelDictation();
    const restored = harness();
    restored.values.set('targetLanguage', 'zh');
    await restored.api.requestDictation({}, 'translate'); await flush();
    assert.equal(JSON.parse(restored.sockets[0].sent[0]).options.output_language, 'zh');
    await restored.api.cancelDictation();
    console.log('PASS translation language snapshot, next session and first session with restored setting');
    console.log('PASS translation authorization, exclusivity, warnings, dedup and cancellation');
  }
  const retryDraft = harness();
  retryDraft.values.set('insertMode', 'afterConfirm');
  await retryDraft.api.requestDictation({}); await flush();
  retryDraft.sockets[0].event(final(1, '????'));
  retryDraft.sockets[0].event({type:'done'}); await flush();
  retryDraft.setInjectResult(1);
  await retryDraft.api.confirmDraft();
  assert.equal(retryDraft.values.get('dictationState'), 'draft');
  assert.equal(retryDraft.values.get('draftText'), '????');
  retryDraft.setInjectResult(0);
  await retryDraft.api.confirmDraft();
  assert.deepEqual(retryDraft.pasted, ['????']);
  assert.equal(retryDraft.values.get('draftText'), '');
  console.log('PASS failed confirmation retains the draft for retry');

  const runtime = runtimeHarness();
  runtime.initialize(); await flush(); await flush();
  assert.equal(runtime.values.get('hostState'), 'loading', 'a PID does not establish readiness');
  await runtime.tick(); assert.equal(runtime.runtime.isReady, true);
  for (let i = 0; i < 3; ++i) {
    runtime.crash(); await runtime.tick();
    if (i < 2) { await runtime.tick(1001); await runtime.tick(); }
  }
  assert.equal(runtime.values.get('hostState'), 'failed');
  assert.equal(runtime.starts(), 3, 'three exits in a minute stop automatic recovery');
  runtime.runtime.stop(); await runtime.tick(2000);
  assert.equal(runtime.starts(), 3, 'manual stop never restarts the Host');
  runtime.runtime.shutdown();
  const stopped = runtimeHarness();
  stopped.initialize(); await flush(); await flush();
  const healthGate = deferred(); stopped.gate(healthGate);
  await stopped.tick(); stopped.runtime.stop(); healthGate.resolve(); await flush();
  assert.equal(stopped.runtime.isReady, false, 'late health response cannot revive a stopped Host');
  stopped.runtime.shutdown();
  console.log('PASS Host readiness, bounded recovery, manual stop and stale health response');

  const early = harness({ autoReady: false });
  await early.api.toggleDictation({});
  assert.equal(early.values.get('dictationState'), 'recording', 'capture does not wait for Host ready');
  early.audio(new Uint8Array([7, 0]).buffer);
  const earlyStop = early.api.toggleDictation({});
  await flush();
  assert.equal(early.sockets[0].sent.length, 1, 'startup PCM and stop wait for ready');
  early.sockets[0].event({ type: 'ready' });
  await earlyStop;
  assert.deepEqual(Array.from(new Uint8Array(early.sockets[0].sent[1])), [7, 0]);
  assert.equal(JSON.parse(early.sockets[0].sent[2]).type, 'stop');
  await early.api.cancelDictation();
  const abandoned = harness({ autoReady: false });
  await abandoned.api.toggleDictation({});
  abandoned.audio(new Uint8Array([8, 0]).buffer);
  await abandoned.api.cancelDictation(); await flush();
  assert.equal(abandoned.sockets[0].sent.length, 1, 'cancelled startup frames are discarded');
  assert.equal(abandoned.timers.size, 0);
  const full = harness({ autoReady: false });
  await full.api.toggleDictation({});
  for (let i = 0; i < 3; ++i) { full.audio(new ArrayBuffer(64000)); }
  await flush(); await flush();
  assert.equal(full.values.get('dictationState'), 'error');
  assert.equal(full.values.get('audioCaptureState'), 'idle');
  assert.match(full.values.get('dictationError'), /five seconds/);
  console.log('PASS early capture, ordered startup drain/stop, startup cancellation and bounded buffer');

  const silence = harness();
  await silence.api.toggleDictation({});
  assert.ok([...silence.timers.values()].some(x => x.ms === 8000));
  silence.sockets[0].event({ type: 'speech_start' }); await flush();
  assert.ok(![...silence.timers.values()].some(x => x.ms === 8000), 'speech suspends silence stop');
  silence.sockets[0].event({ type: 'speech_end' }); await flush();
  const [silenceId, timeout] = [...silence.timers].find(([, x]) => x.ms === 8000);
  silence.timers.delete(silenceId); timeout.fn(); await flush();
  assert.equal(silence.values.get('dictationState'), 'finishing');
  assert.equal(JSON.parse(silence.sockets[0].sent.at(-1)).type, 'stop');
  assert.ok([...silence.timers.values()].some(x => x.ms === 180000), 'silence stop preserves finishing timeout');
  silence.sockets[0].event(final(1, 'final after automatic stop'));
  silence.sockets[0].event({ type: 'done' }); await flush(); await flush();
  assert.deepEqual(silence.pasted, ['final after automatic stop']);
  assert.equal(silence.visible(), true, 'final feedback survives done');
  assert.equal(silence.touchable(), false, 'feedback passes through mouse input');
  await silence.expire(2000);
  assert.equal(silence.visible(), false);
  assert.equal(silence.timers.size, 0);
  console.log('PASS eight-second silence stop, speech reset and normal final insertion');

  const h = harness();
  await h.api.toggleDictation({});
  const socket = h.sockets[0];
  const start = JSON.parse(socket.sent[0]);
  assert.equal(start.options.mode, 'polish');
  assert.deepEqual(start.audio, { encoding: 'pcm_s16le', sample_rate: 16000, channels: 1 });
  const gate = deferred();
  h.setSendGate(gate);
  const pcm = new Uint8Array([1, 0, 2, 0]);
  h.audio(pcm.buffer);
  pcm.fill(0);
  await flush();
  const stopping = h.api.toggleDictation({});
  await flush();
  assert.equal(socket.sent.filter(x => typeof x === 'string').length, 1, 'stop waits for PCM sends');
  assert.deepEqual(Array.from(new Uint8Array(socket.sent[1])), [1, 0, 2, 0], 'capture buffer is copied');
  gate.resolve();
  await stopping;
  assert.equal(JSON.parse(socket.sent.at(-1)).type, 'stop');
  assert.ok([...h.timers.values()].some(x => x.ms === 180000));
  socket.event({ type: 'partial', text: 'not final' });
  socket.event({ type: 'transcript', raw: 'not final' });
  await flush();
  assert.equal(h.pasted.length, 0);
  socket.event(final(1, '中文，Hello 🙂'));
  socket.event(final(1, 'duplicate request'));
  socket.event(final(1, 'duplicate utterance', 'another-id'));
  socket.event(final(2, 'Second line\nUnicode。'));
  socket.event(final(3, '   '));
  socket.event({ type: 'done' });
  socket.emit('close');
  await flush(); await flush();
  assert.deepEqual(h.pasted, ['中文，Hello 🙂', 'Second line\nUnicode。']);
  assert.equal(h.values.get('dictationState'), 'complete');
  assert.equal(h.api.isDictationActive(), false);
  await h.expire(2000);
  assert.equal(h.timers.size, 0);
  console.log('PASS ordered PCM/stop, partial exclusion, Unicode multi-final dedup, done/close ordering');

  const c = harness();
  await c.api.toggleDictation({});
  const clipboardGate = deferred();
  c.setClipboardGate(clipboardGate);
  const oldMessage = c.sockets[0].callbacks.get('message');
  c.sockets[0].event(final(1, 'cancel during clipboard write'));
  await flush();
  const cancelling = c.api.cancelDictation();
  clipboardGate.resolve();
  await cancelling; await flush();
  assert.deepEqual(c.pasted, [], 'no Ctrl+V after cancellation during async clipboard write');
  assert.equal(c.api.isDictationActive(), false);
  c.setClipboardGate(undefined);
  await c.api.toggleDictation({});
  oldMessage(undefined, JSON.stringify(final(2, 'stale previous session')));
  c.sockets[1].event(final(1, 'new session'));
  c.sockets[1].event({ type: 'done' });
  await flush(); await flush();
  assert.deepEqual(c.pasted, ['new session']);
  console.log('PASS cancel during clipboard write, stale events, next session');

  for (const [termination, errorText] of [
    ['host', /Host failed/], ['close', /disconnected before done/], ['timeout', /finishing progress/],
    ['cleanup', /Audio stop failed/], ['host and cleanup', /Host failed\nSession cleanup failed/],
    ['cancel', null], ['cancel with cleanup failure', /Audio stop failed/]
  ]) {
    const h = harness({ stopFails: termination.includes('cleanup') });
    h.values.set('insertMode', 'afterConfirm');
    await h.api.requestDictation({});
    const s = h.sockets[0];
    const lateMessage = s.callbacks.get('message');
    s.event(final(1, 'Saved draft'));
    await flush();
    switch (termination) {
      case 'host':
      case 'host and cleanup':
        s.event({ type: 'error', error: { code: 'internal', message: 'Host failed' } });
        break;
      case 'close':
        s.emit('close');
        break;
      case 'timeout':
        await h.api.stopDictation();
        await h.expire(180000);
        break;
      case 'cleanup':
        s.event({ type: 'done' });
        break;
      default:
        await h.api.cancelDictation();
    }
    await flush();
    lateMessage(undefined, JSON.stringify(final(2, 'Stale final')));
    await flush();
    assert.equal(h.api.isDictationActive(), false, termination);
    assert.equal(h.values.get('audioCaptureState'), 'idle', termination);
    assert.deepEqual(h.pasted, [], termination);
    if (errorText) assert.match(h.values.get('dictationError'), errorText, termination);
    if (termination.startsWith('cancel')) {
      assert.equal(h.values.get('draftText'), '', termination);
      assert.equal(h.values.get('dictationState'), errorText ? 'error' : 'idle', termination);
      if (errorText) assert.match(h.values.get('overlayFeedbackText'), errorText, termination);
      await h.api.confirmDraft();
      assert.deepEqual(h.pasted, [], termination);
      continue;
    }
    assert.equal(h.values.get('dictationState'), 'draft', termination);
    assert.equal(h.values.get('draftText'), 'Saved draft', termination);
    assert.equal(h.visible(), true, termination);
    assert.equal(h.touchable(), true, termination);
    if (termination === 'close') {
      await h.api.cancelDictation();
      await h.api.confirmDraft();
      assert.equal(h.values.get('draftText'), '', termination);
      assert.equal(h.visible(), false, termination);
      assert.deepEqual(h.pasted, [], termination);
    } else if (termination === 'host') {
      h.setInjectResult(1);
      await h.api.confirmDraft();
      assert.equal(h.values.get('draftText'), 'Saved draft');
      assert.equal(h.touchable(), true);
      h.setInjectResult(0);
      await Promise.all([h.api.requestDictation({}), h.api.confirmDraft()]);
      assert.deepEqual(h.pasted, ['Saved draft']);
      assert.equal(h.values.get('draftText'), '');
      assert.equal(h.values.get('dictationError'), '');
    }
  }
  console.log('PASS draft recovery after session failures, confirmation retry, discard and cancellation');

  const e = harness();
  await e.api.toggleDictation({});
  e.sockets[0].event(final(1, 'queued before fatal error'));
  e.sockets[0].event({ type: 'error', error: { code: 'internal', message: 'Host failed' } });
  await flush();
  assert.deepEqual(e.pasted, []);
  assert.equal(e.values.get('dictationState'), 'error');
  const detachFailure = harness();
  await detachFailure.api.toggleDictation({});
  detachFailure.sockets[0].off = () => { throw new Error('Socket already closed'); };
  await detachFailure.api.cancelDictation();
  assert.equal(detachFailure.values.get('audioCaptureState'), 'idle');
  assert.equal(detachFailure.api.isDictationActive(), false);
  const offline = harness({ connectFails: true });
  await offline.api.toggleDictation({});
  assert.equal(offline.values.get('dictationState'), 'error');
  assert.equal(offline.api.isDictationActive(), false);
  await offline.expire(4000);
  assert.equal(offline.timers.size, 0);
  console.log('PASS fatal errors and unavailable Host release session and timers');

  const consent = harness({ authorized: false });
  const pending = consent.api.requestDictation({});
  await flush();
  assert.equal(consent.values.get('overlayFeedbackKind'), 'permission');
  assert.equal(consent.sockets.length, 0);
  consent.authorize(); consent.authorize();
  await pending;
  assert.equal(consent.sockets.length, 1);
  await consent.api.cancelDictation();
  const stale = harness({ authorized: false });
  const waiting = stale.api.requestDictation({});
  await flush();
  await stale.api.shutdownDictation();
  stale.authorize(); await waiting;
  assert.equal(stale.sockets.length, 0);
  assert.equal(stale.visible(), false);
  console.log('PASS authorization resumes once and shutdown discards late approval');

  const denied = harness({ authorized: false });
  denied.insertion.requestTextInjectionAuthorization();
  assert.equal(denied.values.get('inputInjectionStatus'), 'requesting');
  denied.authorize();
  assert.equal(denied.sockets.length, 0);
  assert.equal(denied.values.get('inputInjectionStatus'), 'granted');
  denied.insertion.requestTextInjectionAuthorization();
  assert.equal(denied.authorizationRequests(), 1, 'an authorized app does not request again');
  assert.equal(denied.clipboard(), 'original clipboard', 'authorization never writes the clipboard');
  const unapproved = harness({ authorized: false });
  await unapproved.api.toggleDictation({});
  assert.equal(unapproved.sockets.length, 0);
  assert.equal(unapproved.clipboard(), 'original clipboard');
  const queryFailed = harness({ authorizationQuery: 1 });
  await assert.rejects(queryFailed.insertion.insertTextToCurrentField('not pasted'), /not authorized/);
  assert.equal(queryFailed.clipboard(), 'original clipboard');
  assert.equal(queryFailed.values.get('inputInjectionStatus'), 'query-failed');
  const late = harness();
  await late.api.toggleDictation({});
  const sendGate = deferred();
  late.setSendGate(sendGate);
  late.audio(new Uint8Array([1, 0]).buffer);
  await flush();
  await late.api.cancelDictation();
  await late.api.toggleDictation({});
  sendGate.resolve();
  await flush();
  assert.equal(late.values.get('dictationSentBytes'), 0, 'old send completion cannot alter new session metrics');
  await late.api.cancelDictation();
  console.log('PASS missing authorization and cancelled-session send completion');

  const feedback = harness();
  await feedback.api.toggleDictation({});
  assert.equal(feedback.touchable(), true, 'Stop is clickable only during listening');
  feedback.sockets[0].event({ type: 'error', utterance: 1, error: { message: 'sentence failed' } });
  await flush(); await flush();
  assert.equal(feedback.values.get('overlayFeedbackText'), 'sentence failed');
  assert.equal(feedback.touchable(), false);
  await feedback.expire(4000);
  assert.equal(feedback.api.isDictationActive(), true, 'a sentence error does not end the session');
  assert.equal(feedback.touchable(), true);
  feedback.sockets[0].event(final(2, 'result feedback'));
  await flush(); await flush();
  assert.equal(feedback.values.get('overlayFeedbackKind'), 'result');
  await feedback.api.cancelDictation();
  assert.equal(feedback.visible(), false);
  assert.equal(feedback.timers.size, 0, 'cancel removes feedback and session timers');
  await feedback.api.toggleDictation({});
  assert.equal(feedback.values.get('overlayFeedbackKind'), '', 'new capture clears old feedback');
  await feedback.api.cancelDictation();
  await feedback.api.toggleDictation({});
  feedback.sockets.at(-1).event(final(1, 'exit while feedback is visible'));
  feedback.sockets.at(-1).event({ type: 'done' }); await flush(); await flush();
  await feedback.api.shutdownDictation();
  assert.equal(feedback.visible(), false);
  assert.equal(feedback.timers.size, 0, 'Quit cleans feedback after the session has completed');
  console.log('PASS result/error feedback expiry, listening-only Stop and cancellation cleanup');
})().catch(error => { console.error(error); process.exitCode = 1; });
