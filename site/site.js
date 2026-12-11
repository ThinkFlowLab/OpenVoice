// The OpenVoice site's only script. Two jobs:
// - remember the language the visitor picked, for the root page's redirect;
// - point the download buttons at the latest release, in case it came out after the site was built.
// Without it the page still works: the build already wrote the links.
(function () {
  'use strict';

  document.querySelectorAll('[data-set-lang]').forEach(function (a) {
    a.addEventListener('click', function () {
      try { localStorage.setItem('openvoice-lang', a.getAttribute('data-set-lang')); } catch (e) {}
    });
  });
  try { localStorage.setItem('openvoice-lang', document.body.dataset.lang); } catch (e) {}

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
