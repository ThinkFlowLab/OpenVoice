# Contributor CI Matrix

## Select checks by impact

Start with the behavior that changes. Trace callers, indirect dependencies, shared interfaces, compatibility, failure and recovery paths, and privacy. Combine rows for cross-module work. For new or unlisted behavior, derive checks from the implementation and existing policy. Identify missing regression coverage and add the applicable tests with the product change. Existing suites only cover the cases they exercise. Run all applicable required checks and any additional checks needed to verify the change. [Code standards](code-standards.md)

| Change | Applicable checks alongside focused regression tests |
| --- | --- |
| Python or Rust Host internals | [Affected Host suite](#host-and-contracts), plus its black-box contract when observable behavior can change. Check the [macOS bundle](#macos-app) when Rust runtime or packaging is affected. |
| Shared API, auth, discovery, error envelopes, or runner/fixtures | [Both affected Host suites and contracts](#host-and-contracts), API docs/spec and affected client paths. Validate runner helpers separately. Check intentional [Rust Host differences](../host/macos-rust/README.md). |
| VAD, segmentation, push-to-talk, streaming | Host suites/contracts and applicable [positive speech, numerical parity and device capture](#extended-verification). |
| Clean-up, replacements, translation, summary, speaker labels, respond, MCP or notes | Affected Host suites, contract scenarios and parity fixtures. Compare [live quality](#extended-verification) when outputs can change, and verify consent and authorization when actions or data routes change. |
| Worker lifecycle, durable jobs, storage | Host suites and applicable contracts. Check restart, recovery, old data and client-visible state where affected. |
| macOS UI, settings, onboarding, credentials, permissions, capture or insertion | [Swift build/tests and Mac dictation](#macos-app). Exercise affected migration, startup or recovery paths and Host integration. |
| Runtime, bundle, release scripts | Affected build/tests, bundled Host contract and [candidate verification](#candidate-and-publication). Run offline gate tests for verifier changes. |
| HarmonyOS | Relevant [simulated tests, HAP and device checks](#harmonyos). Check runtime inputs or native bridge separately when affected. |
| Docs, models/assets, site or Factory | Corresponding [docs, repository, Site or schema checks](#docs-repository-site-and-factory). An API edit also needs affected Host checks. |
| CI selection or dependencies | Reproduce affected jobs and compare trigger, skip and failure behavior with the actual workflow inputs. |

The workflows define automated execution. Use this matrix to select and reproduce checks, and the linked module docs for detailed setup. When sources disagree, investigate the discrepancy before choosing a check. Update the affected references when jobs, commands or prerequisites change.

## CI jobs and blocking policy

[CI](../.github/workflows/ci.yml) runs on pull requests, merge groups and pushes to `dev` or `main`. [Site](../.github/workflows/site.yml) runs independently for PRs and `main` pushes touching `site/**`, `docs/assets/openvoice-dev-group-wechat-qr.png` or `.github/workflows/site.yml`, and on manual dispatch. If none of its event filters match, there may be no Site run to inspect.

Every job below can fail its workflow when it runs. **Required** means the [documented merge policy](code-standards.md#review) requires the four named checks on the exact head being merged. For `app`, GitHub accepts a conditional job skip as a status check outcome. The public rulesets for [`dev`](https://github.com/ThinkFlowLab/OpenVoice/rules/28908145) and [`main`](https://github.com/ThinkFlowLab/OpenVoice/rules/29249688) listed the same four required contexts when checked on 2026-12-25. Ask a maintainer to confirm any additional classic branch protection, which requires authenticated access. A workflow failure alone does not establish GitHub merge enforcement. Changes to required checks need explicit adoption.

| Job / responsible area | Condition and runner | Reproduction and evidence to record | Observed / provisional budget / job timeout | Blocking |
| --- | --- | --- | --- | --- |
| `host` / Python Host and offline release gate | Ubuntu, routine. Host setup, lint and tests require `host/requirements.txt`. | [Python Host](#host-and-contracts). Lint and pytest counts, including the gate tests. | 52–66 s / 3 min / — | Required |
| `experimental-python-contract` / contract runner and Python Host | Ubuntu, routine. Positive speech omitted. | [Runner and Python contract](#host-and-contracts). Runner checks, scenario results and speech skip. | 44–65 s / 3 min / 20 min | Workflow |
| `rust-host-contract` / Rust Host and shared contract | Ubuntu, routine. Positive speech omitted. | [Rust checks and debug contract](#host-and-contracts). Host test counts, build and scenario results. | 172–233 s / 6 min / 25 min | Workflow |
| `repo-rules` / tracked assets, licensing and HarmonyOS text | Ubuntu, routine. | [Repository rules](#docs-repository-site-and-factory). Record failing paths or checker results. | 4–10 s / 1 min / — | Required |
| `docs` / contributor docs and API spec | Ubuntu, routine. README pairing runs on PRs, spec validation when the file exists. | [Docs checks](#docs-repository-site-and-factory). Record validator, README, size and link results. | 8–12 s / 1 min / — | Required |
| `changes` / CI selection | Ubuntu, routine. Both outputs are true if the comparison base is unavailable. | [Selection](#reproduce-job-selection). Record event, revisions, paths and both outputs. | 4–6 s / 1 min / — | Workflow; dependent jobs use its outputs |
| `factory` / Factory blueprint and schemas | Ubuntu, when `changes.factory` is true. | [Factory checks](#docs-repository-site-and-factory). Schema SHA and pytest counts. | Unmeasured / 3 min provisional allowance for schema checkout and pip / — | Workflow |
| `app` / Swift App and bundled Rust Host | `xcode-27`, when `changes.app` is true. | [macOS App](#macos-app). Swift counts, release Host build and real-speech contract result. | 310–458 s / 12 min / 30 min | Required, conditional |
| Site `build` / website | Ubuntu, each Site run. Uses the PR revision on PRs and `main` otherwise. Uploads Pages artifact only outside PRs in the canonical repository. | [Site checks](#docs-repository-site-and-factory). Test counts, build log and artifact when uploaded. | 6–15 s / 2 min / — | Workflow; gates Site deploy |
| Site `deploy` / GitHub Pages | Ubuntu, after successful `build`, outside PRs in `ThinkFlowLab/OpenVoice`. Needs GitHub Actions as Pages source and the `github-pages` environment. | Inspect the `deploy` job and resulting page URL. For release updates, check that the download points to the published version. Local testing ends at the static build. | 10–11 s / 2 min / — | Site deployment |

Ubuntu means `ubuntu-latest`. Record the Actions run and revision for CI evidence. Observations are successful job execution ranges, excluding queue time, from five [CI runs](https://github.com/ThinkFlowLab/OpenVoice/actions/workflows/ci.yml?query=created%3A2026-12-24) (IDs `51633899969`, `51633867380`, `51628479434`, `51625889304`, `51621815669`) and four Site runs (`50448783046`, `50443235464`, `50441394509`, `50206647762`). Budgets are provisional planning allowances based on that sample and setup variability. Allow extra time for queue, downloads and cold caches. `—` means no job timeout is set in YAML. See the workflow for tighter step timeouts. Use a budget overrun to investigate logs and runner conditions.

### Reproduce job selection

Use `git diff --name-only <base> <tested-commit>` with the pathspecs in the `changes` job. For a PR, compare its base SHA with the checked-out PR merge commit. For a merge group, use the group base and tested group commit. For a push, use the before SHA and tested push commit. Confirm the `Changed files` log if the two revisions are unclear. Missing, all-zero or unresolvable base runs both jobs.

`app` selects `apps/macos`, `host/macos-rust` and `tests/contract` excluding Markdown in those trees, plus `.github/workflows/ci.yml`. `factory` selects `factory.yaml`, `runners/`, `workers/`, `.github/test_factory.py`, `.github/factory-requirements.txt` and `.github/workflows/ci.yml`. A job skip describes the diff seen by CI. For verification, assess behavior even when its dependencies fall outside those paths.

## Local reproduction

Run commands from the repository root unless indicated. Use the same toolchain as CI where practical and report any difference.

### Host and contracts

- **Python Host.** Use Python 3.12 and ffmpeg for compressed uploads. Install with `python -m pip install -r host/requirements.txt pytest ruff 'PyYAML>=6,<7'`. Run `ruff check host --select E9,F` and `python -m pytest -q host`. To reproduce the complete CI test step on Ubuntu, run `python -m pytest -q host .github/release/test_gate.py`. Run the gate tests on Unix with symlink support and shell tools. The `host` suite fakes model backends and checks HTTP method/path and `/v1/listen` routing against the spec.
- **Rust Host and contract runner.** Set `manifest` to `host/macos-rust/Cargo.toml` or `tests/contract/Cargo.toml` in a Unix shell. With stable Rust, rustfmt and Clippy, run `cargo fmt --manifest-path "$manifest" --check`, `cargo clippy --locked --manifest-path "$manifest" --all-targets -- -D warnings` and `cargo test --locked --manifest-path "$manifest"`. The runner unit tests exercise helpers. Run the black-box checks separately.
- **Black-box contracts.** On Unix with the same toolchains and locked crates available, use `cargo run --locked --manifest-path tests/contract/Cargo.toml -- --host-cmd 'python -m host.sessions'` for Python. The routine Python contract uses PCM and uncompressed WAV, so it can run without ffmpeg. For Rust, run the build and debug contract commands from `rust-host-contract` in [CI](../.github/workflows/ci.yml). Use the isolated loopback stubs, coverage list and offline procedure in the [contract README](../tests/contract/README.md). The contract exercises a subset of shared behavior.

### macOS App

Run `swift build` and `swift test` in `apps/macos` on a compatible Mac with Xcode. For the bundled Host check, follow the `app` steps in [CI](../.github/workflows/ci.yml) to build the release-mode Rust Host in a scratch `.app`, then run its contract with the verified PCM. This exercises real speech detection with stub inference. For permissions and insertion, launch a runnable `.app` built with `apps/macos/scripts/build-app.sh` using the [macOS setup](../apps/macos/README.md).

For each affected dictation mode on a Mac with the models loaded, dictate one sentence into TextEdit and one into a browser text field. Confirm each lands at the cursor exactly once without delayed duplicates. Repeat with microphone or Accessibility permission removed and check the app identifies the missing access. Where affected, also verify release after Stop, repeated sessions, startup, interruption and Host recovery. Record steps and observations, preferably with a screen recording using approved test data outside Git.

### HarmonyOS

Follow the [HarmonyOS README](../apps/harmonyos/README.md) for DevEco/SDK setup, debug signature and HAP build, and its tray, shortcuts, preferences, insertion and microphone permission simulations. Use the [C++17 harness](../apps/harmonyos/README.md#native-input-injection-bridge) for native bridge ownership. For runtime inputs, run `python -m pytest -q scripts/test_runtime_inputs.py` from `apps/harmonyos` and verify the actual pinned archives and wheels when they change. Record DevEco and SDK versions, signature result, version code and digest for the HAP, then report relevant authorized device checks and limitations. CI currently runs only the HarmonyOS BOM checker and its tests. Scope device claims to integrated behavior and keep HarmonyOS rollout independent. Shared failures affecting macOS still count for macOS release readiness.

### Docs, repository, Site and Factory

- **Docs.** Use `pipx run openapi-spec-validator docs/openapi.yaml`, `lychee --offline --include-fragments './**/*.md'` and `wc -c < AGENTS.md` (maximum 4096 bytes). For PRs, check both root READMEs against the same merge diff as the workflow. [Exact docs steps](../.github/workflows/ci.yml)
- **Repository rules.** Use the `repo-rules` steps in Bash on a clean checkout with Git, GNU tools and Python. They check tracked audio extensions, `du -k` sizes over 5120 KiB, licences and NOTICE entries for the model extensions listed there, and run `python3 apps/harmonyos/scripts/check_bom.py` and `python3 apps/harmonyos/scripts/test_check_bom.py`. [Exact repository steps](../.github/workflows/ci.yml)
- **Site.** With Node 22, run `node --test site/build.test.mjs`, then `node site/build.mjs <scratch-output-directory>`. Use a disposable output path because the builder replaces it. Inspect the generated pages. The build queries public releases and can fall back to the Releases page offline. Record which path you observed. [Site workflow](../.github/workflows/site.yml)
- **Factory.** With Python 3.12, check out `warpdotdev/open-factory-spec` at the revision pinned in `factory`, install `.github/factory-requirements.txt`, then run `FACTORY_SCHEMAS=/path/to/open-factory-spec/schemas python -m pytest -q .github/test_factory.py`. This validates the schema and references. Agent workflow execution needs separate evidence. [Factory job steps](../.github/workflows/ci.yml)

## Extended verification

- **Positive Silero speech.** Use `--silero-pcm` with the [verified fixture and preparation steps](../tests/contract/README.md#public-speech-fixture). Both Ubuntu jobs deliberately skip it and still run silence checks. The macOS bundled Rust Host runs the positive case. For Python or other affected builds, run it locally with the corresponding Host command. A rejected fixture fails the run. Check source and PCM digests, byte count and conversion before debugging the Host.
- **Behavioral and numerical parity.** Reuse the checked-in Python-derived fixtures and focused Rust tests for affected behavior. Review generated diffs and intentional differences. For Unicode changes, `PYTHONPATH=. python3.12 host/macos-rust/tests/fixtures/noise_parity.py --full /tmp/noise-parity-full.json` also regenerates tracked fixtures and the Rust casefold table, so use a scratch checkout. Run `NOISE_PARITY_FULL=/tmp/noise-parity-full.json cargo test --locked --manifest-path host/macos-rust/Cargo.toml noise_removal_matches_python_everywhere -- --ignored`. For Silero numerical parity, use `SILERO_PCM=/path/to/speech.pcm SILERO_REF="$(cat /path/to/reference.json)" cargo test --locked --manifest-path host/macos-rust/Cargo.toml silero_parity -- --ignored`. Supply matching 16 kHz PCM16 and JSON array text of Python probabilities for the same complete frames. Record how the reference was produced. Repository guidance does not provide a turnkey reference generator. The separate `silero_speed` test measures runtime. [Rust Host procedures](../host/macos-rust/README.md)
- **Real models.** For clean-up or respond prompts, run `python -m host.eval.quality --host <host-origin> --out <output-file>` against a running Host and compare failures with `dev` on the same model. Use the [evaluation README](../host/eval/README.md) for routes and options. Inspect representative passing and failing outputs. Apply similarly targeted live checks when recognition or model-backed behavior changes. Record the model revision, settings and results. Use Apple silicon with 16 GB for local model, latency, memory and dictation verification.
- **Device evidence.** Use a trusted build, an authorized device and synthetic or approved data. Record device, OS, toolchain, build/artifact identity, model configuration and observed behavior. Keep recordings, private transcripts and credentials out of Git and shared logs. Local inference is the default. Keep untrusted PR code away from persistent device runners and signing credentials. Capture limitations explicitly, including #307 nightly and reliability work that lacks a routine job.

## Candidate and publication

Follow the [release procedure](verification/README.md) and [D-010](decisions/D-010-native-gate.md) for release acceptance. For local bundle checks, run `./scripts/release.sh` and `./scripts/release-verify.sh <dmg>` from `apps/macos`, following its [release instructions](../apps/macos/README.md#release). Alternatively use an authorized manual candidate run. Record the verifier result, exact SHA and DMG digest, and byte comparison with Latest with the files or packages explaining the difference. Test verifier changes offline with `python -m pytest -q .github/release/test_gate.py` in a Unix checkout with LF shell scripts, symlink support and `jq`.

| Release workflow / area | Trigger, runner and budget | Procedure, evidence and consequence |
| --- | --- | --- |
| [Candidate](../.github/workflows/macos-candidate.yml) / macOS packaging | Successful same-repository `main` push CI or manual dispatch. `build` on `xcode-27` (90 min timeout), `sign` on `macos-15` after build (30 min), `verify` on `xcode-27` after build and sign (20 min), `size` on Ubuntu after sign (5 min). Reserve a build window up to these limits, plus queue and signing approval. | Use the release procedure and exact workflow steps. Signing needs the `release-signing` environment and approval. Trace run/attempt and SHA to the verified signed artifact and size report. Build, signing and verification must succeed for candidate eligibility. `size` is advisory and can fail independently. |
| [Promotion](../.github/workflows/macos-promote.yml) / verification and release | Manual receipt on Ubuntu, then `promote` on `dev` after receipt with `macos-public` approval (15 min timeout), then `site` after successful promotion on Ubuntu. Allow time to measure both DMGs and obtain review before the publication run. | Use the release procedure for the receipt, verifier and fingerprint. The receipt and gate failures block publication. The post-promotion job dispatches Site for `main`, where Pages evidence is checked separately. |

Candidate and promotion timing is unmeasured here. The native gate compares Latest and the exact candidate on the same designated 16 GB Apple-silicon Mac with five process-cold launches and 50 warm speech-end-to-paste trials per build. Both medians must tie or improve, with correct insertion and complete evidence. Record retained relaunch separately, plus memory and service logs, and preserve all attempts. Verify the released digest and Site link after publication. PR checks and nightly results cannot substitute for the gate. The [QR reminder](../.github/workflows/wechat-qr-reminder.yml) is scheduled Site maintenance and has no contributor verification gate.

## Evidence and troubleshooting

In **Checked:** record the tested revision and environment, each applicable command or Actions run, status and pass/fail/skip counts, plus behavior observed and remaining coverage gaps. Refresh affected evidence after changes or rebases. Distinguish simulated, live model and device runs.

| Status | Example and first diagnostic |
| --- | --- |
| Passed | Rust runner helper tests succeeded. Record their counts and report the Host contract separately. |
| Skipped | `app` has no matching paths, or the Ubuntu contract omitted positive speech by design. Check the `changes` output and base or the fixture option. |
| Failed | An executed contract returned the wrong close code. Record the expected and observed result, revision and reproduction. For setup failures, identify the toolchain, lockfile, cache or network error separately from product failures. |
| Blocked | Applicable dictation or device verification could not run without an authorized device or compatible Xcode/SDK. Name the missing prerequisite and record any completed simulated checks separately. |

For a Swift compile failure, check Xcode/SDK compatibility and the selected developer directory. If CI is green but dictation fails, reproduce using the App bundle and check permission ownership and the App–Host path on a Mac. When replaying a known regression, link the prior issue and include platform, model revision where relevant, and failure logs with test data only.
