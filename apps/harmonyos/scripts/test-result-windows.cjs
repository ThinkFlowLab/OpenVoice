// Simulated store and Ability lifecycle checks; ArkUI rendering needs device validation.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const ets = path.join(__dirname, '../entry/src/main/ets');
const compile = file => ts.transpileModule(fs.readFileSync(file, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
}).outputText;

function loadAbility(name) {
  const module = { exports: {} };
  const js = compile(path.join(ets, 'entryability/' + name + 'Ability.ets'));
  const kits = {
    '@kit.AbilityKit': {
      UIAbility: class {},
      contextConstant: {
        ProcessMode: { ATTACH_TO_STATUS_BAR_ITEM: 1 },
        StartupVisibility: { STARTUP_SHOW: 2 }
      }
    },
    '@kit.ArkUI': { window: {} }
  };
  vm.runInNewContext('(function(require, module, exports) { ' + js + '\n})', { AppStorage: { setOrCreate() {} } })(name => {
    assert.ok(name in kits, name);
    return kits[name];
  }, module, module.exports);
  return { api: module.exports, Ability: module.exports.default };
}

for (const name of ['Translate', 'Agent']) {
  test('concurrent opens share one start; a live window is shown and a destroyed one can reopen', async () => {
    const h = loadAbility(name);
    let resolveStart;
    let starts = 0;
    let shows = 0;
    const pending = new Promise(resolve => { resolveStart = resolve; });
    const context = {
      startAbility(want, options) {
        starts++;
        assert.deepEqual(JSON.parse(JSON.stringify(want)), {
          bundleName: 'dev.openvoice.pc', moduleName: 'entry', abilityName: name + 'Ability'
        });
        assert.equal(options.processMode, 1);
        assert.equal(options.startupVisibility, 2);
        return pending;
      }
    };
    const first = h.api['open' + name](context);
    const second = h.api['open' + name](context);
    assert.equal(starts, 1);
    resolveStart();
    await Promise.all([first, second]);

    const ability = new h.Ability();
    ability.context = { showAbility: async () => { shows++; } };
    let loaded = '';
    ability.onWindowStageCreate({ on() {}, loadContent(page, callback) {
      loaded = page;
      callback({ code: 0 });
    } });
    assert.equal(loaded, 'pages/' + name);
    await h.api['open' + name](context);
    assert.equal(shows, 1);
    assert.equal(starts, 1);

    ability.onWindowStageDestroy();
    await h.api['open' + name](context);
    assert.equal(starts, 2);
  });

  test('start errors propagate and clear the pending launch so a later open can retry', async () => {
    const h = loadAbility(name);
    let starts = 0;
    const context = {
      async startAbility() {
        starts++;
        if (starts === 1) { throw new Error('start rejected'); }
      }
    };
    await assert.rejects(h.api['open' + name](context), /start rejected/);
    await h.api['open' + name](context);
    assert.equal(starts, 2);
  });

  test('a failed page load drops the cached context and show errors remain visible to the caller', async () => {
    const h = loadAbility(name);
    let starts = 0;
    const context = { async startAbility() { starts++; } };
    const ability = new h.Ability();
    ability.context = { async showAbility() { throw new Error('show rejected'); } };
    ability.onWindowStageCreate({ on() {}, loadContent(_page, callback) { callback({ code: 1 }); } });
    await h.api['open' + name](context);
    assert.equal(starts, 1);

    ability.context = { async showAbility() { throw new Error('show rejected'); } };
    ability.onWindowStageCreate({ on() {}, loadContent(_page, callback) { callback({ code: 0 }); } });
    await assert.rejects(h.api['open' + name](context), /show rejected/);
    await assert.rejects(h.api['open' + name](context), /show rejected/);
    assert.equal(starts, 1);
  });
}
