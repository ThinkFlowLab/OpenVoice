# D-003: Milestones are features; later ones land behind Labs

**Status:** Replaced by [D-013](D-013-roadmap-regrouped.md)

## Context

Plans written as version numbers (0.2, 1.0) tied each feature to a platform and to an implied order of releases.
Work for later features, such as speech output, was also ready before the features it builds on.

## Decision

Features are planned as milestones named by what they do: Listen, Meetings, Speak, See, Converse. Milestones are
features, not platforms: macOS comes first, and Windows and HarmonyOS start again from Listen. Work for a later
milestone may land early, but only behind a Labs switch that is off by default.

## Consequences

- The README's release plan lists milestones without dates. Version numbers say nothing about features (D-005).
- Speaker labels, speech output and full duplex are behind Labs until Meetings, Speak and Converse.

## Source

[#36](https://github.com/ThinkFlowLab/OpenVoice/pull/36), [#41](https://github.com/ThinkFlowLab/OpenVoice/pull/41)–[#45](https://github.com/ThinkFlowLab/OpenVoice/pull/45); [AGENTS.md](../../AGENTS.md).
