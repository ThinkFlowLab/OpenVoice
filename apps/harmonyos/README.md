# OpenVoice for HarmonyOS PC

This Stage application opens one ArkUI window on a 2in1 PC. It requires
no Host, models or device permissions.

On Windows with DevEco Studio and SDK 26.0.1, run once in this directory:

```powershell
Copy-Item build-profile.template.json5 build-profile.json5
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
