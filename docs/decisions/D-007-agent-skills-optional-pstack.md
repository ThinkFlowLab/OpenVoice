# D-007: Agent skills live in the repository; pstack is optional

**Status:** Accepted, 2026-12-15

## Context

#214 proposed installing the third-party pstack plugin and documenting in `AGENTS.md` that OpenVoice's house rules
take precedence when an upstream guide conflicts with them. Most guides repeated rules OpenVoice already had, and none
of their tooling checked anything specific to OpenVoice.

## Decision

OpenVoice's own agent skills live in `.agents/skills/`: `openvoice-review` and `openvoice-verify`. pstack is optional:
`pstack-house-rules` downloads a pinned set of its Markdown guides for those who want them, and OpenVoice's rules come
first. No guide permits committing, merging or publishing.

## Consequences

- The checks a change needs are written down once, for any editor or agent.
- The pinned guides change only by a PR that moves the pinned revision.

## Source

[#214](https://github.com/ThinkFlowLab/OpenVoice/issues/214), items 0.1–0.4; [#239](https://github.com/ThinkFlowLab/OpenVoice/pull/239).
