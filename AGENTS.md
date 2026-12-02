# AGENTS.md

Guidance for agents working in this repo.

- Read `docs/subsystems/README.md` first for the architecture map.
- Docs layout follows yetone/magpie: top-level docs in `docs/`,
  one doc per subsystem in `docs/subsystems/`.
- Local First: no voice data or personal knowledge leaves the device
  unless the user opts in to a cloud provider for that stage.
- Phase 1 scope is ASR + real-time translation only. Emotional TTS
  and full-duplex are later phases; do not build them into phase-1
  code paths.
