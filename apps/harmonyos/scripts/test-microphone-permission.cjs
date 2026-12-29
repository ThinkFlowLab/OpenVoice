// Exercise the actual permission module; AbilityKit calls are simulated.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
function compile(file) {
  const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets', file), 'utf8');
  return ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
  }).outputText;
}
const js = compile('MicrophonePermission.ets');

function harness() {
  const storage = new Map(), context = { applicationInfo: { accessTokenId: 123 } };
  const calls = [];
  const manager = {
    async checkAccessToken(token, permission) {
      assert.equal(token, 123);
      assert.equal(permission, 'ohos.permission.MICROPHONE');
      return 0;
    },
    async requestPermissionsFromUser(owner, permissions) {
      assert.equal(owner, context);
      assert.deepEqual(Array.from(permissions), ['ohos.permission.MICROPHONE']);
      calls.push(owner);
      return { authResults: [0] };
    }
  };
  const module = { exports: {} };
  vm.runInNewContext(`(function(require, module, exports) { ${js}\n})`, {
    AppStorage: { setOrCreate: (key, value) => storage.set(key, value) }
  })(name => {
    assert.equal(name, '@kit.AbilityKit');
    return { abilityAccessCtrl: { createAtManager: () => manager, GrantStatus: { PERMISSION_GRANTED: 0 } } };
  }, module, module.exports);
  return { api: module.exports, storage, manager, context, calls };
}

test('existing permission skips the dialog; foreground refresh detects revocation', async () => {
  const h = harness();
  assert.equal(await h.api.requestMicrophonePermission(h.context), true);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'granted');
  assert.equal(h.calls.length, 0);
  h.manager.checkAccessToken = async () => -1;
  assert.equal(await h.api.refreshMicrophonePermission(h.context), false);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'not-granted');
  assert.equal(h.calls.length, 0);
});

test('user denial is visible; retry uses the original context and clears the previous error', async () => {
  const h = harness(), request = h.manager.requestPermissionsFromUser;
  h.manager.checkAccessToken = async () => -1;
  h.manager.requestPermissionsFromUser = async (...args) => {
    assert.equal(h.storage.get('microphonePermissionStatus'), 'requesting');
    await request(...args);
    return { authResults: [-1] };
  };
  assert.equal(await h.api.requestMicrophonePermission(h.context), false);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'denied');
  assert.match(h.storage.get('microphonePermissionError'), /system Settings/);
  h.manager.requestPermissionsFromUser = request;
  assert.equal(await h.api.requestMicrophonePermission(h.context), true);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'granted');
  assert.equal(h.storage.get('microphonePermissionError'), '');
  assert.equal(h.calls.length, 2);
});

test('query and request errors stay distinct and are not reported as permission grants', async () => {
  const h = harness();
  h.manager.checkAccessToken = async () => { throw new Error('token query failed'); };
  await assert.rejects(h.api.refreshMicrophonePermission(h.context), /token query failed/);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'query-failed');
  assert.equal(await h.api.requestMicrophonePermission(h.context), false);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'query-failed');
  assert.match(h.storage.get('microphonePermissionError'), /^Unable to check microphone access: .*token query failed$/);
  assert.equal(h.calls.length, 0);
  h.manager.checkAccessToken = async () => -1;
  h.manager.requestPermissionsFromUser = async () => { throw new Error('dialog unavailable'); };
  assert.equal(await h.api.requestMicrophonePermission(h.context), false);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'request-failed');
  assert.match(h.storage.get('microphonePermissionError'), /dialog unavailable/);
});

test('restoring the configuration refreshes changed access without a foreground callback or dialog', async () => {
  const h = harness(), module = { exports: {} };
  let restored = false;
  h.context.showAbility = async () => { await Promise.resolve(); restored = true; };
  const kits = {
    '../DictateSession': { initializeDictation() {}, setDictationStateListener() {}, async shutdownDictation() {}, async requestDictation() {} },
    '../Hotkeys': { ModeHotkeys: class { unregister() { return []; } } },
    '../AudioCapture': { audioCapture: { async shutdown() {} } },
    '../OverlayState': {},
    '../TextInsertion': { refreshTextInjectionAuthorization() {} },
    './TranslateAbility': { openTranslate() {} },
    './AgentAbility': { openAgent() {} },
    '../InsertionPreferences': { initializeInsertMode: () => '' },
    '../HostRuntime': { hostRuntime: { initialize() {}, shutdown() {} } },
    '@kit.AbilityKit': { UIAbility: class {} },
    '@kit.DeskTopExtensionKit': {},
    '@kit.PerformanceAnalysisKit': { hilog: { error: assert.fail } },
    '../MicrophonePermission': h.api,
    '../ConfigurationTabs': { SETTINGS_TAB_INDEX: 4 },
    '../TranslationPreferences': { initializeTargetLanguage: () => '' },
    '../TrayState': { trayState: { refresh() {} } }
  };
  const entry = compile('entryability/EntryAbility.ets');
  vm.runInNewContext(`(function(require, module, exports) { ${entry}\n})`)(name => {
    assert.ok(name in kits, name);
    return kits[name];
  }, module, module.exports);
  const ability = new module.exports.default();
  ability.context = h.context;
  for (const [grant, expected] of [[-1, 'not-granted'], [0, 'granted'], [-1, 'not-granted']]) {
    restored = false;
    h.manager.checkAccessToken = async () => {
      assert.ok(restored, 'check only after the window has been restored');
      return grant;
    };
    ability.onNewWant({ parameters: { openConfiguration: true } });
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(h.storage.get('microphonePermissionStatus'), expected);
  }
  assert.equal(h.calls.length, 0);
});

test('foreground refresh cannot overwrite an in-flight permission request or start a duplicate', async () => {
  const h = harness();
  let resolveStaleCheck, resolvePrompt, checks = 0;
  const staleCheck = new Promise(resolve => { resolveStaleCheck = resolve; });
  const prompt = new Promise(resolve => { resolvePrompt = resolve; });
  h.manager.checkAccessToken = async () => ++checks === 1 ? staleCheck : -1;
  const refresh = h.api.refreshMicrophonePermission(h.context);
  await Promise.resolve();
  h.manager.requestPermissionsFromUser = async (owner, permissions) => {
    assert.equal(owner, h.context);
    assert.deepEqual(Array.from(permissions), ['ohos.permission.MICROPHONE']);
    h.calls.push(owner);
    return prompt;
  };
  const request = h.api.requestMicrophonePermission(h.context);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(h.storage.get('microphonePermissionStatus'), 'requesting');
  assert.equal(h.calls.length, 1);
  assert.equal(await h.api.refreshMicrophonePermission(h.context), false);
  assert.equal(await h.api.requestMicrophonePermission(h.context), false);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'requesting');
  assert.equal(h.calls.length, 1);
  resolveStaleCheck(-1);
  assert.equal(await refresh, false);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'requesting');
  resolvePrompt({ authResults: [0] });
  assert.equal(await request, true);
  assert.equal(h.storage.get('microphonePermissionStatus'), 'granted');
});

// This source check verifies presentation copy; it does not render ArkUI.
test('Settings Permissions maps internal microphone states to readable labels', () => {
  const index = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/Index.ets'), 'utf8');
  const start = index.indexOf("this.section('Permissions'");
  const end = index.indexOf("this.section('Language'", start);
  assert.ok(start >= 0 && end > start);
  const permissions = index.slice(start, end);
  assert.match(index, /case 'granted': return 'Allowed';/);
  assert.match(index, /case 'not-granted': return 'Not allowed';/);
  assert.match(index, /case 'query-failed': return "Couldn't check microphone access";/);
  assert.match(index, /case 'request-failed': return "Couldn't request microphone access";/);
  assert.match(permissions, /Microphone access: ' \+ this\.microphoneStatusLabel\(\)/);
  assert.match(permissions, /Button\('Enable microphone'\)/);
  assert.match(permissions, /this\.microphoneError/);
  assert.match(permissions, /Authorize input injection/);
});

test('the manifest declares the microphone rationale for EntryAbility', () => {
  const root = path.join(__dirname, '..');
  const config = JSON.parse(fs.readFileSync(path.join(root, 'entry/src/main/module.json5'), 'utf8'));
  const resources = JSON.parse(fs.readFileSync(path.join(root, 'entry/src/main/resources/base/element/string.json'), 'utf8'));
  assert.deepEqual(config.module.requestPermissions.filter(item => item.name === 'ohos.permission.MICROPHONE'), [{ name: 'ohos.permission.MICROPHONE',
    reason: '$string:microphone_permission_reason', usedScene: { abilities: ['EntryAbility'], when: 'inuse' } }]);
  assert.ok(resources.string.some(item => item.name === 'microphone_permission_reason' && item.value.length > 0));
});
