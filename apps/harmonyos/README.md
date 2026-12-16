# OpenVoice for HarmonyOS PC

This Stage application opens one ArkUI window on a 2in1 PC. It requires
no Host, models or device permissions.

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

The HAP is under `entry/build/default/outputs/default/`. Run EntryAbility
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

The application window does not yet call these interfaces. Calling them requires
a subsequent client integration; there are no test controls or clipboard writes
in this shell. API acceptance alone does not confirm a paste in another app.
