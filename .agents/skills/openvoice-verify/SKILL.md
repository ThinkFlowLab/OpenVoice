---
name: openvoice-verify
description: Choose and run the checks an OpenVoice change needs, and report the evidence for its PR.
---

Find the rows below that the diff touches and run every one. Report in the
PR's **Checked:** section: the commit, the machine (Mac model, macOS and
Xcode version, or CI), the commands, and pass, fail and skip counts. Keep
faked-model tests, live runs and skipped checks apart. A check whose machine
you don't have is reported as blocked, never as passed.

## Machines

- Host tests: any OS with Python 3.12, `pip install -r host/requirements.txt
  pytest ruff`, and ffmpeg (one test compresses an upload), as in CI.
- App build and tests: macOS with Xcode (CI uses `xcode-27`).
- Models, latency, memory, dictation: Apple silicon with 16 GB.

## Feature map

| Change | Check | Evidence |
| --- | --- | --- |
| Host, API, `/v1/listen` | `ruff check host --select E9,F`, `python -m pytest -q host` (models faked; includes the `openapi.yaml` contract test) | pass counts |
| Clean-up or respond prompts | `python -m host.eval.quality` against a running host ([host/eval](../../../host/eval/README.md)) | failures compared with `dev`, same model |
| macOS app | `swift build` and `swift test` in `apps/macos`; `scripts/build-app.sh` for a runnable app | pass counts; then the dictation check below |
| Bundle, runtime, release scripts | `scripts/release.sh`, then `scripts/release-verify.sh <dmg>`, or a by-hand `macos-release` run on the branch without "publish" | `release-verify` line, DMG bytes against the latest release (a release run's summary gives both) |
| Site | `node --test site/build.test.mjs` | pass count |
| Docs, `README.md`, `AGENTS.md`, `openapi.yaml` | `pipx run openapi-spec-validator docs/openapi.yaml`; `README.md` and `README.zh-CN.md` in the same PR; `wc -c < AGENTS.md` at most 4096; links: `lychee --offline --include-fragments './**/*.md'` | each result |
| New files, models, assets | no audio files, nothing over 5 MB, a `LICENSE` and a `NOTICE` line for each bundled model (the `repo-rules` job in `.github/workflows/ci.yml`) | file list and sizes |

## Dictation on a Mac

Faked tests can't show this. Build with `scripts/build-app.sh`, open the app
and let the models load. Then, for each mode the change touches:

1. Dictate one sentence into TextEdit and one into a browser text field.
2. Check the text lands at the cursor, once, with nothing left over later.
3. Repeat with the microphone or Accessibility permission removed: the app
   must say what is missing.

Report the steps and what appeared. A screen recording is the best evidence.

## Startup and size

- Cold start (#212): quit the app and the host, then time from launch to the
  first dictation that pastes text. Five runs; report the median, minimum and
  maximum, and the timings in `~/Library/Logs/OpenVoice/asr.log`.
- DMG size (#200): bytes against the latest published release, and which
  files or packages explain the difference.

When a run finds a gap, add the test or the row here in the same PR.
