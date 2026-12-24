// Simulated ArkData/preferences checks for insertion mode preferences; device persistence requires PC verification.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = path.resolve(__dirname, '../entry/src/main/ets');

function harness(options = {}) {
  const disk = options.disk ?? new Map();
  const memory = new Map(disk);
  const logs = [];
  const storage = {
    map: new Map(),
    AppStorage: {
      get(key) { return storage.map.get(key); },
      set(key, value) { storage.map.set(key, value); return true; },
      setOrCreate(key, value) { storage.map.set(key, value); }
    }
  };
  const context = { name: 'mock-context' };
  const kits = {
    '@kit.DeskTopExtensionKit': { statusBarManager: {} },
    '@kit.AbilityKit': { UIAbility: class {}, common: {} },
    '@kit.ArkUI': { window: {} },
    '@kit.PerformanceAnalysisKit': {
      hilog: {
        info() {},
        error(...args) { logs.push(args.join(' ')); }
      }
    },
    '@kit.ArkData': {
      preferences: {
        getPreferencesSync(ctx, opts) {
          assert.equal(ctx, context);
          assert.equal(opts.name, 'insertion');
          if (options.failOn === 'open') {
            throw Object.assign(new Error('open rejected'), { code: 15500000 });
          }
          return {
            getSync(key, def) {
              if (options.failOn === 'get') {
                throw Object.assign(new Error('read rejected'), { code: 15500001 });
              }
              return memory.has(key) ? memory.get(key) : def;
            },
            putSync(key, value) {
              if (options.failOn === 'put') {
                throw Object.assign(new Error('write rejected'), { code: 15500002 });
              }
              memory.set(key, value);
            },
            flushSync() {
              if (options.failOn === 'flush') {
                throw Object.assign(new Error('flush rejected'), { code: 15500003 });
              }
              for (const [k, v] of memory.entries()) {
                disk.set(k, v);
              }
            }
          };
        }
      }
    }
  };
  const cache = new Map();
  function load(file) {
    if (cache.has(file)) return cache.get(file);
    const module = { exports: {} };
    const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    vm.runInNewContext(`(function(require, module, exports, AppStorage) { ${js}\n})`, {
      Number, String, Boolean, Error, Object, Array, Map, Set, Math, JSON
    })(name => {
      if (name.startsWith('.')) return load(path.resolve(path.dirname(file), name + '.ets'));
      assert.ok(name in kits, `unexpected import: ${name}`);
      return kits[name];
    }, module, module.exports, storage.AppStorage);
    cache.set(file, module.exports);
    return module.exports;
  }
  const prefs = load(path.join(source, 'InsertionPreferences.ets'));
  return { prefs, context, disk, memory, storage, logs };
}

test('default mode is insert-as-you-speak when no preference is stored', () => {
  const h = harness();
  assert.equal(h.prefs.getInsertMode(), 'asYouSpeak');
});

test('initializeInsertMode loads stored mode and seeds AppStorage', () => {
  const h = harness();
  h.prefs.initializeInsertMode(h.context);
  assert.equal(h.prefs.getInsertMode(), 'asYouSpeak');

  const sharedDisk = new Map([['insertMode', 'afterConfirm']]);
  const restarted = harness({ disk: sharedDisk });
  restarted.prefs.initializeInsertMode(restarted.context);
  assert.equal(restarted.prefs.getInsertMode(), 'afterConfirm');
});

test('invalid or unsupported stored values fall back to insert-as-you-speak', () => {
  for (const invalid of ['xx-unknown', '', 42, null, undefined]) {
    const disk = new Map([['insertMode', invalid]]);
    const h = harness({ disk });
    assert.equal(h.prefs.getInsertMode(), 'asYouSpeak');
  }
});

test('save persists to preferences, survives restart, and keeps last saved value', () => {
  const sharedDisk = new Map();
  const first = harness({ disk: sharedDisk });
  assert.equal(first.prefs.saveInsertMode(first.context, 'afterConfirm'), '');
  assert.equal(sharedDisk.get('insertMode'), 'afterConfirm');
  assert.equal(first.prefs.getInsertMode(), 'afterConfirm');

  assert.equal(first.prefs.saveInsertMode(first.context, 'asYouSpeak'), '');
  assert.equal(sharedDisk.get('insertMode'), 'asYouSpeak');
  assert.equal(first.prefs.getInsertMode(), 'asYouSpeak');

  const restarted = harness({ disk: sharedDisk });
  restarted.prefs.initializeInsertMode(restarted.context);
  assert.equal(restarted.prefs.getInsertMode(), 'asYouSpeak');
});

test('invalid mode is rejected without touching preferences', () => {
  const disk = new Map([['insertMode', 'asYouSpeak']]);
  const h = harness({ disk });
  for (const bad of ['afterConfirmX', '', 42, null, undefined]) {
    const result = h.prefs.saveInsertMode(h.context, bad);
    assert.match(result, /invalid selection/);
  }
  assert.equal(disk.get('insertMode'), 'asYouSpeak');
  assert.equal(h.prefs.getInsertMode(), 'asYouSpeak');
});

for (const failOn of ['open', 'put', 'flush']) {
  test(`storage failure at ${failOn} does not report success or overwrite confirmed mode`, () => {
    const disk = new Map([['insertMode', 'afterConfirm']]);
    const h = harness({ disk, failOn });
    if (failOn !== 'open') {
      h.prefs.initializeInsertMode(h.context);
      assert.equal(h.prefs.getInsertMode(), 'afterConfirm');
    } else {
      h.storage.AppStorage.setOrCreate('insertMode', 'afterConfirm');
    }

    const result = h.prefs.saveInsertMode(h.context, 'asYouSpeak');
    assert.match(result, /Could not save the insertion mode:/);
    assert.equal(h.prefs.getInsertMode(), 'afterConfirm');
    assert.equal(h.disk.get('insertMode'), 'afterConfirm');
    assert.equal(h.memory.get('insertMode'), 'afterConfirm');
    assert.ok(h.logs.some(line => line.includes('Failed to save insertion mode:')));
  });
}

test('startup read failure falls back to insert-as-you-speak and records notice', () => {
  const h = harness({ failOn: 'get' });
  const result = h.prefs.initializeInsertMode(h.context);
  assert.equal(h.prefs.getInsertMode(), 'asYouSpeak');
  assert.match(result, /Could not load the saved insertion mode;/);
  assert.ok(h.logs.some(line => line.includes('Failed to load insertion mode:')));
});
