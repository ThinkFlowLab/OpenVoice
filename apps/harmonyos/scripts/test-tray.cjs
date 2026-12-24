// Simulated SDK failure paths; these checks do not establish device lifecycle behavior.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = path.resolve(__dirname, '../entry/src/main/ets');
const flush = () => new Promise(resolve => setImmediate(resolve));
const failure = message => Object.assign(new Error(message), { code: 501 });

function harness(failAt, releaseFails = false) {
  const events = [], logs = [], cache = new Map(), listeners = new Map();
  const storage = new Map();
  const context = {
    resourceManager: {
      async getRawFd(name) { return { name }; },
      async closeRawFd() {}
    },
    async startAbility() {
      events.push('attach');
      if (failAt === 'attach' || failAt === 'remove') throw failure('attach rejected');
    },
    async terminateSelf() { events.push('terminate'); },
    async showAbility() { events.push('show'); }
  };
  const kits = {
    '@kit.ArkUI': { window: {} },
    '@kit.AbilityKit': { UIAbility: class {}, contextConstant: {
      ProcessMode: { ATTACH_TO_STATUS_BAR_ITEM: 1 }, StartupVisibility: { STARTUP_SHOW: 1 }
    } },
    '@kit.PerformanceAnalysisKit': { hilog: {
      info() {}, error(...args) { logs.push(args.join(' ')); }
    } },
    '@kit.DeskTopExtensionKit': { statusBarManager: {
      on(event, callback) { listeners.set(event, callback); },
      addToStatusBar(_context, _item, callback) {
        events.push('register');
        callback(failAt === 'register' ? failure('registration rejected') : undefined);
      },
      removeFromStatusBar() {
        events.push('remove');
        if (failAt === 'remove') throw failure('removal rejected');
      }
    } },
    '@kit.ImageKit': { image: { createImageSource(raw) {
      const color = raw.name.includes('white') ? 'white' : 'black';
      return {
        async createPixelMap() {
          if (failAt === 'decode' && color === 'black') throw failure('black decode rejected');
          return { release() {
            events.push(color + ' release');
            if (releaseFails && color === 'white') throw failure('release rejected');
            return Promise.resolve();
          } };
        },
        async release() {}
      };
    } } }
  };
  function load(file) {
    if (cache.has(file)) return cache.get(file);
    const module = { exports: {} };
    const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    vm.runInNewContext(`(function(require, module, exports) { ${js}\n})`, {
      AppStorage: { get: key => storage.get(key), setOrCreate: (key, value) => storage.set(key, value) }
    })(name => {
      if (name === '../TranslationPreferences') return { initializeTargetLanguage: () => '' };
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
      assert.ok(name in kits, name);
      return kits[name];
    }, module, module.exports);
    cache.set(file, module.exports);
    return module.exports;
  }
  const Bootstrap = load(path.join(source, 'entryability/BootstrapAbility.ets')).default;
  const ability = new Bootstrap();
  ability.context = context;
  return { ability, events, logs, listeners, storage, context,
    EntryAbility: load(path.join(source, 'entryability/EntryAbility.ets')).default,
    state: load(path.join(source, 'TrayState.ets')).trayState,
    modelTabIndex: load(path.join(source, 'ConfigurationTabs.ets')).MODEL_TAB_INDEX,
    settingsTabIndex: load(path.join(source, 'ConfigurationTabs.ets')).SETTINGS_TAB_INDEX };
}

test('only the launcher is exported', () => {
  const text = fs.readFileSync(path.join(source, '../module.json5'), 'utf8');
  const config = ts.parseConfigFileTextToJson('module.json5', text).config;
  assert.equal(config.module.mainElement, 'BootstrapAbility');
  assert.equal(config.module.abilities.find(item => item.name === 'BootstrapAbility').exported, true);
  assert.equal(config.module.abilities.find(item => item.name === 'EntryAbility').exported, false);
});

test('tray Settings switches to the Settings tab while a normal restore keeps the selected tab', () => {
  const h = harness(), entry = new h.EntryAbility();
  entry.context = h.context;
  entry.onCreate();
  h.storage.set('clientTab', 1);
  h.listeners.get('statusBarIconClick')();
  assert.equal(h.storage.get('clientTab'), 1);
  h.listeners.get('rightMenuClick')({ data: { menuCode: 'settings' } });
  assert.equal(h.storage.get('clientTab'), h.settingsTabIndex);
  h.listeners.get('rightMenuClick')({ data: { menuCode: 'host' } });
  assert.equal(h.storage.get('clientTab'), h.modelTabIndex);
  assert.deepEqual(h.events, ['show', 'show', 'show']);
});

// This source check pins the mapping; it does not render the ArkUI tabs.
test('the shared Settings index matches the Index default and tab order', () => {
  const h = harness();
  const index = fs.readFileSync(path.join(source, 'pages/Index.ets'), 'utf8');
  const entry = fs.readFileSync(path.join(source, 'entryability/EntryAbility.ets'), 'utf8');
  const labels = Array.from(index.matchAll(/\.tabBar\('([^']+)'\)/g), match => match[1]);
  assert.equal(h.settingsTabIndex, 4);
  assert.equal(labels[h.modelTabIndex], 'Model');
  assert.match(entry, /mode === 'host' \? MODEL_TAB_INDEX : SETTINGS_TAB_INDEX/);
  assert.match(index, /import \{ SETTINGS_TAB_INDEX \} from '\.\.\/ConfigurationTabs';/);
  assert.match(index, /@StorageLink\('clientTab'\)\s+tab: number = SETTINGS_TAB_INDEX;/);
  assert.deepEqual(labels, ['Vocabulary', 'History', 'Notes & Tools', 'Model', 'Settings']);
  assert.equal(labels[h.settingsTabIndex], 'Settings');
});

test('successful attachment retains tray icons and reuses the existing tray', async () => {
  const h = harness();
  h.ability.onCreate(); await flush();
  h.ability.onCreate(); await flush();
  assert.equal(h.events.filter(e => e === 'register').length, 1);
  assert.equal(h.events.filter(e => e === 'attach').length, 2);
  assert.equal(h.events.filter(e => e === 'terminate').length, 2);
  assert.ok(h.state.registered);
  assert.ok(!h.events.some(e => e.includes('release')));
});

for (const [failAt, message, released] of [
  ['decode', 'black decode rejected', ['white release']],
  ['register', 'registration rejected', ['white release', 'black release']],
  ['attach', 'attach rejected', ['white release', 'black release']]
]) test(`${failAt} failure preserves its cause and releases owned icons despite a release error`, async () => {
  const h = harness(failAt, true);
  h.ability.onCreate(); await flush();
  assert.deepEqual(h.events.filter(e => e.includes('release')), released);
  if (failAt === 'attach') assert.ok(h.events.indexOf('remove') < h.events.indexOf('white release'));
  assert.ok(h.logs.some(line => line.includes('Tray bootstrap failed:') && line.includes(message) && line.includes('501')));
  assert.ok(h.logs.some(line => line.includes('Tray icon release failed:') && line.includes('release rejected')));
  assert.equal(h.events.at(-1), 'terminate');
  assert.equal(h.state.registered, false);
});

test('failed tray removal logs both errors without releasing potentially in-use icons', async () => {
  const h = harness('remove');
  h.ability.onCreate(); await flush();
  assert.ok(h.logs.some(line => line.includes('removal rejected')));
  assert.ok(h.logs.some(line => line.includes('Tray bootstrap failed:') && line.includes('attach rejected')));
  assert.ok(!h.events.some(e => e.includes('release')));
  assert.equal(h.events.at(-1), 'terminate');
});
