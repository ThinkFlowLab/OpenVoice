# Cold-start baseline (#245)

MacBook Air (Mac14,2), Apple M2, 16 GiB, macOS 27.2.1 (26B131), 2026-12-17.
Models already downloaded (Qwen3-ASR-1.7B, Qwen3-4B-Instruct). Method:
[`measure-cold-start.sh`](../../apps/macos/scripts/measure-cold-start.sh), five
process-cold launches each. It quits everything, launches the app, times the
host's `/v1/capabilities` and the speech server's `/v1/models` against the
same clock, then sends one fixture utterance to `POST /v1/dictate` on the
host directly.

| | identity | host ready (median) | speech model ready (median) | first dictation done: median (min–max) |
|---|---|---:|---:|---:|
| release | macos-v0.1.219 (vLLM) | 1.3 s | 38.7 s | **42.9 s** (32.5–49.4 s) |
| candidate | `dev` @ `8841a96` (mlx-audio, #219+#248) | 0.8 s | 3.0 s | **4.2 s** (4.1–6.6 s) |

Median drops from 42.9 s to 4.2 s, a **90% reduction** — well past the 20%
target in #215's December plan. #212 can close on this number.

Raw per-run numbers: [`cold-start-baseline.json`](cold-start-baseline.json).

## What this does not cover yet

- **Real microphone input and OS paste.** This measures the host's
  `/v1/dictate` endpoint directly, the same shortcut used in #245's earlier
  comments, not the Swift client's actual audio capture and clipboard paste
  into a focused app. A signed build with Microphone/Accessibility/Input
  Monitoring already granted is needed to close that gap; ad hoc signing
  resets those grants on every rebuild, which blocked it in this pass (see
  `apps/macos/README.md`, "a stable local certificate").
- **Memory (#245 item 4.3).** Early per-process RSS samples from this script
  were inconsistent (post-dictation lower than idle for the app and host
  processes, which isn't physically plausible for a few seconds of work) and
  are not reported here. The sampling method needs another pass — likely
  sampling a few times and taking a median, or checking for a pid-reuse race
  during the speech servers' own subprocess spawns — before the numbers can
  be trusted.
- **The kept-loaded relaunch** (#219's "keep models loaded after quitting"),
  which #215's plan asks to report separately from a true cold start. A
  measurement run was started but not completed in this pass.

## Reproducing

```sh
# release: the current public Latest
gh release download "$(gh api repos/ThinkFlowLab/OpenVoice/releases/latest -q .tag_name)" \
    -R ThinkFlowLab/OpenVoice -p '*.dmg' -D release
hdiutil attach -nobrowse -readonly -mountpoint /tmp/ov-release release/*.dmg
cp -R /tmp/ov-release/OpenVoice.app ./release.app
hdiutil detach /tmp/ov-release

# candidate: a local build of dev (needs uv: https://docs.astral.sh/uv/)
OPENVOICE_WITH_HOST=1 OPENVOICE_WITH_RUNTIME=1 apps/macos/scripts/build-app.sh release

apps/macos/scripts/measure-cold-start.sh ./release.app release 5
apps/macos/scripts/measure-cold-start.sh apps/macos/.build/OpenVoice.app candidate 5
```
