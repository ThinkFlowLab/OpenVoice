# Code Standards

What every OpenVoice PR carries and what reviewers check before approving. The product rules these serve (Local First, milestones, Labs, the one streaming route, asking before acting) are in [AGENTS.md](../AGENTS.md); they are not repeated here.

## Every PR

- **One change, small.** Aim for under 200 changed lines. A larger PR explains why it can't be split. For a stacked feature, base each PR on the one before it and title it with its area. Review the full diff between each PR's base and head.
- **Tests with the code.** Host behaviour is tested in `host/` with the model servers faked (`httpx.MockTransport`), so CI needs no models. A bug fix comes with the test that would have caught it.
- **Docs with the code, in the same PR:**
  - an API change updates [reference.md](reference.md) and, for HTTP, [openapi.yaml](openapi.yaml) (CI checks HTTP methods and paths against the spec and verifies the `/v1/listen` WebSocket);
  - a subsystem change updates its doc in [subsystems/](subsystems/README.md), describing the code as merged, never an API that doesn't exist yet;
  - `README.md` and `README.zh-CN.md` change together (CI checks this). Other docs are English only; an older Chinese page such as `product-definition.zh-CN.md` may stay, and the English page is the reference.
- **Description:** what changes and why, a **Checked:** section saying what was actually run (tests, a live run, on which machine), `Closes #N` for its issue, and `Depends on #N` in a stack.
- **Label and milestone:** one of the existing labels, and the milestone the feature belongs to (Listen, Meetings, Speak, See, Converse). Later-milestone work lands behind `OPENVOICE_LABS=1`.
- **Commits:** the subject starts with the area (`host:`, `docs:`, `ci:`, `apps/macos:`) and says what changes; the body says why.

## Host (Python)

- Python 3.12. CI runs `ruff check host --select E9,F` (syntax errors, undefined names, unused imports) and `pytest -q host`.
- **Fail soft after recognition.** A clean-up, translation or answer that fails returns the transcript with a warning; only recognition failures are errors (reference.md, principle 1).
- **No content in logs.** Log names, sizes, timings and error types, never audio, transcripts, arguments or tool results.
- **Nothing leaves the device by default.** Model routes default to loopback. The host ignores environment proxy settings for model requests (`trust_env=False`). Sending data to an off-device model server, even on a private network, requires the user's opt-in for that stage. Document every off-device data path in the API reference.
- **Bounded everything.** Queues, caches, uploads and waits have a limit and say what happens at it.
- Comments say why, not what. A known shortcut is marked `shortcut:` with what it gives up.
- New dependencies go in `host/requirements.txt` with a reason in the PR. A bundled model needs its licence next to it and a line in `NOTICE` (CI checks this); no recordings and no file over 5 MB in the repository (CI checks both).

## Clients

- **HarmonyOS PC:** CI does not build HAPs. Follow the [Windows build instructions](../apps/harmonyos/README.md) with DevEco Studio. In **Checked:** record the commit, Studio and SDK versions, build and signature verification results, and any device checks run or skipped.
- **macOS (`apps/macos`):** Swift 6 language mode with strict concurrency, no compiler warnings, built with `scripts/build-app.sh`. CI's `app` job runs `swift build` and `swift test` on macOS 27 with Xcode 27 when `apps/macos` (other than its Markdown) or `ci.yml` changes. The PR's **Checked:** section still names the Xcode version and what was run on a Mac, such as the app itself.
- **Web:** none on `main` yet. Any client talks only to the host's API ([integrating.md](integrating.md)), never to model servers.

## Review

Before approving, a reviewer checks:

1. The change does what the description says, and the **Checked:** section is plausible for it.
2. Tests cover the new behaviour and the failure paths, not just the happy path.
3. Nothing breaks the AGENTS.md rules: no data leaving the device without opt-in, no second streaming route, actions ask first, later milestones behind Labs.
4. Limits and failures are handled: what happens when a model is down, slow, cut off (`finish_reason: "length"`) or returns nonsense.
5. The docs listed under "Every PR" are updated, and describe the code as it is.
6. Third-party code, prompts and models carry their licence and attribution.

A blocking problem gets **Request changes** with the fix; a suggestion that can wait is marked non-blocking. PRs merge only when `host`, `repo-rules`, `docs` and `app` pass on the exact head being merged, with the approval [contributors.md](contributors.md#4-review-and-merge) asks for. A stack merges in order with merge commits, so each later PR keeps applying cleanly; a standalone PR is squash-merged.

## Agent-facing text

Agents read `AGENTS.md` in every session and the docs when they need them, so every line costs context. This audit is a standing rule, re-run whenever the docs change materially (a new subsystem doc, a reorganisation, a milestone starting):

1. **Inventory** the agent-facing text: `AGENTS.md`, `docs/`, any skills or rules files.
2. **Classify** each item:
   - *restates the code or the spec* → delete it and link the code, `reference.md` or `openapi.yaml`;
   - *a rule a machine can check* → make it a test, a lint or a CI step, and delete the prose;
   - *a judgment call that can't be checked* (architecture rationale, cross-subsystem invariants, why a limit is what it is) → keep it, short.
3. **Prove the rest earns its place.** A large doc stays only if agent transcripts show it is opened and changes what gets done; one that isn't is cut down or folded into an index.

## What CI enforces

| Check | Job | Where |
|---|---|---|
| Lint and tests, models faked | `host` | `.github/workflows/ci.yml` |
| HTTP methods and paths match `openapi.yaml`, and `/v1/listen` is the only WebSocket | `host` | `host/sessions/test_contract.py` |
| `openapi.yaml` is valid | `docs` | `ci.yml` |
| `README.md` and `README.zh-CN.md` change together | `docs` | `ci.yml` |
| Links between repository files resolve | `docs` | `ci.yml` (lychee, offline) |
| `AGENTS.md` stays under 4 KB | `docs` | `ci.yml` |
| No recordings, no file over 5 MB, every bundled model licensed and in `NOTICE` | `repo-rules` | `ci.yml` |
| Open Factory definitions match the pinned 0.2.0 schemas and the blueprint references valid workers, runners and stages (not required; runs when they change) | `factory` | [CI](../.github/workflows/ci.yml), [factory tests](../.github/test_factory.py) |
| The macOS app builds and its tests pass, when it changed | `app` | `ci.yml` |

A rule that can become a check belongs in this table, not in prose.
