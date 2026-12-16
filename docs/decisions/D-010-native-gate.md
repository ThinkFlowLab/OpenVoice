# D-010: Verify dictation before publication

**Status:** Accepted, 2026-12-16. Replaces D-005's rule that every green commit on `main` is published.

## Context

CI cannot measure speech through insertion in another app on the designated Mac.

## Decision

Keep dev as the PR target and build a candidate on green main. Promote only the measured
artifact when both native latency medians match or beat Latest and every paste is correct.

## Consequences

Publication waits for [matched measurements and approval](../verification/README.md).
A tie passes. A slowdown in either metric blocks release.

## Source

[Performance baseline #245](https://github.com/ThinkFlowLab/OpenVoice/issues/245).
