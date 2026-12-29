// Simulated AppStorage-free checks for InitialAudioBuffer; device behavior requires PC verification.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = path.resolve(__dirname, '../entry/src/main/ets');

function harness() {
  const globalObj = {
    Error, Object, Array, Map, Set, Math, JSON, String, Number, Boolean
  };
  const cache = new Map();
  function load(file) {
    if (cache.has(file)) return cache.get(file);
    const module = { exports: {} };
    const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    vm.runInNewContext(`(function(require, module, exports) { ${js}\n})`, globalObj)(() => {
      assert.ok(false, 'unexpected import');
    }, module, module.exports);
    cache.set(file, module.exports);
    return module.exports;
  }
  const buffer = load(path.join(source, 'InitialAudioBuffer.ets'));
  return { buffer };
}

function pcm(ms, value) {
  const bytes = ms * 32; // 16 kHz mono PCM16 = 32 bytes/ms
  const ab = new ArrayBuffer(bytes);
  const view = new Uint8Array(ab);
  for (let i = 0; i < bytes; i++) { view[i] = value; }
  return ab;
}

test('empty buffer reports zero bytes and is empty', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  assert.equal(b.getQueuedBytes(), 0);
  assert.ok(b.isEmpty());
});

test('single PCM segment is buffered in order', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  b.append(pcm(100, 1));
  assert.equal(b.getQueuedBytes(), 3200);
  assert.ok(!b.isEmpty());
  const taken = b.take();
  assert.ok(taken !== undefined);
  assert.equal(taken.byteLength, 3200);
  assert.equal(b.getQueuedBytes(), 0);
  assert.ok(b.isEmpty());
});

test('multiple segments are delivered in FIFO order', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  b.append(pcm(50, 1));
  b.append(pcm(50, 2));
  b.append(pcm(50, 3));
  const delivered = [];
  b.drain((frame) => { delivered.push(new Uint8Array(frame)[0]); });
  assert.deepEqual(delivered, [1, 2, 3]);
  assert.equal(b.getQueuedBytes(), 0);
  assert.ok(b.isEmpty());
});

test('exactly five seconds of audio fits the capacity', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  b.append(pcm(5000, 1));
  assert.equal(b.getQueuedBytes(), 160000);
  assert.ok(!b.isEmpty());
});

test('more than five seconds of audio exceeds capacity', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  b.append(pcm(4000, 1));
  assert.throws(() => { b.append(pcm(2000, 2)); }, /capacity exceeded/);
  assert.equal(b.getQueuedBytes(), 128000);
});

test('odd byte length is rejected', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  const ab = new ArrayBuffer(3);
  assert.throws(() => { b.append(ab); }, /odd byte length/);
  assert.equal(b.getQueuedBytes(), 0);
});

test('take removes bytes from the queued total', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  b.append(pcm(100, 1));
  b.append(pcm(100, 2));
  assert.equal(b.getQueuedBytes(), 6400);
  b.take();
  assert.equal(b.getQueuedBytes(), 3200);
  b.take();
  assert.equal(b.getQueuedBytes(), 0);
});

test('clear empties the buffer', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  b.append(pcm(100, 1));
  b.clear();
  assert.equal(b.getQueuedBytes(), 0);
  assert.ok(b.isEmpty());
});

test('reset does not retain previous data', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  b.append(pcm(100, 1));
  b.reset();
  assert.equal(b.getQueuedBytes(), 0);
  assert.ok(b.isEmpty());
  b.append(pcm(50, 2));
  assert.equal(b.getQueuedBytes(), 1600);
  const taken = b.take();
  assert.equal(new Uint8Array(taken)[0], 2);
});

test('buffer copy: mutating the input after append does not affect buffered data', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer();
  const input = pcm(50, 7);
  b.append(input);
  new Uint8Array(input)[0] = 99;
  const taken = b.take();
  assert.equal(new Uint8Array(taken)[0], 7);
});

test('custom limit enforces a smaller capacity', () => {
  const h = harness();
  const b = new h.buffer.InitialAudioBuffer(3200); // 100 ms
  b.append(pcm(100, 1));
  assert.equal(b.getQueuedBytes(), 3200);
  assert.throws(() => { b.append(pcm(50, 2)); }, /capacity exceeded/);
});
