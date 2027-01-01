// Builds the OpenVoice website (#202) into a folder for GitHub Pages:
//   node site/build.mjs <out>      (default: site/dist)
// No dependencies. The latest DMG and the recent release notes come from the GitHub API at build time
// (GITHUB_TOKEN raises the rate limit); offline, the page links to the Releases page instead.
// site.js checks the latest release again in the browser, so the button stays current between builds.

import {cp, mkdir, rm, writeFile} from 'node:fs/promises';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {messages} from './messages.mjs';

export const REPO = 'ThinkFlowLab/OpenVoice';
export const REPO_URL = `https://github.com/${REPO}`;
export const SITE_URL = 'https://thinkflowlab.github.io/OpenVoice/';
export const LANGS = ['zh-cn', 'en'];
const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '..');

const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;'})[c]);
const fill = (s, vars) => s.replace(/\{(\w+)\}/g, (m, k) => (k in vars ? vars[k] : m));
const version = (tag) => tag.replace(/^macos-v/, '');
const versionKey = (tag) => version(tag).split('.').map((n) => n.padStart(8, '0')).join('.');

// The release list, newest first, as the page needs it. Returns [] when the API can't be reached.
export async function fetchReleases({token = process.env.GITHUB_TOKEN, fetchImpl = fetch} = {}) {
  const headers = {Accept: 'application/vnd.github+json', 'User-Agent': 'openvoice-site-build'};
  if (token) headers.Authorization = `Bearer ${token}`;
  try {
    const res = await fetchImpl(`https://api.github.com/repos/${REPO}/releases?per_page=30`, {headers});
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return parseReleases(await res.json());
  } catch (err) {
    console.warn(`site: no release data (${err.message}); linking to the Releases page`);
    return [];
  }
}

export function parseReleases(json) {
  return json
    .filter((r) => !r.draft && /^macos-v\d+\.\d+\.\d+$/.test(r.tag_name))
    .map((r) => {
      const dmg = (r.assets || []).find((a) => a.name.endsWith('.dmg'));
      return {
        tag: r.tag_name,
        version: version(r.tag_name),
        url: r.html_url,
        date: (r.published_at || '').slice(0, 10),
        prerelease: r.prerelease,
        dmg: dmg ? {url: dmg.browser_download_url, size: dmg.size} : null,
        changes: changesOf(r.body || ''),
      };
    })
    .sort((a, b) => (versionKey(b.tag) > versionKey(a.tag) ? 1 : -1));
}

// The "What's Changed" lines GitHub writes: "* title by @who in https://…/pull/N".
export function changesOf(body) {
  const out = [];
  for (const line of body.split(/\r?\n/)) {
    const m = line.match(/^\* (.+?) by @[\w-]+ in (https:\/\/github\.com\/\S+\/pull\/(\d+))\s*$/);
    if (m) out.push({title: m[1], url: m[2], number: m[3]});
  }
  return out;
}

// The release the download button points at: the newest one that isn't a pre-release and has its DMG.
export const latestOf = (releases) => releases.find((r) => !r.prerelease && r.dmg) || null;

// "[嗯，]明天" → spans: bracketed text is what clean-up drops.
const rawHtml = (raw) => raw.split(/(\[[^\]]*\])/).filter(Boolean)
  .map((part) => (part.startsWith('[') ? `<span class="drop struck">${esc(part.slice(1, -1))}</span>` : esc(part)))
  .join('');

const icon = (name) => `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[name]}</svg>`;

// A small picture for each feature group, drawn in HTML so it is sharp and in the page's language.
function featureArt(art) {
  if (art.kind === 'cleanup') {
    return `
            <div class="art art-cleanup" aria-hidden="true">
              <span class="art-label">${esc(art.label)}</span>
              <p class="art-raw">${rawHtml(art.raw)}</p>
              <span class="art-arrow">↓</span>
              <span class="art-label">${esc(art.outLabel)}</span>
              <p class="art-out">${esc(art.result)}<span class="caret on"></span></p>
            </div>`;
  }
  if (art.kind === 'translate') {
    const rows = art.pairs.map(([a, b]) => `<li><span>${esc(a)}</span><span>${esc(b)}</span></li>`).join('');
    return `
            <div class="art art-window" aria-hidden="true">
              <div class="art-bar"><i></i><i></i><i></i><span>${esc(art.label)}</span></div>
              <ul class="art-pairs">${rows}</ul>
            </div>`;
  }
  const rows = art.stages
    .map(([name, where]) => `<li><span>${esc(name)}</span><span class="where">${icon('chip')}${esc(where)}</span></li>`)
    .join('');
  return `
            <div class="art art-stages" aria-hidden="true">
              <span class="art-pill">${icon('wifioff')}${esc(art.offline)}</span>
              <span class="art-label">${esc(art.label)}</span>
              <ul>${rows}</ul>
              <p class="art-note">${icon('cloud')}${esc(art.optional)}</p>
            </div>`;
}

function liveDemo(t) {
  const first = t.heroDemo.modes[0];
  const tabs = t.heroDemo.modes
    .map((m, i) => `<button type="button" aria-pressed="${i === 0}" data-mode="${i}">${esc(m.name)}</button>`)
    .join('');
  const bars = Array.from({length: 24}, (_, i) => `<i style="--i:${i}"></i>`).join('');
  const data = JSON.stringify(t.heroDemo.modes).replace(/</g, '\\u003c');
  return `
      <div class="live" data-live>
        <div class="live-tabs" role="group" aria-label="${esc(t.heroDemoLabel)}">${tabs}</div>
        <div class="live-row" aria-hidden="true">
          <div class="live-head"><span class="live-label" data-heard>${esc(first.heard)}</span><span class="wave" aria-hidden="true">${bars}</span></div>
          <p class="live-raw" data-raw>${rawHtml(first.raw)}</p>
        </div>
        <div class="live-row out" aria-hidden="true">
          <div class="live-head"><span class="live-label" data-out-label>${esc(first.out)}</span></div>
          <p class="live-out"><span data-out>${esc(first.result)}</span><span class="caret" aria-hidden="true"></span></p>
        </div>
        <script type="application/json" data-live-modes>${data}</script>
      </div>`;
}

const ICONS = {
  keyboard: '<rect x="3" y="6" width="18" height="12" rx="2"/><path d="M7 10h.01M11 10h.01M15 10h.01M7 14h10"/>',
  sparkle: '<path d="M12 3l1.8 4.9L19 9.7l-5.2 1.8L12 16.5l-1.8-5-5.2-1.8 5.2-1.8z"/><path d="M19 15l.7 1.8 1.8.7-1.8.7L19 20l-.7-1.8-1.8-.7 1.8-.7z"/>',
  globe: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.7 3.8 5.7 3.8 9s-1.3 6.3-3.8 9c-2.5-2.7-3.8-5.7-3.8-9S9.5 5.7 12 3z"/>',
  shield: '<path d="M12 3 5 6v5c0 4.5 3 8.3 7 10 4-1.7 7-5.5 7-10V6l-7-3Z"/><path d="m9 12 2 2 4-4"/>',
  eraser: '<path d="M20 20H9l-5-5a2 2 0 0 1 0-2.8l8.2-8.2a2 2 0 0 1 2.8 0l5 5a2 2 0 0 1 0 2.8L13 19"/><path d="m8 9 7 7"/>',
  wave: '<path d="M3 12h2M7 8v8M11 5v14M15 9v6M19 7v10M21 12h0"/>',
  list: '<path d="M9 6h11M9 12h11M9 18h7"/><circle cx="4.5" cy="6" r="1"/><circle cx="4.5" cy="12" r="1"/><circle cx="4.5" cy="18" r="1"/>',
  book: '<path d="M4 5a2 2 0 0 1 2-2h13v16H6a2 2 0 0 0-2 2z"/><path d="M4 19V5M9 7h6M9 11h4"/>',
  languages: '<path d="M4 5h8M8 3v2c0 4-2 7-5 8M6 9c1 2 3 3.5 6 4"/><path d="m12 21 4.5-10L21 21M13.5 18h6"/>',
  chat: '<path d="M21 12a8 8 0 0 1-11.6 7.1L4 20l1-4.6A8 8 0 1 1 21 12z"/><path d="M8.5 12h.01M12 12h.01M15.5 12h.01"/>',
  folder: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><circle cx="12" cy="13" r="2.2"/><path d="m13.6 14.6 1.9 1.9"/>',
  hand: '<path d="M8 13V5.5a1.5 1.5 0 0 1 3 0V12M11 11V4.5a1.5 1.5 0 0 1 3 0V12M14 11V6.5a1.5 1.5 0 0 1 3 0V15a6 6 0 0 1-6 6h-.5a6 6 0 0 1-4.6-2.2L3.5 15.5a1.5 1.5 0 0 1 2.3-1.9L8 16"/>',
  wifioff: '<path d="M2 2l20 20M8.5 16.4a5 5 0 0 1 7 0M5 12.9a10 10 0 0 1 5.2-2.8M19 12.9a10 10 0 0 0-2.2-1.6M2 8.8a15 15 0 0 1 4.2-2.7M22 8.8A15 15 0 0 0 10.7 5"/><path d="M12 20h.01"/>',
  cloud: '<path d="M17.5 19H7a5 5 0 1 1 1-9.9A6 6 0 0 1 19.5 11 4 4 0 0 1 17.5 19z"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  chip: '<rect x="6" y="6" width="12" height="12" rx="2"/><rect x="9.5" y="9.5" width="5" height="5" rx="1"/><path d="M9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4"/>',
};

const gb = (bytes) => `${(bytes / 1e9).toFixed(1)} GB`;

export function renderPage(lang, releases) {
  const t = messages[lang];
  const other = LANGS.find((l) => l !== lang);
  const latest = latestOf(releases);
  const doc = (p) => `${REPO_URL}/blob/main/${p}`;
  const vars = {repo: REPO_URL};
  const downloadHref = latest ? latest.dmg.url : `${REPO_URL}/releases/latest`;
  const recent = releases.slice(0, 5);

  const nav = Object.entries(t.nav)
    .map(([id, label]) => `<a href="#${id}">${label}</a>`)
    .join('');

  const badge = latest
    ? `<a class="badge" id="release-badge" href="${esc(latest.url)}"><span class="dot"></span><span data-latest-version>v${esc(latest.version)}</span> · ${t.badgeLatest}</a>`
    : `<a class="badge" id="release-badge" href="${REPO_URL}/releases/latest"><span class="dot"></span><span data-latest-version>${t.badgeLatest}</span></a>`;

  const downloadButton = (id) => `
        <a class="btn primary" id="${id}" data-download href="${esc(downloadHref)}">
          <svg aria-hidden="true" viewBox="0 0 24 24"><path d="M12 3v12m0 0-5-5m5 5 5-5M4 19h16" /></svg>
          <span><strong>${t.download}</strong><small data-download-sub>${t.downloadSub}${latest ? ` · v${esc(latest.version)} · ${gb(latest.dmg.size)}` : ''}</small></span>
        </a>`;

  const why = t.why
    .map((w, i) => `
        <li>
          <span class="why-icon" aria-hidden="true"><svg viewBox="0 0 24 24">${ICONS[w.icon]}</svg></span>
          <span class="why-num" aria-hidden="true">0${i + 1}</span>
          <h3>${w.problem}</h3>
          <p>${w.answer}</p>
        </li>`)
    .join('');

  const features = t.featureGroups
    .map((g, i) => `
        <div class="fgroup${i % 2 ? ' flip' : ''}">
          <div class="fgroup-intro">
            <span class="fgroup-num">0${i + 1}</span>
            <h3>${g.title}</h3>
            <p>${g.lead}</p>
            ${featureArt(g.art)}
          </div>
          <ul class="fgroup-items">${g.items
            .map((f) => `<li><span class="ficon">${icon(f.icon)}</span><h4>${f.title}</h4><p>${f.body}</p></li>`)
            .join('')}</ul>
        </div>`)
    .join('');

  const roadmap = t.roadmap
    .map((m) => `<li class="${m.now ? 'now' : m.labs ? 'labs' : ''}"><strong>${m.name}</strong><span>${m.body}</span><em>${m.now ? t.now : m.labs ? t.labs : t.soon}</em></li>`)
    .join('');

  const models = t.models
    .map((m) => `<tr><td>${m.role}</td><td>${m.model}</td><td class="num">${m.size}</td></tr>`)
    .join('');

  const news = t.news
    .map((n) => `<li><time datetime="${n.date}">${n.date}</time><strong>${n.title}</strong><span>${n.body}</span></li>`)
    .join('');
  const chart = `../assets/full-duplex-bench-dark${lang === 'en' ? '' : '.zh-CN'}.svg`;

  const steps = t.steps.map((s) => `<li>${s}</li>`).join('');
  const reqs = t.reqs.map((s) => `<li>${s}</li>`).join('');
  const docs = t.docs
    .map((d) => `<a class="card link" href="${doc(d.href)}"><h3>${d.title}</h3><p>${d.body}</p></a>`)
    .join('');

  const releaseList = recent.length
    ? recent
        .map((r) => {
          const changes = r.changes
            .slice(0, 6)
            .map((c) => `<li><a href="${esc(c.url)}">#${c.number}</a> ${esc(c.title)}</li>`)
            .join('');
          return `
          <li class="release">
            <div class="release-head">
              <a href="${esc(r.url)}"><strong>v${esc(r.version)}</strong></a>
              ${r.prerelease ? `<span class="tag">${t.prerelease}</span>` : ''}
              <time datetime="${esc(r.date)}">${esc(r.date)}</time>
            </div>
            ${changes ? `<ul>${changes}</ul>` : `<p><a href="${esc(r.url)}">${t.releaseNotes} →</a></p>`}
          </li>`;
        })
        .join('')
    : `<li class="release"><p><a href="${REPO_URL}/releases/latest">${t.releasesEmpty}</a></p></li>`;

  const media = lang === 'en' ? 'en' : 'zh';
  const videoSrc = `../assets/${media}/demo.mp4`;

  return `<!DOCTYPE html>
<html lang="${t.htmlLang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(t.title)}</title>
<meta name="description" content="${esc(t.description)}">
<link rel="canonical" href="${SITE_URL}${lang}/">
<link rel="alternate" hreflang="zh-CN" href="${SITE_URL}zh-cn/">
<link rel="alternate" hreflang="en" href="${SITE_URL}en/">
<link rel="alternate" hreflang="x-default" href="${SITE_URL}">
<meta property="og:type" content="website">
<meta property="og:title" content="${esc(t.title)}">
<meta property="og:description" content="${esc(t.description)}">
<meta property="og:image" content="${SITE_URL}assets/${media}/demo-poster.jpg">
<meta property="og:url" content="${SITE_URL}${lang}/">
<meta name="theme-color" content="#0b0d12">
<link rel="icon" href="../assets/favicon.ico" sizes="32x32">
<link rel="icon" href="../assets/openvoice-mark.svg" type="image/svg+xml">
<link rel="icon" href="../assets/favicon-32.png" type="image/png" sizes="32x32">
<link rel="apple-touch-icon" href="../assets/apple-touch-icon.png">
<link rel="stylesheet" href="../site.css">
<script src="../site.js" defer></script>
</head>
<body data-lang="${lang}" data-repo="${REPO}">
<a class="skip" href="#main">${t.skip}</a>
<header class="top">
  <div class="wrap bar">
    <a class="brand" href="./"><img src="../assets/openvoice-mark.svg" alt="" width="28" height="28"><span>OpenVoice</span></a>
    <nav class="nav" aria-label="Sections">${nav}</nav>
    <div class="tools">
      <a class="lang" href="../${other}/" hreflang="${messages[other].htmlLang}" data-set-lang="${other}">${other === 'en' ? 'EN' : '中文'}</a>
      <a class="gh" href="${REPO_URL}" aria-label="GitHub"><svg viewBox="0 0 16 16" aria-hidden="true"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z"/></svg></a>
    </div>
  </div>
</header>

<main id="main">
  <section class="hero">
    <div class="glow" aria-hidden="true"></div>
    <div class="wrap hero-inner">
      <img class="mark" src="../assets/openvoice-mark.svg" alt="" width="88" height="88">
      ${badge}
      <a class="news-pill" href="#benchmarks"><span>${t.newsPill.tag}</span>${t.newsPill.text} →</a>
      <h1>${t.heroTitle}</h1>
      <p class="lead">${t.heroLead}</p>
      ${liveDemo(t)}
      <div class="cta">
        ${downloadButton('download')}
        <a class="btn ghost" href="#source">${t.sourceInstall}</a>
      </div>
      <p class="fine">${t.requirementsShort}</p>
      <p class="local"><svg aria-hidden="true" viewBox="0 0 24 24"><path d="M12 3 5 6v5c0 4.5 3 8.3 7 10 4-1.7 7-5.5 7-10V6l-7-3Z"/></svg>${t.heroLocal}</p>
    </div>
  </section>

  <section id="demo" class="section">
    <div class="wrap">
      <h2>${t.demoTitle}</h2>
      <p class="sub">${t.demoLead}</p>
      <div class="video">
        <video controls preload="none" playsinline poster="../assets/${media}/demo-poster.jpg" width="1280" height="720">
          <source src="${videoSrc}" type="video/mp4">
          <p>${fill(t.videoFallback, {src: videoSrc})}</p>
        </video>
      </div>
    </div>
  </section>

  <section id="benchmarks" class="section bench">
    <div class="wrap">
      <h2>${t.benchTitle}</h2>
      <p class="sub">${t.benchLead}</p>
      <figure class="bench-chart"><img src="${chart}" alt="${esc(t.benchAlt)}" width="800" height="610" loading="lazy"></figure>
      <p class="sub small">${fill(t.benchNote, vars)}</p>
    </div>
  </section>

  <section id="why" class="section why">
    <div class="wrap">
      <h2>${t.whyTitle}</h2>
      <ul class="why-list">${why}</ul>
    </div>
  </section>

  <section id="features" class="section">
    <div class="wrap">
      <h2>${t.featuresTitle}</h2>
      <p class="sub">${t.featuresLead}</p>
      <div class="fgroups">${features}</div>
      <h3 class="roadmap-title">${t.roadmapTitle}</h3>
      <ol class="roadmap">${roadmap}</ol>
      <p class="sub small">${t.roadmapLead}</p>
    </div>
  </section>

  <section id="models" class="section">
    <div class="wrap">
      <h2>${t.modelsTitle}</h2>
      <p class="sub">${fill(t.modelsLead, vars)}</p>
      <div class="table">
        <table>
          <thead><tr><th>${t.modelsHead.role}</th><th>${t.modelsHead.model}</th><th class="num">${t.modelsHead.size}</th></tr></thead>
          <tbody>${models}</tbody>
        </table>
      </div>
      <p class="sub small">${t.modelsNote}</p>
    </div>
  </section>

  <section id="install" class="section">
    <div class="wrap">
      <h2>${t.installTitle}</h2>
      <div class="install">
        <div class="card">
          <h3>${t.stepsTitle}</h3>
          <ol class="steps">${steps}</ol>
          <p class="small muted">${t.stepsNote}</p>
          <div class="cta left">${downloadButton('download-install')}</div>
        </div>
        <div class="side">
          <div class="card">
            <h3>${t.reqTitle}</h3>
            <ul class="ticks">${reqs}</ul>
          </div>
          <div class="card" id="source">
            <h3>${t.sourceTitle}</h3>
            <p>${fill(t.sourceBody, vars)}</p>
            <pre><code>git clone ${REPO_URL}.git
cd OpenVoice
python3 -m venv .venv
.venv/bin/pip install -r host/requirements.txt
.venv/bin/python -m host.sessions</code></pre>
          </div>
        </div>
      </div>
      <h3 class="docs-title">${t.docsTitle}</h3>
      <div class="docs">${docs}</div>
    </div>
  </section>

  <section id="releases" class="section">
    <div class="wrap">
      <h2>${t.releasesTitle}</h2>
      <h3 class="roadmap-title">${t.newsTitle}</h3>
      <ol class="news">${news}</ol>
      <h3 class="roadmap-title">${t.releasesListTitle}</h3>
      <p class="sub">${t.releasesLead}</p>
      <ul class="releases">${releaseList}</ul>
      <p><a class="btn ghost" href="${REPO_URL}/releases">${t.releasesAll} →</a></p>
    </div>
  </section>

  <section id="help" class="section">
    <div class="wrap">
      <h2>${t.helpTitle}</h2>
      <div class="help">
        <div class="help-links">
          <a class="card link" href="${REPO_URL}/issues/new/choose"><h3>${t.helpIssues}</h3><p>${t.helpIssuesBody}</p></a>
          <a class="card link" href="${REPO_URL}"><h3>${t.helpStar} ★</h3><p>${t.helpStarBody}</p></a>
          <a class="card link" href="${doc('docs/code-standards.md')}"><h3>${t.helpContribute}</h3><p>${t.helpContributeBody}</p></a>
        </div>
        <figure class="card wechat">
          <img src="../assets/openvoice-dev-group-wechat-qr.png" alt="${esc(t.wechatAlt)}" width="220" height="220" loading="lazy">
          <figcaption><h3>${t.helpWechat}</h3><p>${t.helpWechatBody}</p></figcaption>
        </figure>
      </div>
    </div>
  </section>
</main>

<footer class="foot">
  <div class="wrap foot-inner">
    <div class="brand"><img src="../assets/openvoice-mark.svg" alt="" width="24" height="24"><span>OpenVoice</span><small>${t.footerTag}</small></div>
    <p class="small muted"><a href="${REPO_URL}/blob/main/LICENSE">${t.footerLicense}</a> · <a href="https://github.com/ThinkFlowLab">ThinkFlowLab</a></p>
  </div>
</footer>
</body>
</html>
`;
}

// The root page: sends the visitor to the language they chose before, or their browser's, or Chinese.
export function renderRoot() {
  return `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>OpenVoice</title>
<link rel="alternate" hreflang="zh-CN" href="${SITE_URL}zh-cn/">
<link rel="alternate" hreflang="en" href="${SITE_URL}en/">
<link rel="icon" href="assets/favicon.ico" sizes="32x32">
<link rel="icon" href="assets/openvoice-mark.svg" type="image/svg+xml">
<link rel="icon" href="assets/favicon-32.png" type="image/png" sizes="32x32">
<link rel="apple-touch-icon" href="assets/apple-touch-icon.png">
<script>
(function () {
  var saved = null;
  try { saved = localStorage.getItem('openvoice-lang'); } catch (e) {}
  var nav = (navigator.languages && navigator.languages[0]) || navigator.language || '';
  var lang = saved === 'en' || saved === 'zh-cn' ? saved : /^zh/i.test(nav) ? 'zh-cn' : 'en';
  location.replace(lang + '/' + location.hash);
})();
</script>
<noscript><meta http-equiv="refresh" content="0; url=zh-cn/"></noscript>
<style>body{background:#0b0d12;color:#e7e9ee;font:16px -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;display:grid;place-items:center;min-height:100vh;margin:0}a{color:#7dd3fc}</style>
</head>
<body><p><a href="zh-cn/">中文</a> · <a href="en/">English</a></p></body>
</html>
`;
}

export async function build(out, releases) {
  await rm(out, {recursive: true, force: true});
  await mkdir(out, {recursive: true});
  await cp(join(here, 'assets'), join(out, 'assets'), {recursive: true});
  await cp(join(root, 'docs/assets/openvoice-dev-group-wechat-qr.png'), join(out, 'assets/openvoice-dev-group-wechat-qr.png'));
  for (const chart of ['full-duplex-bench-dark.svg', 'full-duplex-bench-dark.zh-CN.svg']) {
    await cp(join(root, 'docs', chart), join(out, 'assets', chart));
  }
  await cp(join(here, 'site.css'), join(out, 'site.css'));
  await cp(join(here, 'site.js'), join(out, 'site.js'));
  await writeFile(join(out, '.nojekyll'), '');
  await writeFile(join(out, 'index.html'), renderRoot());
  for (const lang of LANGS) {
    await mkdir(join(out, lang), {recursive: true});
    await writeFile(join(out, lang, 'index.html'), renderPage(lang, releases));
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const out = resolve(process.argv[2] || join(here, 'dist'));
  const releases = await fetchReleases();
  await build(out, releases);
  const latest = latestOf(releases);
  console.log(`site: built ${out} (${latest ? `latest ${latest.tag}` : 'no release data'})`);
}
