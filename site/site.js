// The OpenVoice site's only script:
// - remember the language the visitor picked, for the root page's redirect;
// - point the download buttons at the latest release, in case it came out after the site was built;
// - motion: the hero's live demo, sections that fade in as they scroll into view, and cards lit under the pointer.
// Without it the page still works: the build wrote the links, and the demo shows its first example, finished.
// With "reduce motion" on, nothing moves: the demo shows each example finished, and switches only on a click.
(function () {
  'use strict';

  document.querySelectorAll('[data-set-lang]').forEach(function (a) {
    a.addEventListener('click', function () {
      try { localStorage.setItem('openvoice-lang', a.getAttribute('data-set-lang')); } catch (e) {}
    });
  });
  try { localStorage.setItem('openvoice-lang', document.body.dataset.lang); } catch (e) {}

  var still = window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches;

  // Live demo: type what was said, strike what clean-up drops, then type the result.
  (function () {
    var box = document.querySelector('[data-live]');
    if (!box) return;
    var modes;
    try { modes = JSON.parse(box.querySelector('[data-live-modes]').textContent); } catch (e) { return; }
    var tabs = box.querySelectorAll('[data-mode]');
    var raw = box.querySelector('[data-raw]');
    var out = box.querySelector('[data-out]');
    var heard = box.querySelector('[data-heard]');
    var outLabel = box.querySelector('[data-out-label]');
    var run = 0, current = 0, timer = null;
    var wide = document.body.dataset.lang === 'en';

    function wait(ms, id) {
      return new Promise(function (ok, stop) {
        timer = setTimeout(function () { id === run ? ok() : stop(); }, ms);
      });
    }
    function parts(text) {
      return text.split(/(\[[^\]]*\])/).filter(Boolean).map(function (p) {
        return p.charAt(0) === '[' ? {text: p.slice(1, -1), drop: true} : {text: p, drop: false};
      });
    }
    function select(i) {
      current = i;
      tabs.forEach(function (t, j) { t.setAttribute('aria-selected', String(j === i)); });
      heard.textContent = modes[i].heard;
      outLabel.textContent = modes[i].out;
    }
    function finished(i) {
      select(i);
      raw.innerHTML = '';
      parts(modes[i].raw).forEach(function (p) {
        var span = document.createElement('span');
        span.textContent = p.text;
        if (p.drop) span.className = 'drop struck';
        raw.appendChild(span);
      });
      out.textContent = modes[i].result;
    }
    function play(i) {
      var id = ++run;
      clearTimeout(timer);
      select(i);
      raw.textContent = '';
      out.textContent = '';
      box.classList.remove('done');
      box.classList.add('listening');
      var step = wide ? 34 : 75;
      var chain = wait(300, id), drops = [];
      parts(modes[i].raw).forEach(function (p) {
        var span = document.createElement('span');
        if (p.drop) { span.className = 'drop'; drops.push(span); }
        chain = chain.then(function () { raw.appendChild(span); });
        Array.from(p.text).forEach(function (ch) {
          chain = chain.then(function () { span.textContent += ch; return wait(step, id); });
        });
      });
      chain
        .then(function () { box.classList.remove('listening'); return wait(350, id); })
        .then(function () { drops.forEach(function (d) { d.classList.add('struck'); }); return wait(drops.length ? 650 : 200, id); })
        .then(function () {
          box.classList.add('typing');
          var c = wait(0, id);
          Array.from(modes[i].result).forEach(function (ch) {
            c = c.then(function () { out.textContent += ch; return wait(wide ? 22 : 45, id); });
          });
          return c;
        })
        .then(function () { box.classList.remove('typing'); box.classList.add('done'); return wait(2800, id); })
        .then(function () { play((i + 1) % modes.length); })
        .catch(function () {});
    }

    tabs.forEach(function (t, j) {
      t.addEventListener('click', function () { still ? finished(j) : play(j); });
    });
    if (still) return;
    // Start when the demo is on screen; stop when it isn't, and pick up from the same example.
    if ('IntersectionObserver' in window) {
      new IntersectionObserver(function (entries) {
        if (entries[0].isIntersecting) play(current);
        else { run++; clearTimeout(timer); finished(current); box.classList.remove('listening', 'typing'); }
      }).observe(box);
    } else {
      play(0);
    }
  })();

  if (!still && 'IntersectionObserver' in window) {
    // Fade sections in as they scroll into view; cards in a row follow one another.
    var items = document.querySelectorAll('.section h2, .section .sub, .why-list li, .fgroup-intro, .fgroup-items li, .roadmap li, .table, .install .card, .docs .card, .release, .help .card, .video');
    var seen = new IntersectionObserver(function (entries) {
      entries.forEach(function (e) {
        if (e.isIntersecting) { e.target.classList.add('in'); seen.unobserve(e.target); }
      });
    }, {rootMargin: '0px 0px -8% 0px'});
    items.forEach(function (el) {
      var i = Array.prototype.indexOf.call(el.parentNode.children, el);
      el.style.setProperty('--d', Math.min(i, 8) * 60 + 'ms');
      el.classList.add('reveal');
      seen.observe(el);
    });

    // Light under the pointer.
    document.querySelectorAll('.why-list li, .fgroup-intro, .fgroup-items li, .card, .release, .roadmap li').forEach(function (el) {
      el.classList.add('lit');
      el.addEventListener('pointermove', function (e) {
        var r = el.getBoundingClientRect();
        el.style.setProperty('--mx', e.clientX - r.left + 'px');
        el.style.setProperty('--my', e.clientY - r.top + 'px');
      });
    });
  }

  var repo = document.body.dataset.repo;
  if (!repo || !window.fetch) return;

  fetch('https://api.github.com/repos/' + repo + '/releases/latest', {headers: {Accept: 'application/vnd.github+json'}})
    .then(function (res) { return res.ok ? res.json() : null; })
    .then(function (r) {
      if (!r || !/^macos-v\d+\.\d+\.\d+$/.test(r.tag_name)) return;
      var dmg = (r.assets || []).filter(function (a) { return /\.dmg$/.test(a.name); })[0];
      if (!dmg) return;
      var version = r.tag_name.replace(/^macos-v/, '');
      var size = (dmg.size / 1e9).toFixed(1) + ' GB';
      document.querySelectorAll('[data-download]').forEach(function (a) {
        a.href = dmg.browser_download_url;
        var sub = a.querySelector('[data-download-sub]');
        if (sub) sub.textContent = sub.textContent.split(' · v')[0] + ' · v' + version + ' · ' + size;
      });
      var badge = document.getElementById('release-badge');
      if (badge) {
        badge.href = r.html_url;
        var v = badge.querySelector('[data-latest-version]');
        if (v && /^v/.test(v.textContent)) v.textContent = 'v' + version;
      }
    })
    .catch(function () {});
})();
