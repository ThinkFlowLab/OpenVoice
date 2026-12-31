# D-013: Four milestones: Meetings joins Listen, barge-in joins Speak, computer use is See

**Status:** Accepted, 2026-12-30. Replaces [D-003](D-003-milestones-and-labs.md).

## Context

D-003 planned five milestones: Listen, Meetings, Speak, See and Converse. What landed doesn't follow those lines.
The talk window (#365, #387) speaks its answers and lets the user talk over it, which is Speak and Converse at once.
Computer use (#375–#382, #384) lets Agent read and work the apps on the Mac, which no milestone named. Meetings
features are about listening, and only speaker labels exist, behind Labs.

## Decision

- Milestones stay features, not platforms, now four: **Listen** (with meetings), **Speak** (the talk window with
  barge-in, then expressive reading), **See** (computer use, then multimodal input) and **Converse** (cross-device
  handoff).
- Work that isn't finished lands behind a Labs switch that is off by default.
- The talk window leaves Labs. It stays off by default, under its own section in Settings.

## Consequences

- The README's release plan, AGENTS.md, the issue form and the subsystem docs list four milestones.
- Speaker labels and computer use stay behind Labs. So does the host's voice (`OPENVOICE_LABS=1`), which the app
  sets when Talk is on, until a host change drops that requirement.
- Version numbers still say nothing about features (D-005).

## Source

Maintainer decision, 2026-12-30.
