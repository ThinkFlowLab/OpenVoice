# Site

The OpenVoice website, https://thinkflowlab.github.io/OpenVoice/, in Chinese (`/zh-cn/`) and English (`/en/`).
The root page sends a visitor to the language they picked before, or their browser's.

Plain HTML and CSS from one Node script, with no dependencies:

| File | What it is |
| --- | --- |
| `build.mjs` | Writes the site into a folder: both language pages, the root page, the assets |
| `messages.mjs` | Every string, in both languages (the test checks they have the same keys) |
| `site.css`, `site.js` | Styles; the script remembers the language and refreshes the download link |
| `assets/` | The mark and icons, and the demo video and its poster per language |
| `build.test.mjs` | `node --test site/build.test.mjs` |

The download button and the release notes come from the GitHub API when the site is built: the newest release
that isn't a pre-release and has its DMG. Without API access the button opens the Releases page. In the browser,
`site.js` asks for the latest release again, so the button is current even before the next build.

## Build and preview

```sh
node --test site/build.test.mjs
node site/build.mjs /tmp/openvoice-site/OpenVoice   # GITHUB_TOKEN=... raises the API rate limit
python3 -m http.server 8000 --directory /tmp/openvoice-site
# open http://127.0.0.1:8000/OpenVoice/
```

## Deploy

`.github/workflows/site.yml` deploys main to GitHub Pages when the site changes on main, after every published
macOS release (the release workflow starts it on main), and when run by hand. Pull requests run the tests and a build only. GitHub Pages must use
"GitHub Actions" as its source, and the `github-pages` environment must allow deployments from `main`.

## Media

The demo videos come from the promo video (Chinese and English cuts): 1280 px H.264 with
`+faststart`, about 3 MB each. Keep new media under a few MB; the repo carries every version of it.
The docs themselves stay in `docs/` and the site links to them on GitHub.
