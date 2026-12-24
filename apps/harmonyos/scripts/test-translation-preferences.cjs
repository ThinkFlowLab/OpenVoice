// Simulated ArkData/AppStorage checks for translation language preferences; device persistence requires PC verification.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = path.resolve(__dirname, '../entry/src/main/ets');

function createStorage() {
  const map = new Map();
  return {
    map,
    AppStorage: {
      get(key) { return map.get(key); },
      set(key, value) {
        if (!map.has(key)) return false;
        map.set(key, value);
        return true;
      },
      setOrCreate(key, value) { map.set(key, value); }
    }
  };
}

function harness(options = {}) {
  const disk = options.disk ?? new Map();
  const memory = new Map(disk);
  const events = [];
  const logs = [];
  const storage = createStorage();
  const cache = new Map();
  const context = { name: 'mock-context' };

  const kits = {
    '@kit.AbilityKit': { UIAbility: class {}, common: {} },
    '@kit.ArkUI': { window: {} },
    '@kit.DeskTopExtensionKit': {
      statusBarManager: { on() {}, off() {} }
    },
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
          assert.equal(opts.name, 'translation');
          events.push('getPreferencesSync');
          if (options.failOn === 'open') {
            throw Object.assign(new Error('open rejected'), { code: 15500000 });
          }
          return {
            getSync(key, def) {
              events.push(`getSync:${key}`);
              if (options.failOn === 'get') {
                throw Object.assign(new Error('read rejected'), { code: 15500001 });
              }
              return memory.has(key) ? memory.get(key) : def;
            },
            putSync(key, value) {
              events.push(`putSync:${key}:${value}`);
              if (options.failOn === 'put') {
                throw Object.assign(new Error('write rejected'), { code: 15500002 });
              }
              memory.set(key, value);
            },
            flushSync() {
              events.push('flushSync');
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

  function load(file) {
    if (cache.has(file)) return cache.get(file);
    const module = { exports: {} };
    const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    vm.runInNewContext(`(function(require, module, exports, AppStorage) { ${js}\n})`, {
      Number, String, Boolean, Error, Object, Array, Map, Set, Math, JSON
    })(name => {
      if (name === '../DictateSession') return { initializeDictation() {}, setDictationStateListener() {}, async shutdownDictation() {}, async requestDictation() {} };
      if (name === '../Hotkeys') return { ModeHotkeys: class { unregister() { return []; } } };
      if (name === '../AudioCapture') return { audioCapture: { async shutdown() {} } };
      if (name === '../OverlayState') return {};
      if (name === '../TextInsertion') return { refreshTextInjectionAuthorization() {} };
      if (name === './TranslateAbility') return { openTranslate() {} };
      if (name === './AgentAbility') return { openAgent() {} };
      if (name === '../InsertionPreferences') return { initializeInsertMode: () => '' };
      if (name === '../HostRuntime') return { hostRuntime: { initialize() {}, shutdown() {} } };
      if (name.startsWith('.')) return load(path.resolve(path.dirname(file), name + '.ets'));
      assert.ok(name in kits, `unexpected import: ${name}`);
      return kits[name];
    }, module, module.exports, storage.AppStorage);
    cache.set(file, module.exports);
    return module.exports;
  }

  const prefs = load(path.join(source, 'TranslationPreferences.ets'));
  const EntryAbility = load(path.join(source, 'entryability/EntryAbility.ets')).default;
  const ability = new EntryAbility();
  ability.context = context;
  return { prefs, ability, context, disk, memory, storage, events, logs };
}

test('first read returns default English language when no preference is stored', () => {
  const h = harness();
  h.ability.onCreate();
  assert.equal(h.prefs.getTargetLanguage(), 'en');
  assert.equal(h.storage.map.get('targetLanguage'), 'en');
  assert.equal(h.storage.map.get('translationNotice'), '');
  assert.equal(h.prefs.getTargetLanguageLabel('en'), 'English');
});

test('saving a valid language persists to preferences, survives restart, and keeps last saved value', () => {
  const sharedDisk = new Map();
  const first = harness({ disk: sharedDisk });
  first.ability.onCreate();

  const zhIndex = first.prefs.TRANSLATION_LANGUAGES.findIndex(item => item.code === 'zh');
  assert.ok(zhIndex > 0);
  const save1 = first.prefs.saveTargetLanguage(first.context, zhIndex);
  assert.equal(save1, '');
  assert.equal(sharedDisk.get('targetLanguage'), 'zh');
  assert.equal(first.prefs.getTargetLanguage(), 'zh');

  const jaIndex = first.prefs.TRANSLATION_LANGUAGES.findIndex(item => item.code === 'ja');
  const save2 = first.prefs.saveTargetLanguage(first.context, jaIndex);
  assert.equal(save2, '');
  assert.equal(sharedDisk.get('targetLanguage'), 'ja');

  // Simulate full app restart with only persisted preferences disk store retained.
  const restarted = harness({ disk: sharedDisk });
  restarted.ability.onCreate();
  assert.equal(restarted.prefs.getTargetLanguage(), 'ja');
  assert.equal(restarted.storage.map.get('targetLanguage'), 'ja');
  assert.equal(restarted.prefs.getTargetLanguageLabel(restarted.prefs.getTargetLanguage()), 'Japanese');
});

test('invalid or unsupported stored language values fall back to English', () => {
  for (const invalid of ['xx-unknown', '', 42, null, undefined]) {
    const disk = new Map([['targetLanguage', invalid]]);
    const h = harness({ disk });
    h.ability.onCreate();
    assert.equal(h.prefs.getTargetLanguage(), 'en');
    assert.equal(h.prefs.findTargetLanguageIndex('xx-unknown'), 0);
    assert.equal(h.prefs.getTargetLanguageLabel('xx-unknown'), 'English');
  }
});

test('display labels and language codes stay aligned and unique across all 34 languages', () => {
  const h = harness();
  const { TRANSLATION_LANGUAGES, TRANSLATION_OPTIONS } = h.prefs;
  assert.equal(TRANSLATION_LANGUAGES.length, 34);
  assert.equal(TRANSLATION_OPTIONS.length, 34);
  assert.equal(TRANSLATION_LANGUAGES[0].code, 'en');
  assert.equal(TRANSLATION_LANGUAGES[0].label, 'English');
  assert.equal(TRANSLATION_LANGUAGES[1].code, 'zh');
  assert.equal(TRANSLATION_LANGUAGES[1].label, 'Chinese (Simplified)');
  assert.equal(TRANSLATION_LANGUAGES[2].code, 'zh-Hant');
  assert.equal(TRANSLATION_LANGUAGES[2].label, 'Chinese (Traditional)');

  const codes = new Set(TRANSLATION_LANGUAGES.map(item => item.code));
  const labels = new Set(TRANSLATION_LANGUAGES.map(item => item.label));
  assert.equal(codes.size, TRANSLATION_LANGUAGES.length);
  assert.equal(labels.size, TRANSLATION_LANGUAGES.length);

  TRANSLATION_LANGUAGES.forEach((item, index) => {
    assert.equal(TRANSLATION_OPTIONS[index].value, item.label);
    assert.equal(h.prefs.findTargetLanguageIndex(item.code), index);
    assert.equal(h.prefs.getTargetLanguageLabel(item.code), item.label);
  });
});

for (const failOn of ['open', 'put', 'flush']) {
  test(`storage failure at ${failOn} does not report success or overwrite confirmed language`, () => {
    const disk = new Map([['targetLanguage', 'fr']]);
    const h = harness({ disk, failOn });
    if (failOn !== 'open') {
      h.ability.onCreate();
      assert.equal(h.prefs.getTargetLanguage(), 'fr');
    } else {
      h.storage.AppStorage.setOrCreate('targetLanguage', 'fr');
    }

    const deIndex = h.prefs.TRANSLATION_LANGUAGES.findIndex(item => item.code === 'de');
    const result = h.prefs.saveTargetLanguage(h.context, deIndex);
    assert.match(result, /Could not save the translation language:/);
    assert.equal(h.prefs.getTargetLanguage(), 'fr');
    assert.equal(h.disk.get('targetLanguage'), 'fr');
    assert.equal(h.memory.get('targetLanguage'), 'fr');
    assert.ok(h.logs.some(line => line.includes('Failed to save translation language:')));
  });
}

test('invalid selection index fails cleanly without touching preferences', () => {
  const disk = new Map([['targetLanguage', 'es']]);
  const h = harness({ disk });
  h.ability.onCreate();

  for (const badIndex of [-1, 999, 1.5]) {
    const result = h.prefs.saveTargetLanguage(h.context, badIndex);
    assert.match(result, /invalid selection/);
  }
  assert.equal(disk.get('targetLanguage'), 'es');
  assert.ok(!h.events.some(event => event.startsWith('putSync:')));
});

test('startup read failure falls back to English and records notice without throwing', () => {
  const h = harness({ failOn: 'get' });
  h.ability.onCreate();
  assert.equal(h.prefs.getTargetLanguage(), 'en');
  assert.match(h.storage.map.get('translationNotice'), /Could not load the saved translation language/);
  assert.ok(h.logs.some(line => line.includes('Failed to load translation language:')));
});
