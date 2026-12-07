# OpenVoice for macOS

A native SwiftUI menu bar app: the macOS client of the local host
(`host/`). It talks to the host's API on `http://127.0.0.1:8765`.

Status: a menu bar app skeleton. Dictation arrives in the next client PRs.

## Build and run

Needs Apple Silicon, macOS 14 or later, and Xcode (not only the Command Line
Tools: from the macOS 27 SDK on, SwiftUI's `@State` is a macro whose compiler
plugin ships only with Xcode). After installing Xcode, select it once:

```bash
sudo xcode-select -s /Applications/Xcode.app
```

Then:

```bash
cd apps/macos
./scripts/build-app.sh          # debug; ./scripts/build-app.sh release for a release build
open .build/OpenVoice.app
```

OpenVoice appears in the menu bar, with no Dock icon. Launch it with `open`
(or a double-click), not by running the executable inside the bundle:
macOS would attribute its permission checks to the terminal.

`swift build` and `swift run` work too, for a quick compile, but give a bare
executable: it shows a Dock icon and its permission prompts go to the
terminal.

## Signing

`build-app.sh` signs ad hoc by default, which needs no setup. macOS keeps
permission grants per signature, and an ad-hoc signature changes with every
rebuild, so grants reset after each rebuild. To keep them, create a
code-signing certificate once (Keychain Access → Certificate Assistant →
Create a Certificate…, type Code Signing) and build with it:

```bash
OPENVOICE_SIGN_IDENTITY="OpenVoice Dev" ./scripts/build-app.sh
```
