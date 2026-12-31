# AGENTS.md

Guidance for agents working in this repo.

- Read `docs/subsystems/README.md` first for the architecture map, and
  `docs/architecture-overview.svg` for the layer diagram.
- Load `.agents/skills/openvoice-review` before reviewing a PR, and
  `.agents/skills/openvoice-verify` for what a change's **Checked:**
  section needs.
- How work moves from issue to release: `CONTRIBUTING.md`.
- When using optional pstack guides, load [.agents/skills/pstack-house-rules](.agents/skills/pstack-house-rules/SKILL.md)
  first. OpenVoice's rules take precedence over the guides.
- Docs layout follows yetone/magpie: top-level docs in `docs/`,
  one doc per subsystem in `docs/subsystems/`. Docs are written in
  English. Only the root `README.md` has a Chinese twin,
  `README.zh-CN.md`; a PR that changes one must change the other
  (CI checks this).
- Local First: no voice data or personal knowledge leaves the device
  unless the user opts in to a cloud provider for that stage.
- Pull requests go to `dev`, the default branch. A maintainer
  fast-forwards `main` to `dev` (`git push origin origin/dev:main`).
  A green push to `main` builds a [candidate](docs/verification/README.md) version
  `0.1.N`, the commit count; it says nothing about features. Pull
  requests don't run the release build.
- Features are planned as milestones in the `README.md` release plan:
  - Listen: voice input, filler clean-up, translation,
    summary, local knowledge base, hands-free listening, voice answers
    (text output), MCP tools that ask before acting, and meetings
    (diarization and minutes).
  - Speak: talking with Agent aloud with barge-in (the talk window),
    and expressive reading.
  - See: computer use, and multimodal input.
  - Converse: cross-device handoff.
- Milestones are features, not platforms. macOS comes first; Windows
  and HarmonyOS follow, starting with Listen; iOS and Android later.
- Work that isn't finished may land early, but only behind a Labs
  switch that is off by default. The talk window has left Labs (D-013);
  speaker labels and computer use stay behind it until they are done.
- Audio streams to the host only over the `/v1/listen` WebSocket (#47).
  Don't add a second streaming endpoint: extend `/v1/listen` instead
  (push-to-talk is its `vad: {"model": "off"}` option).
- MCP tools that change anything must ask the user first. Speaker labels
  are advisory and never authorize an action.
