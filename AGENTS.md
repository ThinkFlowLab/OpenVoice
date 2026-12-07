# AGENTS.md

Guidance for agents working in this repo.

- Read `docs/subsystems/README.md` first for the architecture map, and
  `docs/architecture-overview.svg` for the layer diagram.
- Docs layout follows yetone/magpie: top-level docs in `docs/`,
  one doc per subsystem in `docs/subsystems/`. Docs are written in
  English. Only the root `README.md` has a Chinese twin,
  `README.zh-CN.md`; a PR that changes one must change the other
  (CI checks this).
- Local First: no voice data or personal knowledge leaves the device
  unless the user opts in to a cloud provider for that stage.
- Releases follow the release plan in `README.md`:
  - v0.1.0 Listen (macOS): voice input, filler clean-up, translation,
    summary, local knowledge base, hands-free listening, voice answers
    (text output) and MCP tools that ask before acting.
  - v0.2.0 Meetings: diarization and minutes; adds Windows and
    HarmonyOS.
  - v0.3.0 Speak: TTS and expressive reading.
  - v0.4.0 See: multimodal input.
  - v1.0.0 Converse: full-duplex barge-in and cross-device handoff.
- Do not build TTS into v0.1.0 or v0.2.0 code paths, or full duplex
  into anything before v1.0.0.
- MCP tools that change anything must ask the user first. Speaker labels
  are advisory and never authorize an action.
