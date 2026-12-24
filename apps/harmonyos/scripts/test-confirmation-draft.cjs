// Simulated ArkUI AppStorage checks for confirmation draft management; device behavior requires PC verification.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = path.resolve(__dirname, '../entry/src/main/ets');

function harness() {
  const storage = new Map();
  const globalObj = {
    AppStorage: {
      get(key) { return storage.get(key); },
      set(key, value) { storage.set(key, value); return true; },
      setOrCreate(key, value) { if (!storage.has(key)) { storage.set(key, value); } return true; }
    },
    Error, Object, Array, Map, Set, Math, JSON, String, Number, Boolean
  };
  const cache = new Map();
  function load(file) {
    if (cache.has(file)) return cache.get(file);
    const module = { exports: {} };
    const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    vm.runInNewContext(`(function(require, module, exports, AppStorage) { ${js}\n})`, globalObj)(name => {
      assert.ok(false, `unexpected import: ${name}`);
    }, module, module.exports, globalObj.AppStorage);
    cache.set(file, module.exports);
    return module.exports;
  }
  const draft = load(path.join(source, 'ConfirmationDraft.ets'));
  return { draft, storage };
}

test('initial draft is empty', () => {
  const h = harness();
  h.draft.initializeDraft();
  assert.equal(h.draft.readDraft(), '');
});

test('collectDraft appends a single valid result', () => {
  const h = harness();
  h.draft.initializeDraft();
  assert.equal(h.draft.collectDraft('hello'), 'hello');
  assert.equal(h.draft.readDraft(), 'hello');
});

test('multiple results accumulate with a space between Latin segments', () => {
  const h = harness();
  h.draft.initializeDraft();
  h.draft.collectDraft('hello');
  assert.equal(h.draft.collectDraft('world'), 'hello world');
  assert.equal(h.draft.readDraft(), 'hello world');
});

test('CJK-adjacent segments join without a space', () => {
  const h = harness();
  h.draft.initializeDraft();
  assert.equal(h.draft.collectDraft('你好'), '你好');
  assert.equal(h.draft.collectDraft('世界'), '你好世界');
  assert.equal(h.draft.readDraft(), '你好世界');
});

test('mixed Latin and CJK segments use correct spacing', () => {
  const h = harness();
  h.draft.initializeDraft();
  assert.equal(h.draft.collectDraft('hello'), 'hello');
  assert.equal(h.draft.collectDraft('世界'), 'hello世界');
  assert.equal(h.draft.collectDraft('你好'), 'hello世界你好');
  assert.equal(h.draft.readDraft(), 'hello世界你好');
});

test('collectDraft follows joined semantics for empty text (caller skips empties)', () => {
  const h = harness();
  h.draft.initializeDraft();
  h.draft.collectDraft('hello');
  // Per the full branch's joined(), an empty text still joins with a space;
  // callers trim and skip empty results before collecting (DictateSession handles this).
  assert.equal(h.draft.collectDraft(''), 'hello ');
  assert.equal(h.draft.readDraft(), 'hello ');
});

test('readDraft returns current draft without modifying it', () => {
  const h = harness();
  h.draft.initializeDraft();
  h.draft.collectDraft('abc');
  assert.equal(h.draft.readDraft(), 'abc');
  assert.equal(h.draft.readDraft(), 'abc');
});

test('clearDraft empties the draft', () => {
  const h = harness();
  h.draft.initializeDraft();
  h.draft.collectDraft('abc');
  h.draft.clearDraft();
  assert.equal(h.draft.readDraft(), '');
});

test('resetDraft does not retain the previous draft', () => {
  const h = harness();
  h.draft.initializeDraft();
  h.draft.collectDraft('previous');
  h.draft.resetDraft();
  assert.equal(h.draft.readDraft(), '');
  h.draft.collectDraft('next');
  assert.equal(h.draft.readDraft(), 'next');
});

test('joined handles empty draft by returning text directly', () => {
  const h = harness();
  assert.equal(h.draft.joined('', 'hello'), 'hello');
});

test('joined inserts a space between two Latin segments', () => {
  const h = harness();
  assert.equal(h.draft.joined('hello', 'world'), 'hello world');
});
