---
name: openvoice-verify
description: Choose and run the checks an OpenVoice change needs, and report the evidence for its PR.
---

Select every row the change affects, including shared behavior and indirect dependencies. Check every affected implementation, even if CI skips it. Derive unlisted checks from the implementation and [code standards](../../../docs/code-standards.md). Check coverage of regressions, compatibility, failure and recovery.

In **Checked:** give the commit, commands, machine and toolchain (Mac model, macOS and Xcode versions) or CI run, and pass, fail and skip counts. Separate simulated, live-model and device evidence. Note gaps and relevant model or artifact IDs. Explain each applicable check that did not run. Use **Skipped** for an explicit skip condition and **Blocked** for a missing prerequisite. A check whose machine you don't have is reported as blocked, never as passed.

Run every applicable check below. Use Python 3.12, Host requirements, pytest, ruff and ffmpeg for Python Host checks. Use Xcode for Swift and 16 GB Apple silicon for local models, latency, memory and dictation.

| Change | Check | Evidence |
| --- | --- | --- |
| [Python Host or API](../../../docs/contributor-ci-matrix.md#host-and-contracts) | `ruff check host --select E9,F`; `python -m pytest -q host` | Lint and test counts. Model backends are faked. |
| [Rust Host](../../../docs/contributor-ci-matrix.md#host-and-contracts) | In `host/macos-rust`, run `cargo fmt --check`, `cargo clippy --locked --all-targets -- -D warnings` and `cargo test --locked`. | Lint and test counts. |
| [Shared behavior or contracts](../../../docs/contributor-ci-matrix.md#host-and-contracts) | Run affected Host suites and contracts. For Python use `cargo run --locked --manifest-path tests/contract/Cargo.toml -- --host-cmd 'python -m host.sessions'`. See the linked Rust and runner steps. | Per-Host results and fixture details. |
| [Clean-up or respond prompts](../../../docs/contributor-ci-matrix.md#extended-verification) | `python -m host.eval.quality` against a running Host | Failures compared with `dev` on the same model. |
| [macOS App](../../../docs/contributor-ci-matrix.md#macos-app) | In `apps/macos`, run `swift build`, `swift test` and `scripts/build-app.sh`; do the dictation check below. | Counts and observed dictation and permission results. |
| [Runtime, bundle or release](../../../docs/contributor-ci-matrix.md#candidate-and-publication) | In `apps/macos`, run `scripts/release.sh` then `scripts/release-verify.sh <dmg>`, or run `macos-candidate` on the branch. For verifier changes, run `python -m pytest -q .github/release/test_gate.py` on Unix. | Verifier result, byte difference from Latest and its cause. Follow D-010 for publication. |
| [Site](../../../docs/contributor-ci-matrix.md#docs-repository-site-and-factory) | `node --test site/build.test.mjs` | Test counts. |
| [Factory](../../../docs/contributor-ci-matrix.md#docs-repository-site-and-factory) | Check out the schema revision pinned in CI, run `python -m pip install -r .github/factory-requirements.txt` and `FACTORY_SCHEMAS=/path/to/open-factory-spec/schemas python -m pytest -q .github/test_factory.py`. | Schema commit and test counts. |
| [Docs](../../../docs/contributor-ci-matrix.md#docs-repository-site-and-factory) | `pipx run openapi-spec-validator docs/openapi.yaml`; `lychee --offline --include-fragments './**/*.md'`; `wc -c < AGENTS.md` (max 4096). Change both root READMEs together. | Each check's result. |
| [New files, models or assets](../../../docs/contributor-ci-matrix.md#docs-repository-site-and-factory) | Run the linked `repo-rules` checks for recordings, file sizes and model licences. | Paths, sizes and model attributions. |
| [HarmonyOS](../../../docs/contributor-ci-matrix.md#harmonyos) | For runtime inputs run `python -m pytest -q scripts/test_runtime_inputs.py` in `apps/harmonyos`. Use the linked procedures for affected simulations, HAP and device checks. | Test counts, signature and device results as applicable. |

## Dictation on a Mac

Open the built app and let the models load. For each affected mode, dictate into TextEdit and a browser text field. Confirm the text lands at the cursor exactly once with no delayed paste. Repeat with microphone or Accessibility permission removed and check the app says what is missing. Record the steps and results, preferably with a screen recording.

When a run finds a gap, add the test or the row here in the same PR.
