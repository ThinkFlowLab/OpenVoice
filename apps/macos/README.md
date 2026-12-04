# OpenVoice macOS Client

A native Swift/SwiftUI menu-bar app: tap a hotkey to start listening
hands-free, keep talking across as many sentences as you like, tap the
same hotkey again to stop. Everything is pasted at the cursor.

Three hotkeys, three modes (Settings → Hotkeys):

- **Transcribe** — pastes the raw transcript.
- **Translate** — translates into the language set in Settings, then pastes.
- **Agent** — answers what you said (spoken Q&A, with conversation
  history across utterances in one session), then pastes the answer.
  Called "respond" in `DictationMode`/the host API; shown as "Agent" in
  the UI. Unlike the other two, Agent doesn't use the transient overlay
  HUD — it opens a persistent window (`AgentChatWindowController.swift`)
  that keeps every exchange on screen, appending new ones instead of
  replacing, across as many Agent sessions as you start.

All three stream continuously to the local host's `/v1/listen` WebSocket
(`../../host`) — raw PCM16 audio out, live partial text and a final
result per sentence in. The host's own Silero VAD finds where each
sentence starts and ends; nothing runs on the client beyond capturing and
streaming the microphone (`PCMStreamer.swift`). Every model the host
talks to runs on this Mac; nothing leaves the device.

No Xcode required — builds with the Swift Package Manager (just Xcode
Command Line Tools: `xcode-select --install`).

## What's here

Key files under `Sources/OpenVoice/`:

- `OpenVoiceApp.swift` — app entry point, `MenuBarExtra` + windows scenes
- `DictationController.swift` — owns the hands-free session loop for all
  three hotkeys
- `HotkeyManager.swift` — global tap-to-toggle hotkey detection
- `PCMStreamer.swift` — continuous 16kHz mono mic capture for `/v1/listen`
- `HostListenSession.swift` — the `/v1/listen` WebSocket client
- `HostClient.swift` — REST calls to the host: non-streaming `/v1/dictate`,
  health, speaker enrolment
- `AudioRecorder.swift` — one-shot WAV recording, used only by the
  speaker-enrolment flow in Settings
- `TextInjector.swift` — clipboard + simulated ⌘V paste
- `OverlayWindowController.swift` / `OverlayContentView.swift` — the
  floating status/result HUD (Transcribe/Translate only)
- `AgentChatWindowController.swift` — the persistent, appending chat
  window Agent mode uses instead
- `MainWindowView.swift` + `VocabularyView.swift` / `HistoryView.swift` /
  `SettingsView.swift` — the tabbed window
- `AppSettings.swift` / `VocabularyStore.swift` / `HistoryStore.swift` —
  persisted state

## Building and running it

```bash
cd apps/macos
./scripts/build-app.sh          # debug build
open .build/OpenVoice.app
```

`swift build` alone only produces a bare executable — macOS won't show the
Microphone/Input Monitoring/Accessibility permission prompts correctly, or
respect `LSUIElement` (no Dock icon), for anything that isn't a real `.app`
bundle. `build-app.sh` does that wrapping: builds, assembles
`Contents/{MacOS,Resources}` + `Info.plist`, and code-signs it (required
even for local, unsigned runs — macOS won't launch certain entitled
operations on a completely unsigned binary).

No App Sandbox entitlement is ever added by this path — good, because
global hotkey monitoring and posting synthetic paste events don't work
inside the sandbox. This app has to ship unsandboxed either way.

**If permissions seem to reset every time you rebuild**: that's ad-hoc
signing's known instability — each rebuild can get treated as a "new app"
by TCC (the permissions system). Fix: create a local "Code Signing"
certificate in Keychain Access (Certificate Assistant → Create a
Certificate → type Code Signing), then build with:

```bash
OPENVOICE_SIGN_IDENTITY="Your Cert Name" ./scripts/build-app.sh
```

A stable signing identity keeps the same grant across rebuilds.

## Permissions

Three separate system permissions, all requested the first time the
relevant code path runs — macOS won't ask for them upfront:

| Permission | Why | Where to check/grant it |
| --- | --- | --- |
| Microphone | Mic capture (`PCMStreamer`, `AudioRecorder`) | System Settings → Privacy & Security → Microphone |
| Input Monitoring | `HotkeyManager`'s global `.flagsChanged` monitor | System Settings → Privacy & Security → Input Monitoring |
| Accessibility | `TextInjector`'s synthetic ⌘V | System Settings → Privacy & Security → Accessibility |

If a hotkey or paste doesn't seem to do anything, check these first —
macOS silently drops the relevant event stream instead of erroring when a
permission is missing, so "nothing happens" is the normal symptom.

## Testing it

1. Start the host and its model servers first (from `../../host`):
   ```bash
   bash host/workers/start_local.sh
   ```
   This needs vllm-metal set up — see `host/README.md` and
   `docs/subsystems/model-workers.md` (if present) for details.
2. Run the app, tap the Transcribe hotkey, say a sentence, pause — it
   should paste where the cursor was and keep listening. Tap the same
   hotkey again to stop the session.
3. Check Settings → Host for the host URL (default
   `http://127.0.0.1:8765`) and a health check.

## Known gaps / next steps

- Vocabulary (the "个人词库" tab) is sent as `options.dictionary` on every
  listen session, but isn't surfaced anywhere in the UI beyond that — no
  per-term aliases editor yet, just a flat word list.
- Agent mode has no MCP tool calling or confirm UI wired up on the
  client side yet, even once the host has tools configured.
- Speaker labels (Settings → Speaker Labels) need the host started with
  `OPENVOICE_SPEAKER_MODEL` set — see `host/sessions/models/README.md`.
