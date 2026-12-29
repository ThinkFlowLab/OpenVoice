const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const ts = require(path.join(process.argv[2], 'tools/hvigor/hvigor/node_modules/typescript'));
const ets = path.join(__dirname, '../entry/src/main/ets');
const modelSource = fs.readFileSync(path.join(ets, 'RecordingOverlayModel.ets'), 'utf8');
const componentSource = fs.readFileSync(path.join(ets, 'RecordingOverlayPresentation.ets'), 'utf8');
const js = ts.transpileModule(modelSource, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
}).outputText;
const testModule = { exports: {} };
vm.runInNewContext('(function(require, module, exports) { ' + js + '\n})', {})(assert.fail, testModule, testModule.exports);
const model = testModule.exports;
const pageSource = fs.readFileSync(path.join(ets, 'pages/OverlayPreview.ets'), 'utf8');
const pageLogic = pageSource.slice(pageSource.indexOf('struct OverlayPreview'), pageSource.indexOf('  build()'))
  .replace('struct OverlayPreview', 'class OverlayPreview')
  .replace(/@StorageLink\('[^']+'\) /g, '');
const pageJs = ts.transpileModule(pageLogic + '}\nOverlayPreview;', {
  compilerOptions: { target: ts.ScriptTarget.ES2021 }
}).outputText;
const Preview = vm.runInNewContext(pageJs);

test('a failed session keeps the draft and its controls visible alongside error feedback', () => {
  const page = new Preview();
  page.phase = 'draft';
  page.draft = 'Saved draft';
  page.error = 'Host disconnected';
  page.feedback = 'error';
  page.text = 'Paste failed';
  assert.equal(page.status(), 'preview');
  assert.equal(page.content(), 'Saved draft');
  assert.match(page.label(), /Host disconnected/);
  assert.match(page.label(), /Paste failed/);
  assert.equal(model.getRecordingOverlayControls(page.status(), { onConfirm() {}, onCancel() {} }).confirm, true);
  assert.equal(model.getRecordingOverlayControls(page.status(), { onConfirm() {}, onCancel() {} }).cancel, true);
  page.phase = 'error';
  assert.equal(page.status(), 'error');
  assert.equal(page.content(), 'Paste failed');
});
const json = value => JSON.parse(JSON.stringify(value));

test('each presentation state exposes only its applicable controls', () => {
  const actions = { onStop() {}, onCancel() {}, onConfirm() {} };
  assert.deepEqual(json(model.getRecordingOverlayControls('listening', actions)), {
    stop: true, cancel: false, confirm: false
  });
  assert.deepEqual(json(model.getRecordingOverlayControls('preview', actions)), {
    stop: false, cancel: true, confirm: true
  });
  for (const status of ['processing', 'result', 'error']) {
    assert.deepEqual(json(model.getRecordingOverlayControls(status, actions)), {
      stop: false, cancel: false, confirm: false
    });
  }
});

test('status text uses the original error accent while other states retain the neutral color', () => {
  assert.equal(model.getRecordingOverlayStatusColor('error'), '#FFB4AB');
  for (const status of ['listening', 'preview', 'processing', 'result']) {
    assert.equal(model.getRecordingOverlayStatusColor(status), '#D7DCEC');
  }
});
test('controls are omitted when their caller callback is absent', () => {
  assert.deepEqual(json(model.getRecordingOverlayControls('listening', {})), {
    stop: false, cancel: false, confirm: false
  });
  assert.deepEqual(json(model.getRecordingOverlayControls('preview', {})), {
    stop: false, cancel: false, confirm: false
  });
});

test('Stop, Discard and Insert dispatch to the matching caller callbacks', () => {
  const calls = [];
  const actions = {
    onStop: () => calls.push('stop'),
    onCancel: () => calls.push('cancel'),
    onConfirm: () => calls.push('confirm')
  };
  model.invokeRecordingOverlayAction('stop', actions);
  model.invokeRecordingOverlayAction('cancel', actions);
  model.invokeRecordingOverlayAction('confirm', actions);
  assert.deepEqual(calls, ['stop', 'cancel', 'confirm']);
});

test('the component displays caller text directly and has no session or window dependency', () => {
  assert.match(componentSource, /@Prop contentText: string/);
  assert.match(componentSource, /@Prop statusText: string/);
  assert.match(componentSource, /Text\(this\.statusText\)/);
  assert.match(componentSource, /Text\(this\.contentText\)/);
  assert.doesNotMatch(componentSource, /this\.contentText\s*=/);
  assert.doesNotMatch(componentSource, /AppStorage|OverlayState|DictateSession|showOverlayWindow|fitOverlay/);
  assert.match(componentSource, /this\.run\('stop'\)/);
  assert.match(componentSource, /this\.run\('cancel'\)/);
  assert.match(componentSource, /this\.run\('confirm'\)/);
});