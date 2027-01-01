// node --test site/build.test.mjs
import assert from 'node:assert/strict';
import {existsSync} from 'node:fs';
import {mkdtemp, readFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import test from 'node:test';
import {LANGS, build, changesOf, latestOf, parseReleases, renderPage} from './build.mjs';
import {messages} from './messages.mjs';

const release = (n, extra = {}) => ({
  tag_name: `macos-v0.1.${n}`,
  html_url: `https://github.com/ThinkFlowLab/OpenVoice/releases/tag/macos-v0.1.${n}`,
  published_at: '2026-12-11T03:41:45Z',
  draft: false,
  prerelease: false,
  assets: [{name: `OpenVoice-0.1.${n}-arm64.dmg`, size: 2.4e9, browser_download_url: `https://example.test/OpenVoice-0.1.${n}-arm64.dmg`}],
  body: `## What's Changed\n* ci: build the app by @someone in https://github.com/ThinkFlowLab/OpenVoice/pull/196\n`,
  ...extra,
});

const shape = (v) =>
  Array.isArray(v) ? v.map(shape) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, shape(v[k])])) : typeof v;

test('both languages have the same messages', () => {
  assert.deepEqual(shape(messages.en), shape(messages['zh-cn']));
});

test('the newest release with a DMG is the download, by version and not by string order', () => {
  const releases = parseReleases([release(99), release(183), release(200, {prerelease: true}), release(184, {assets: []}), release(300, {draft: true})]);
  assert.deepEqual(releases.map((r) => r.version), ['0.1.200', '0.1.184', '0.1.183', '0.1.99']);
  assert.equal(latestOf(releases).version, '0.1.183');
});

test("release notes list the pull requests from GitHub's What's Changed", () => {
  assert.deepEqual(changesOf(release(1).body), [
    {title: 'ci: build the app', url: 'https://github.com/ThinkFlowLab/OpenVoice/pull/196', number: '196'},
  ]);
});

for (const lang of LANGS) {
  test(`${lang}: the page links the DMG and leaves no placeholder`, () => {
    const html = renderPage(lang, parseReleases([release(183)]));
    assert.match(html, /href="https:\/\/example\.test\/OpenVoice-0\.1\.183-arm64\.dmg"/);
    assert.doesNotMatch(html, /\{\w+\}|undefined|\[object Object\]/);
    for (const id of ['why', 'features', 'demo', 'benchmarks', 'models', 'install', 'releases', 'help']) assert.match(html, new RegExp(`id="${id}"`));
  });

  test(`${lang}: without release data the button goes to the Releases page`, () => {
    const html = renderPage(lang, []);
    assert.match(html, /data-download href="https:\/\/github\.com\/ThinkFlowLab\/OpenVoice\/releases\/latest"/);
  });
}

test('the build writes both languages and every file they use', async () => {
  const out = await mkdtemp(join(tmpdir(), 'openvoice-site-'));
  await build(out, parseReleases([release(183)]));
  for (const lang of LANGS) {
    const html = await readFile(join(out, lang, 'index.html'), 'utf8');
    for (const [, ref] of html.matchAll(/(?:src|href)="\.\.\/([^"#]+)"/g)) {
      assert.ok(existsSync(join(out, ref)) || existsSync(join(out, ref, 'index.html')), `${lang} uses ${ref}, which is missing`);
    }
  }
  assert.ok(existsSync(join(out, 'index.html')));
});
