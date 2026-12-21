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
| Bundle, runtime, release scripts | `scripts/release.sh`, then `scripts/release-verify.sh <dmg>`, or a by-hand `macos-candidate` run on the branch | `release-verify` line, DMG bytes against the latest release (a `macos-candidate` run gives both) |
| Site | `node --test site/build.test.mjs` | pass count |
| Open Factory (`factory.yaml`, `workers/`, `runners/` or validation changes) | Clone the spec at the revision in [CI](../../../.github/workflows/ci.yml), `pip install -r .github/factory-requirements.txt`, then `FACTORY_SCHEMAS=/path/to/open-factory-spec/schemas python -m pytest -q .github/test_factory.py` | spec commit and test counts |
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

- Follow the [native release procedure](../../../docs/verification/README.md) (#245). Check the
  current public and exact candidate DMGs on the same 16 GB Mac. Require five process-cold launches
  to first correct TextEdit paste and 50 warm in-session speech ends to correct paste per build.
  Both medians must be at or below Latest. Ties pass. Any slowdown, missing evidence or incorrect
  paste blocks promotion. Separate retained relaunch and record memory and service logs.
- Test the verifier offline with `python -m pytest -q .github/release/test_gate.py`.
- A PR that touches startup, without a full release comparison: run
  [`measure-cold-start.py`](../../../apps/macos/scripts/measure-cold-start.py)
  with `--build dev=… --build branch=…`, at least five runs each, and report
  the before-and-after medians of #264's cold-start targets, failures
  included: C1-lite (launch to a correct `/v1/dictate` result, a lighter C1
  with no microphone or paste), C2 (host spawned to `/v1/listen` accepting a
  session) and C3 (speech server spawned to its first transcription). See
  [`docs/verification/cold-start-baseline.md`](../../../docs/verification/cold-start-baseline.md)
  for the current baseline and what it doesn't cover yet (real mic and paste, a 16 GiB Mac).
- DMG size (#200): bytes against the latest published release, and which
  files or packages explain the difference.

When a run finds a gap, add the test or the row here in the same PR.
