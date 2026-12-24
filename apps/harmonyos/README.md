# OpenVoice for HarmonyOS PC

This Stage application provides a system tray and one ArkUI window on a 2in1 PC. It does not require
a Host or models. Microphone access is requested only from the configuration window.

On Windows with DevEco Studio and SDK 26.0.1, prepare the local profile
in this directory before opening the project:

```powershell
if (-not (Test-Path -LiteralPath build-profile.json5)) {
    Copy-Item build-profile.template.json5 build-profile.json5
}
```

Open this directory in Studio and configure the default debug signature
under Project Structure > Signing Configs. Keep the local profile private.
Set DEVECO_HOME to the Studio installation directory and run:

```powershell
powershell -NoProfile -File .\scripts\build.ps1 -DevEcoHome $env:DEVECO_HOME
```

The HAP is under `entry/build/default/outputs/default/`. Run BootstrapAbility
from Studio on an authorized PC and check the OpenVoice icon and name.
The bundle ID is `dev.openvoice.pc`. Installing it replaces another build
with that ID on the same device.

`AppScope/app.json5` starts at `versionName` 0.1.0 and `versionCode` 1.
The repository's `0.1.N` release numbering will apply when HarmonyOS ships.
A PC with an older internal preview may already have a higher versionCode.
For an overwrite test, build a disposable local copy with a code higher than
that installed build. Keep that device-only override out of commits; the
tracked version is not the local deployment counter.

## Native input injection bridge

`libtextinject.so` exposes `requestInjectionAuthorization(callback)`,
`getInjectionStatus()` and `injectCtrlV()` with the declarations in
[its type package](entry/src/main/cpp/types/libtextinject/index.d.ts).
The bridge uses the public user-authorized NDK input APIs. Query results include
both the API result and the current authorization status. Authorization changes
reach ArkTS through a thread-safe callback, released when replaced or on exit.
Ctrl+V releases the created key events and attempts to release Control after V.
The current authorization callback records its owning N-API environment. Cleanup
from another environment leaves it intact; replacement releases the old callback
and transfers ownership under the same mutex.

For the native ownership regression, use Linux (or WSL), a C++17 compiler and the
installed OHOS SDK headers. From the repository root:

```bash
c++ -std=c++17 -pthread -Wno-attributes -idirafter "$OHOS_NATIVE_INCLUDE" \
  apps/harmonyos/scripts/test-native-input.cpp -o /tmp/openvoice-test-native-input
/tmp/openvoice-test-native-input
```

Set `OHOS_NATIVE_INCLUDE` to the SDK's `native/sysroot/usr/include` directory.
The harness includes the production C++ file and simulates only N-API/InputKit;
it verifies cleanup and replacement across two environments, not device behavior.

The application window does not yet call these interfaces. Calling them requires
a subsequent client integration; there are no test controls or clipboard writes
in this shell. API acceptance alone does not confirm a paste in another app.

## System tray and window lifecycle

BootstrapAbility registers the native tray, attaches singleton EntryAbility to
that process, then finishes. Repeated launches restore the existing window.
X hides the window; tray left-click or Settings restores it. Use the system
Exit item to quit. No background service or additional permission is required.
Only BootstrapAbility is exported; EntryAbility is internal to the bundle.

The tray uses existing 24-by-24 black/white PNGs derived from
[the OpenVoice mark](../../docs/assets/openvoice-mark.svg). HarmonyOS selects
the variant for its background. Hover text is OpenVoice.

On a PC, verify X/restore repeatedly, launch again without a duplicate tray,
restore after several minutes in another app, and Exit with the window visible
and hidden. Check that no window flashes or remains, then launch again.

For simulated SDK failure-path checks, run from this directory:

```powershell
& "$env:DEVECO_HOME\tools\node\node.exe" scripts/test-tray.cjs $env:DEVECO_HOME
```

These checks cover ownership, error reporting and cleanup; device lifecycle
behavior still requires the PC checks above.

## Mode shortcuts

[ModeHotkeys](entry/src/main/ets/Hotkeys.ets) registers left Alt+Space
(Transcribe), left Alt+left Shift+Space (Translate) and left Ctrl+left Alt+Space
(Agent), with repeat disabled. `register(onTrigger)` returns registration and
conflict messages; `unregister()` cancels pending setup and removes owned
callbacks, returning any cleanup errors for the caller to report and retry.
Wait for pending registration to settle before registering again.

The shell does not register these shortcuts yet. Session integration will supply
the mode callback and call `unregister()` on exit; no keys are intercepted until
`register()` is called. No additional permissions are required.

Run the simulated-platform checks with the Studio-supplied Node and compiler
(PowerShell, from this directory):

```powershell
& "$env:DEVECO_HOME\tools\node\node.exe" scripts/test-hotkeys.cjs $env:DEVECO_HOME
```

These checks do not verify actual cross-app delivery or platform repeat handling.

## Translation language preferences

The settings window lets you pick the translation target language from the 34
supported languages (default `en` / `English`). Selection is stored locally in
ArkData Preferences (`translation` store, `targetLanguage` key) and synced to
`AppStorage` (`targetLanguage`) on startup and after each successful save.
Missing or unsupported stored values fall back to `en`. If startup storage
reading fails, initialization uses `en` and shows an error notice. If saving
fails, an error notice is shown, `AppStorage` keeps the last confirmed value,
and the code attempts to restore the Preferences cache. This rollback is
best-effort and does not guarantee that the disk value, cache and `AppStorage`
remain synchronized.

Translate Session integration is not yet connected in this shell: changing the
target language does not trigger audio capture, Host startup, or translation
requests. Once Translate Session integration lands, saved changes will apply to
the next translation session without affecting an in-progress session.

For simulated ArkData/AppStorage preference checks, run from this directory:

```powershell
& "$env:DEVECO_HOME\tools\node\node.exe" scripts/test-translation-preferences.cjs $env:DEVECO_HOME
```

Target-language persistence has been verified on a HarmonyOS PC across window
hide/reopen and full application restarts. The simulated ArkData/AppStorage
checks above exercise mocked preference behavior; they do not simulate the
platform window lifecycle or replace device verification.

## Desktop navigation

The configuration window opens on Settings and includes Vocabulary, History,
Notes & Tools and Model tabs. Disabled mode buttons and tab descriptions show
which features are pending. Tray Settings opens the Settings tab. Left-clicking
the tray icon restores the last selected tab.

## Initial CPU runtime inputs

[scripts/runtime-inputs.json](scripts/runtime-inputs.json) pins the previously
validated dependencies for HarmonyOS PC's initial CPU inference setup: OHOS
CPython 3.12.14, ONNX Runtime 1.27.0, llama.cpp commit
`17f0240b2d22a905f393292cbe6c27a12ac8336b`, and 18 Python wheels.
This is not a lock for every optional Host feature or a future GPU/NPU backend.
Keep downloaded inputs outside the repository. From this directory, verify them
with Python 3.12 or newer:

```powershell
python scripts/runtime_inputs.py --inputs <archive-directory> --wheels <wheel-directory>
```

Verification reads local files and fails on the first missing or mismatched
SHA-256. It does not download, extract or execute the inputs. Runtime building,
HAP packaging, redistribution notices and model provisioning are separate steps;
the application shell above does not yet use these dependencies.

Run the offline checker tests with `python -m pytest -q scripts/test_runtime_inputs.py`
from this directory (requires pytest).

## Clipboard text insertion

[TextInsertion](entry/src/main/ets/TextInsertion.ets) provides authorization query,
request and refresh functions plus `insertTextToCurrentField(text, canInsert)`.
Authorization requests keep a module-local pending flag, independent of UI storage.
A second call or native AUTHORIZING state returns 3900005 without replacing a
pending callback or reporting false success. Zero means an existing grant was
reported immediately or a new native request was accepted. Callback status updates
the UI directly; final status, request errors and exceptions release the pending
request so the caller can retry. Query failures do not start a native request.
It uses the existing native bridge and writes Unicode plain text with local-device
clipboard sharing before sending Ctrl+V to the currently focused application.

Authorization is checked before writing. Empty text, overlapping insertions and
cancellation fail explicitly; cancellation is checked again after the asynchronous
clipboard write. A failed or cancelled injection can leave the clipboard updated.
The previous contents are overwritten and are not restored; the inserted text
remains on the clipboard. The module does not read or clear clipboard contents
and does not request READ_PASTEBOARD. Its owner must disclose replacement to users.

The shell does not invoke this module yet. Later client integration supplies
permission controls, status display and the session cancellation predicate.
No fixed-text controls or automatic paste are added to this shell.

Run the simulated-platform checks from this directory:

```powershell
& "$env:DEVECO_HOME\tools\node\node.exe" scripts/test-text-insertion.cjs $env:DEVECO_HOME
```

These tests do not establish actual authorization, caret insertion or focus behavior.

## Microphone permission

Settings > Permissions shows current microphone access and an Enable microphone
button. Existing grants skip the system prompt. Permission is checked again when
the window returns to the foreground, including after changes in system Settings.
Denial, query failure and request failure are shown separately. A grant does not
start recording; audio capture and background recording are separate changes.

[MicrophonePermission](entry/src/main/ets/MicrophonePermission.ets) reuses the
validated access-token check and user-request API. The manifest declares only
MICROPHONE for EntryAbility with an in-use rationale. There is no automatic prompt
at launch, background-task permission, input-injection request or session action.

Run local simulated-platform checks from this directory:

```powershell
& "$env:DEVECO_HOME\tools\node\node.exe" scripts/test-microphone-permission.cjs $env:DEVECO_HOME
```

Device follow-up: deny, retry/allow, reopen the window with an existing grant,
revoke access in system Settings, and restore the window to confirm status refresh.
Actual system prompt/retry behavior must be checked on the target PC.

## Foreground PCM capture

[AudioCapture](entry/src/main/ets/AudioCapture.ets) exposes `audioCapture.start(onPCM,
onFailure)`, `stop()`, `shutdown()` and `isRecording`. It uses AudioKit to capture
16 kHz mono raw PCM16 little-endian samples. Concurrent starts share the pending
start and keep its original callbacks; concurrent stops share cleanup. Shutdown
prevents future starts and releases a capturer still being created.

A stop or shutdown request disables PCM delivery immediately, including while
startup or cleanup is pending. A runtime interruption marks recording stopped
before notifying the owner and starting cleanup. Startup interruptions are
reported only by a rejected start() promise. Failed cleanup retains the capturer
for a later stop() retry; start() cannot reuse it, and stale callbacks cannot
affect a later capture.
The owner handles rejected operations, displays UI state and calls shutdown on
exit. PCM callbacks run directly from readData: consume the buffer synchronously
or copy it before asynchronous use. Do not log audio or throw from callbacks.

The caller must arrange the MICROPHONE declaration and user grant before using
the module. This shell does not start capture, request microphone access or add
recording controls. Permission UI and background-recording tasks are separate
integration changes. This PR does not establish capture while another app has focus.

Run simulated AudioKit lifecycle checks from this directory:

```powershell
& "$env:DEVECO_HOME\tools\node\node.exe" scripts/test-audio-capture.cjs $env:DEVECO_HOME
```

Device follow-up requires a carrier with microphone access: verify actual PCM
format/volume, repeated start/stop, interruption and microphone release. Offline
checks cannot establish device audio quality or OS interruption behavior.
