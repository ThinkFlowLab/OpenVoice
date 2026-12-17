// Uses the DevEco compiler and Node assertions; platform calls are simulated.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/Hotkeys.ets'), 'utf8');
const js = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
}).outputText;

function harness() {
  const key = { KEYCODE_ALT_LEFT: 1, KEYCODE_SHIFT_LEFT: 2, KEYCODE_CTRL_LEFT: 3, KEYCODE_SPACE: 4 };
  const active = [], removed = [];
  const api = {
    async getAllSystemHotkeys() { return []; },
    on(type, options, callback) {
      assert.equal(type, 'hotkeyChange');
      active.push({ options, callback });
    },
    off(type, options, callback) {
      assert.equal(type, 'hotkeyChange');
      const index = active.findIndex(item => item.options === options && item.callback === callback);
      assert.ok(index >= 0);
      removed.push(...active.splice(index, 1));
    }
  };
  const module = { exports: {} };
  vm.runInNewContext(`(function(require, module, exports) { ${js}\n})`)(name => {
    assert.equal(name, '@kit.InputKit');
    return { inputConsumer: api, KeyCode: key };
  }, module, module.exports);
  return { hotkeys: new module.exports.ModeHotkeys(), api, key, active, removed };
}

test('fixed mode shortcuts reject duplicates and unregister exact callbacks', async () => {
  const h = harness(), modes = [];
  assert.equal((await h.hotkeys.register(mode => modes.push(mode))).length, 3);
  assert.deepEqual(h.active.map(item => Array.from(item.options.preKeys)), [[1], [1, 2], [3, 1]]);
  h.active.forEach(item => {
    assert.equal(item.options.finalKey, h.key.KEYCODE_SPACE);
    assert.equal(item.options.isRepeat, false);
    item.callback();
  });
  assert.deepEqual(modes, ['transcribe', 'translate', 'agent']);
  await assert.rejects(h.hotkeys.register(() => {}), /already registered/);
  assert.equal(h.hotkeys.unregister().length, 0);
  assert.equal(h.active.length, 0);
  assert.equal(h.removed.length, 3);
  h.removed.forEach(item => item.callback());
  assert.equal(modes.length, 3);
});

test('system conflicts ignore modifier order; registration errors preserve other shortcuts', async () => {
  const h = harness(), on = h.api.on;
  h.api.getAllSystemHotkeys = async () => [{ preKeys: [2, 1], finalKey: 4 }];
  h.api.on = (type, options, callback) => {
    if (options.preKeys.includes(3)) throw new Error('owned by another app');
    on(type, options, callback);
  };
  const status = await h.hotkeys.register(() => {});
  assert.match(status[0], /registered$/);
  assert.match(status[1], /conflicts with a system shortcut$/);
  assert.match(status[2], /owned by another app$/);
  assert.equal(h.active.length, 1);
  assert.equal(h.hotkeys.unregister().length, 0);
  assert.equal(h.active.length, 0);
});

test('unregister during lookup prevents late registration and allows retry after lookup settles', async () => {
  const h = harness();
  let resolve;
  h.api.getAllSystemHotkeys = () => new Promise(r => { resolve = r; });
  const pending = h.hotkeys.register(() => assert.fail('cancelled shortcut fired'));
  await assert.rejects(h.hotkeys.register(() => {}), /pending/);
  h.hotkeys.unregister();
  resolve([]);
  assert.equal((await pending).length, 0);
  assert.equal(h.active.length, 0);
  h.api.getAllSystemHotkeys = async () => [];
  await h.hotkeys.register(() => {});
  h.hotkeys.unregister();
  assert.equal(h.removed.length, 3);
});

test('unregister during a rejected lookup resolves as cancelled without registering callbacks', async () => {
  const h = harness();
  let reject;
  h.api.getAllSystemHotkeys = () => new Promise((_, r) => { reject = r; });
  const pending = h.hotkeys.register(() => assert.fail('cancelled shortcut fired'));
  assert.equal(typeof reject, 'function');
  h.hotkeys.unregister();
  reject(new Error('service unavailable'));
  assert.equal((await pending).length, 0);
  assert.equal(h.active.length, 0);
});

test('lookup errors allow retry; unsubscribe failures retain callbacks for cleanup retry', async () => {
  const h = harness(), off = h.api.off;
  h.api.getAllSystemHotkeys = async () => { throw new Error('service unavailable'); };
  await assert.rejects(h.hotkeys.register(() => {}), /service unavailable/);
  h.api.getAllSystemHotkeys = async () => [];
  await h.hotkeys.register(() => assert.fail('stopped shortcut fired'));
  h.api.off = (type, options, callback) => {
    if (options.preKeys.length === 1) throw new Error('unsubscribe failed');
    off(type, options, callback);
  };
  assert.match(h.hotkeys.unregister()[0], /unsubscribe failed/);
  assert.equal(h.active.length, 1);
  h.active[0].callback();
  await assert.rejects(h.hotkeys.register(() => {}), /already registered/);
  h.api.off = off;
  assert.equal(h.hotkeys.unregister().length, 0);
  assert.equal(h.active.length, 0);
});
