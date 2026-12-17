# Architecture

OpenVoice is a voice input method that runs on your own computer. An endpoint captures speech and inserts text; a
Personal Host turns speech into text and answers; local model servers do the inference. This page is the map. Each
part's detail is in [docs/subsystems](docs/subsystems/README.md), and the HTTP and WebSocket API in
[docs/reference.md](docs/reference.md).

[![Architecture overview](docs/architecture-overview.svg)](docs/architecture-overview.svg)

## The parts

| Part | Where | What it does |
| --- | --- | --- |
| Endpoint: the macOS app | `apps/macos` (Swift) | Menu bar app. Holds the hotkey, records the microphone, streams audio to the host, shows the overlay, and pastes the result at the cursor of the focused app. Starts the host and model servers it carries and restarts them if they exit (`HostSupervisor`). |
| Endpoint: HarmonyOS PC | [apps/harmonyos](apps/harmonyos/README.md) (ArkTS) | A native tray owns one restorable ArkUI configuration window; closing the window hides it, and system Exit quits. It does not yet capture audio or connect to the host. |
| Personal Host | `host/` (Python) | HTTP and WebSocket server on `127.0.0.1:8765`. Detects the end of speech, calls the speech model, cleans up, translates, summarises or answers with the text model, and calls MCP tools after the user confirms. Routes each stage to its model (`host/router`). |
| Model servers | `host/workers/start_local.sh` | OpenAI-compatible servers on loopback: speech on 8100 (fast speech on 8103), text on 8101, optional translation on 8102 and embeddings for notes on 8106. vLLM with vllm-metal on a Mac; the Cohere speech models run on mlx-audio (`host/workers/cohere_asr.py`). |
| Cloud providers | the host's router | Optional. Any stage can use another server instead, only after the user opts in for that stage. |
| Website | `site/` | The download page, rebuilt for each release. |

`native/`, `plugins/` and `client/` are reserved for later milestones and hold no code yet. `build/` is for build
output, and `third_party/` for vendored code; both are empty.

## How dictation flows

1. A tap of the hotkey starts a session, and another tap or Esc ends it. With a modifier-key hotkey you can instead
   hold it to talk (Settings → Hold a hotkey to talk); a shortcut hotkey such as ⌥Space starts and stops with a press.
   The app opens the `/v1/listen` WebSocket and streams 16 kHz mono PCM.
2. With voice detection enabled, the host splits speech at pauses. In push-to-talk mode it treats the whole press
   as one utterance. Live partial transcripts use the fast speech model when configured. The session's speed setting
   selects the model for the final transcript.
3. The text model cleans the transcript up (fillers, self-corrections, the app's style and the vocabulary), or
   translates, summarises or answers, by the session's mode.
4. The host returns results on the same socket. Transcribe and Translate normally paste into the focused app and
   restore the clipboard. Pasting requires Accessibility permission. With **Insert: After I confirm**, the app holds
   the text as a draft until the user confirms. Agent streams answers into its own window.

A recording that isn't streamed (a file, or a long job) goes to `POST /v1/dictate` or `/v1/jobs` instead.

## Rules the design keeps

- **Local First.** Audio, transcripts and notes stay on the computer. Model routes default to loopback, and nothing
  goes to another server without the user's consent for that stage.
- **One streaming route.** Audio streams to the host only through `/v1/listen`; new streaming needs extend it.
  Recordings that aren't streamed are uploaded to `/v1/dictate` or `/v1/jobs`.
- **Ask before acting.** An MCP tool that changes anything runs only after the user confirms.
- **Fail soft after recognition.** If clean-up, translation or an answer fails, the user still gets the transcript.
- **Later milestones behind Labs.** Speaker labels, speech output and full duplex stay off by default until their
  milestones.

These are the product rules in [AGENTS.md](AGENTS.md); the code-level rules are in
[docs/code-standards.md](docs/code-standards.md).

## Builds and releases

`apps/macos/scripts/release.sh` bundles the host, Python and the model runtime into the app and builds the disk image;
the models download on first use. Green pushes to `main` build candidates for [native verification](docs/verification/README.md).
