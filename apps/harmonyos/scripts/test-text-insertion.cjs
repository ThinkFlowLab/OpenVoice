// Compile the real ArkTS module; clipboard and Native Input calls are simulated.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/TextInsertion.ets'), 'utf8');
const js = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
}).outputText;

function harness() {
  const storage = new Map(), writes = [], logs = [];
  const native = {
    getInjectionStatus: () => ({ result: 0, status: 2 }),
    requestInjectionAuthorization: () => 0,
    injectCtrlV: () => 0
  };
  const clipboard = { async setData(data) { writes.push(data); } };
  const pasteboard = {
    MIMETYPE_TEXT_PLAIN: 'text/plain', ShareOption: { LOCALDEVICE: 0 },
    getSystemPasteboard: () => clipboard,
    createData(type, text) {
      return { type, text, property: {}, getProperty() { return this.property; },
        setProperty(property) { this.property = property; } };
    }
  };
  const module = { exports: {} };
  const context = vm.createContext({ Error,
    AppStorage: { get: key => storage.get(key), setOrCreate: (key, value) => storage.set(key, value) }
  });
  const load = vm.runInContext(`(function(require, module, exports) { ${js}\n})`, context);
  load(name => {
    if (name === '@kit.BasicServicesKit') return { pasteboard };
    if (name === 'libtextinject.so') return { default: native };
    assert.equal(name, '@kit.PerformanceAnalysisKit');
    return { hilog: { info: (...args) => logs.push(args), error: (...args) => logs.push(args) } };
  }, module, module.exports);
  return { api: module.exports, native, clipboard, storage, writes, logs };
}

test('authorization queries the native state and refreshes after consent without writing clipboard', () => {
  const h = harness();
  let state = 0, requests = 0, changed = 0;
  h.native.getInjectionStatus = () => ({ result: 0, status: state });
  h.native.requestInjectionAuthorization = callback => { requests++; state = 2; callback(2); return 0; };
  assert.equal(h.api.requestTextInjectionAuthorization(() => changed++), 0);
  assert.equal(h.storage.get('inputInjectionStatus'), 'granted');
  h.api.requestTextInjectionAuthorization(() => changed++);
  assert.equal(requests, 1);
  assert.equal(changed, 2);
  assert.equal(h.writes.length, 0);
});

test('Unicode overwrites the clipboard locally and sends Ctrl+V once without reading or clearing', async () => {
  const h = harness(), text = 'Hello，上海！\nUnicode: 🐱 café';
  let pastes = 0;
  h.native.injectCtrlV = () => { pastes++; assert.equal(h.writes.length, 1); return 0; };
  await h.api.insertTextToCurrentField(text);
  assert.equal(h.writes.length, 1);
  assert.equal(h.writes[0].text, text);
  assert.equal(h.writes[0].type, 'text/plain');
  assert.equal(h.writes[0].property.shareOption, 0);
  assert.equal(pastes, 1);
  assert.ok(h.logs.every(args => !args.join(' ').includes(text)));
});

test('denial, failed authorization query, empty text and pre-write cancellation leave clipboard untouched', async () => {
  const h = harness();
  await assert.rejects(h.api.insertTextToCurrentField(''), /must not be empty/);
  await assert.rejects(h.api.insertTextToCurrentField('text', () => false), /cancelled/);
  for (const status of [0, 1]) {
    h.native.getInjectionStatus = () => ({ result: 0, status });
    await assert.rejects(h.api.insertTextToCurrentField('text'), /not authorized/);
  }
  h.native.getInjectionStatus = () => ({ result: 401, status: 2 });
  await assert.rejects(h.api.insertTextToCurrentField('text'), /not authorized/);
  assert.equal(h.storage.get('inputInjectionStatus'), 'query-failed');
  assert.equal(h.writes.length, 0);
});

test('pending write rejects overlap; cancellation after write prevents injection and permits the next request', async () => {
  const h = harness();
  let resume, allowed = true, pastes = 0;
  h.native.injectCtrlV = () => { pastes++; return 0; };
  h.clipboard.setData = data => { h.writes.push(data); return new Promise(resolve => { resume = resolve; }); };
  const first = h.api.insertTextToCurrentField('first', () => allowed);
  await assert.rejects(h.api.insertTextToCurrentField('second'), /already running/);
  allowed = false;
  resume();
  await assert.rejects(first, /cancelled after the clipboard update/);
  assert.equal(pastes, 0);
  assert.equal(h.writes[0].text, 'first');
  h.clipboard.setData = async data => { h.writes.push(data); };
  await h.api.insertTextToCurrentField('third');
  assert.equal(pastes, 1);
  assert.equal(h.writes[1].text, 'third');
});

test('write failure prevents injection; injection failure preserves written text and releases the busy flag', async () => {
  const h = harness();
  let pastes = 0;
  h.native.injectCtrlV = () => { pastes++; return 201; };
  h.clipboard.setData = async () => { throw new Error('write failed'); };
  await assert.rejects(h.api.insertTextToCurrentField('first'), /write failed/);
  assert.equal(pastes, 0);
  h.clipboard.setData = async data => { h.writes.push(data); };
  await assert.rejects(h.api.insertTextToCurrentField('second'), /failed with code 201/);
  assert.equal(h.writes[0].text, 'second');
  h.native.injectCtrlV = () => 0;
  await h.api.insertTextToCurrentField('third');
  assert.equal(h.writes[1].text, 'third');
});


test('a pending native request keeps its original callback despite stale query/UI state', () => {
  const h = harness();
  let callback, requests = 0, first = 0, second = 0;
  h.native.getInjectionStatus = () => ({ result: 0, status: 0 });
  h.native.requestInjectionAuthorization = fn => { requests++; callback = fn; return 0; };
  assert.equal(h.api.requestTextInjectionAuthorization(() => first++), 0);
  h.storage.set('inputInjectionStatus', 'not-granted');
  assert.equal(h.api.requestTextInjectionAuthorization(() => second++), 3900005);
  assert.equal(requests, 1); assert.equal(first, 0); assert.equal(second, 0);
  callback(2);
  assert.equal(first, 1); assert.equal(second, 0);
  assert.equal(h.storage.get('inputInjectionStatus'), 'granted');
  assert.equal(h.writes.length, 0);
});

test('native AUTHORIZING without a local callback reports busy instead of false success', () => {
  const h = harness();
  let requests = 0, changed = 0;
  h.native.getInjectionStatus = () => ({ result: 0, status: 1 });
  h.native.requestInjectionAuthorization = () => { requests++; return 0; };
  assert.equal(h.api.requestTextInjectionAuthorization(() => changed++), 3900005);
  assert.equal(h.storage.get('inputInjectionStatus'), 'requesting');
  assert.equal(requests, 0); assert.equal(changed, 0);
});

for (const failure of ['return-code', 'throw']) {
  test(`native request ${failure} clears pending state and allows retry`, () => {
    const h = harness();
    h.native.getInjectionStatus = () => ({ result: 0, status: 0 });
    h.native.requestInjectionAuthorization = () => {
      if (failure === 'throw') throw new Error('native request failed');
      return 3800001;
    };
    if (failure === 'throw') assert.throws(() => h.api.requestTextInjectionAuthorization(), /native request failed/);
    else assert.equal(h.api.requestTextInjectionAuthorization(), 3800001);
    assert.equal(h.storage.get('inputInjectionStatus'), 'request-failed');
    let callback;
    h.native.requestInjectionAuthorization = fn => { callback = fn; return 0; };
    assert.equal(h.api.requestTextInjectionAuthorization(), 0);
    callback(0);
    assert.equal(h.storage.get('inputInjectionStatus'), 'not-granted');
    assert.equal(h.api.requestTextInjectionAuthorization(), 0);
    callback(2);
    assert.equal(h.writes.length, 0);
  });

  test(`native query ${failure} does not arm a request or block the next attempt`, () => {
    const h = harness();
    let requests = 0;
    h.native.getInjectionStatus = () => {
      if (failure === 'throw') throw new Error('native query failed');
      return { result: 3800001, status: 0 };
    };
    h.native.requestInjectionAuthorization = () => { requests++; return 0; };
    if (failure === 'throw') assert.throws(() => h.api.requestTextInjectionAuthorization(), /native query failed/);
    else assert.equal(h.api.requestTextInjectionAuthorization(), 3800001);
    assert.equal(requests, 0); assert.equal(h.storage.get('inputInjectionStatus'), 'query-failed');
    h.native.getInjectionStatus = () => ({ result: 0, status: 0 });
    assert.equal(h.api.requestTextInjectionAuthorization(), 0);
    assert.equal(requests, 1); assert.equal(h.writes.length, 0);
  });
}

test('callback status is authoritative; intermediate AUTHORIZING keeps the request pending', () => {
  const h = harness();
  let callback, changed = 0;
  h.native.getInjectionStatus = () => ({ result: 0, status: 0 });
  h.native.requestInjectionAuthorization = fn => { callback = fn; return 0; };
  assert.equal(h.api.requestTextInjectionAuthorization(() => changed++), 0);
  h.native.getInjectionStatus = () => { throw new Error('query must not replace callback status'); };
  callback(1);
  assert.equal(h.api.requestTextInjectionAuthorization(), 3900005);
  callback(2);
  assert.equal(h.storage.get('inputInjectionStatus'), 'granted');
  assert.equal(changed, 2);
});
