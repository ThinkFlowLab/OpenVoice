# Contributor CI Matrix

## Select checks by impact

Start with what users or callers can observe. Follow shared interfaces and indirect dependencies to find other affected implementations.
Combine the applicable rows. For new behavior, derive checks from the implementation and [code standards](code-standards.md).
Run the required checks and add focused tests for uncovered behavior. Include failure and recovery where they can change.

| Change | Checks |
| --- | --- |
| Host internals or shared API | Run the [affected Host suites and contracts](#host-and-contracts). Cover affected clients and verify [intentional Rust differences](../host/macos-rust/README.md). |
| Contract runner or fixtures | Run the runner checks and both Host contracts. |
| VAD, segmentation or streaming | Check affected Host paths and use [positive speech, parity or device evidence](#extended-verification) as applicable. |
| Clean-up, translation, summary, respond or notes | Check affected Host behavior and parity. Use [live models](#extended-verification) when outputs can change. Test consent and authorization when data routes or actions change. |
| Worker lifecycle, durable jobs or storage | Check restart, recovery, old data and client-visible state where affected. |
| macOS App | Run [Swift checks and Mac dictation](#macos-app). Test migration, startup, recovery and Host integration where affected. |
| Runtime, bundle or release scripts | Check affected builds and the bundled Host. Use [candidate verification](#candidate-and-publication) as applicable. |
| HarmonyOS | Choose the affected [simulation, HAP, device, native bridge or runtime input checks](#harmonyos). |
| Docs, assets, Site or Factory | Run the [corresponding checks](#docs-repository-site-and-factory). For API changes, add Host checks. |
| CI selection or dependencies | Reproduce affected jobs. Compare their trigger, skip and failure behavior with the workflow. |

## CI jobs and blocking policy

Read [CI](../.github/workflows/ci.yml) for each job's trigger, runner and limits. It covers pull requests, merge groups and pushes to `dev` or `main`. [Site](../.github/workflows/site.yml) uses its own path filters and manual dispatch. Both workflows define which steps run.

The [merge policy](code-standards.md#review) requires `host`, `repo-rules`, `docs` and `app` twice: on the PR's head (`pull_request`), and in the merge queue (`merge_group`), on the PR merged onto the latest `dev` after any PRs ahead of it. A branch need not be up to date with `dev`, because the queue tests the combination that lands. A push to `dev` runs CI once more. The public [dev ruleset](https://github.com/ThinkFlowLab/OpenVoice/rules/28908145) and [main ruleset](https://github.com/ThinkFlowLab/OpenVoice/rules/29249688) list the same four checks. Ask a maintainer to confirm any additional classic branch protection.

| Job / area | Local checks and evidence | Blocking | Budget |
| --- | --- | --- | --- |
| `host` / Python Host and offline gates | [Lint and tests](#host-and-contracts). Record results and counts. | Required | 3 min |
| `experimental-python-contract` / runner and Python Host | [Runner and contract checks](#host-and-contracts). Record scenario results and the speech skip. | Workflow | 3 min |
| `rust-host-contract` / Rust Host and contract | [Rust checks and contract](#host-and-contracts). Record lint, counts and scenarios. | Workflow | 6 min |
| `repo-rules` / assets and licensing | [Asset, licence and BOM checks](#docs-repository-site-and-factory). Record failing paths or checker results. | Required | 1 min |
| `docs` / docs and API spec | [Docs checks](#docs-repository-site-and-factory). Record validator, README, size and link results. | Required | 1 min |
| `changes` / CI selection | [Reproduce selection](#reproduce-job-selection). Record revisions, paths and outputs. | Workflow; selects dependent jobs | 1 min |
| `factory` / Factory schema | [Schema checks](#docs-repository-site-and-factory). Record schema SHA and counts. | Workflow when selected | 3 min |
| `app-build` / Swift App and bundled Rust Host | [Swift and bundled contract checks](#macos-app). Record Swift counts and the real-speech contract result. | Workflow when selected; feeds `app` | 12 min |
| `app` / App merge gate | [Gate regression tests](#reproduce-job-selection). Record the gate result and its dependencies. | Required | Unmeasured |
| Site `build` / website | [Site tests and static build](#docs-repository-site-and-factory). Record counts and build result. | Workflow; gates deploy | 2 min |
| Site `deploy` / Pages | Build locally, then check the deployed URL in Actions. Record the run and the public download link. | Site deployment | 2 min |

Budgets are provisional planning allowances. Check workflow timeouts in YAML and allow for queue time and cold caches. Record the Actions run and revision for CI evidence. Jobs marked **Workflow** can fail the workflow without being required status checks.

Rust Host formatting, Clippy and unit tests run in `rust-host-contract`. The required `app` gate relies on `app-build` for the bundled Host contract. Rust Host unit, format and Clippy checks therefore do not currently gate merges through required status checks. Making `rust-host-contract` required is pending under [#307](https://github.com/ThinkFlowLab/OpenVoice/issues/307). Run those checks for applicable changes.

### Reproduce job selection

Read the `changes` job in [CI](../.github/workflows/ci.yml) for the current comparison base and pathspecs. Run `git diff --name-only <base> <tested-commit>` with those pathspecs, or inspect the job log. Use the actual event and tested commit. Check the job separately from behavior that reaches code outside its path filters.

The Ubuntu `app` gate waits for `changes` and `app-build`. It requires successful change detection and valid selection outputs. It accepts `app-build` success when selected, or a skip when the selector explicitly says `false`. An intentional skip needs no Mac runner. Inspect the gate log if selection fails, outputs are missing or invalid, or the build fails or is cancelled.

With Bash, pytest and PyYAML installed, run `python -m pytest -q .github/test_app_gate.py` to exercise the gate's shell step locally. Check scheduling and the required status separately in GitHub Actions.

Put rules that can be checked automatically in CI and link the checks here.

## Local reproduction

Run commands from the repository root unless a section specifies another directory. Report any toolchain differences from CI. If code, docs and CI disagree, check the source before choosing a command.

### Host and contracts

- **Python Host.** Use Python 3.12 and ffmpeg for compressed uploads. Install `host/requirements.txt`, pytest, ruff and `PyYAML>=6,<7`. Run `ruff check host --select E9,F` and `python -m pytest -q host`. This uses fake models and covers HTTP routes and `/v1/listen`. To reproduce the full CI test step on Unix, run `python -m pytest -q host .github/release/test_gate.py .github/test_app_gate.py`.
- **Rust Host and runner.** With stable Rust, rustfmt and Clippy, set `manifest` to `host/macos-rust/Cargo.toml` or `tests/contract/Cargo.toml`. Run `cargo fmt --manifest-path "$manifest" --check`, `cargo clippy --locked --manifest-path "$manifest" --all-targets -- -D warnings` and `cargo test --locked --manifest-path "$manifest"`. Runner unit tests check helpers. Run the Host contract separately.
- **Black-box contracts.** On Unix, run `cargo run --locked --manifest-path tests/contract/Cargo.toml -- --host-cmd 'python -m host.sessions'` for Python. Use the build and invocation steps in the [Rust contract job](../.github/workflows/ci.yml) for Rust. The [contract README](../tests/contract/README.md) lists the scenarios and explains the loopback stubs and offline setup. For shared changes, run every affected implementation even when CI skips a job.

### macOS App

On a Mac with compatible Xcode, run `swift build` and `swift test` in `apps/macos`. Follow the [`app-build` job](../.github/workflows/ci.yml) to verify the release-mode Rust Host with the speech fixture. This uses real VAD and stub inference.

Build with `apps/macos/scripts/build-app.sh` and launch the [App bundle](../apps/macos/README.md) so permission prompts belong to the App. Let the models load. For each affected mode:

1. Dictate one sentence into TextEdit and one into a browser text field.
2. Check that text lands at the cursor exactly once with no delayed paste.
3. Repeat with microphone or Accessibility permission removed. Check that the App identifies what is missing.

When affected, also verify microphone release after Stop, repeated sessions, startup, interruption and Host recovery. Record the steps and observations. Prefer a screen recording with approved test data outside Git.

### HarmonyOS

Use the [HarmonyOS README](../apps/harmonyos/README.md) for DevEco and SDK setup, a signed debug HAP and the tray, shortcut, preference, insertion and microphone simulations. Use the [C++17 harness](../apps/harmonyos/README.md#native-input-injection-bridge) for the native bridge. From `apps/harmonyos`, run `python -m pytest -q scripts/test_runtime_inputs.py` for runtime-input changes. Check the pinned archives and wheels when they change.

Report DevEco and SDK versions, signature result, HAP version code and digest. Record observations on an authorized device for behavior already integrated. Routine CI runs the BOM checks. HarmonyOS ships independently. Shared failures that affect macOS still count for macOS release readiness.

### Docs, repository, Site and Factory

- **Docs.** Run `pipx run openapi-spec-validator docs/openapi.yaml`, `lychee --offline --include-fragments './**/*.md'` and `wc -c < AGENTS.md` (maximum 4096 bytes). Check both root READMEs against the PR merge diff. [Docs job](../.github/workflows/ci.yml)
- **Repository rules.** Use Bash, Git, GNU tools and Python on a clean checkout. Run the [repo-rules job steps](../.github/workflows/ci.yml) for tracked audio, file size, model licences and NOTICE entries. Run `python3 apps/harmonyos/scripts/check_bom.py` and `python3 apps/harmonyos/scripts/test_check_bom.py` for the BOM checks.
- **Site.** With Node 22, run `node --test site/build.test.mjs` and `node site/build.mjs <scratch-output-directory>`. Use a disposable output path because the builder replaces it. Inspect the generated pages. Record whether the build used release data or the offline Releases-page fallback.
- **Factory.** With Python 3.12, check out the schema revision pinned in the [factory job](../.github/workflows/ci.yml). Install `.github/factory-requirements.txt`. Run `FACTORY_SCHEMAS=/path/to/open-factory-spec/schemas python -m pytest -q .github/test_factory.py`. Record schema validation separately from any agent workflow execution.

## Extended verification

- **Positive Silero speech.** Use `--silero-pcm` and the [verified fixture](../tests/contract/README.md#public-speech-fixture). The Ubuntu contracts exercise silence and omit positive speech. The bundled Rust Host check includes positive speech. For another affected build, run the same case with its Host command. If the fixture is rejected, check conversion, byte count and digests first.
- **Parity.** Use the checked-in Python-derived fixtures and focused Rust tests. Review intentional differences. For Unicode changes, run `PYTHONPATH=. python3.12 host/macos-rust/tests/fixtures/noise_parity.py --full /tmp/noise-parity-full.json` in a scratch checkout because it rewrites tracked files. Run `NOISE_PARITY_FULL=/tmp/noise-parity-full.json cargo test --locked --manifest-path host/macos-rust/Cargo.toml noise_removal_matches_python_everywhere -- --ignored`. For Silero, supply `SILERO_PCM` and `SILERO_REF` to `cargo test --locked --manifest-path host/macos-rust/Cargo.toml silero_parity -- --ignored`. Use matching 16 kHz PCM16 and JSON array text of Python probabilities for the same complete frames. Record how the reference was produced. Use `silero_speed` for timing. [Rust Host procedures](../host/macos-rust/README.md)
- **Real models.** For clean-up or respond prompts, run `python -m host.eval.quality --host <host-origin> --out <output-file>` against a running Host. Compare failures with `dev` on the same model. Inspect representative passing and failing outputs. Use focused live checks for other model-backed changes. Record the model revision, settings and results. Use 16 GB Apple silicon for local model, latency, memory and dictation checks. [Evaluation options](../host/eval/README.md)
- **Device evidence.** Use a trusted build, an authorized device and synthetic or approved data. Use local inference by default. Keep untrusted PR code away from persistent device runners and signing credentials. Keep recordings, private transcripts and credentials out of Git and shared logs. Record the device, OS, toolchain, artifact, model configuration and observed behavior.

## Candidate and publication

For a bundle check, run `./scripts/release.sh` and `./scripts/release-verify.sh <dmg>` from `apps/macos` or use an authorized [candidate run](../.github/workflows/macos-candidate.yml). Record the verifier result, SHA, DMG digest and bytes against Latest. Explain size differences. For verifier changes, run `python -m pytest -q .github/release/test_gate.py` on Unix with LF shell scripts, symlinks and `jq`.

Use the [release procedure](verification/README.md) and [D-010](decisions/D-010-native-gate.md) for publication. Compare Latest and the exact candidate on the same designated 16 GB Apple-silicon Mac. Use five process-cold launches and 50 warm speech-end-to-paste trials per build. Both medians must tie or improve. Incorrect insertion or missing evidence blocks publication. The comparison is required even when PR and nightly checks pass. Record retained relaunches separately, plus memory and service logs. Preserve all attempts. Follow the [promotion workflow](../.github/workflows/macos-promote.yml) and verify the published digest and Site download link.

## Evidence and troubleshooting

In **Checked:** record the revision, environment and commands or Actions run. Give the outcome, counts and remaining coverage gaps. Keep simulated, live-model and device results distinct. Refresh evidence when a change or rebase affects it.

| Status | Example and first diagnostic |
| --- | --- |
| Passed | Runner helper tests succeeded. Record their counts separately from the Host contract. |
| Skipped | `app-build` has no matching paths, or an Ubuntu contract omitted positive speech by design. Check the selection log or fixture option. |
| Failed | The contract returned the wrong close code. Give the expected and observed result and a reproduction command. For setup failures, identify the missing toolchain, dependency or network access. |
| Blocked | An applicable dictation or device check cannot run without a compatible Mac, SDK or authorized device. Name the missing prerequisite. |

For Swift build failures, check Xcode and the selected developer directory. If CI passes but dictation fails, reproduce from the App bundle and check permissions and the App–Host path. For a recurring regression, link the prior issue and include the platform, model revision when relevant and logs using test data.
