# D-006: A PR merges after one approval from someone other than its author

**Status:** Accepted, 2026-12-12. The ruleset doesn't require the approval yet (#214, item 7.6).

## Context

An audit of 30 days found most PRs merged without an approval from anyone but their author. The ThinkFlowLab
repositories wanted one rule for all of them.

## Decision

A PR needs at least one approval from someone other than its author. An approval from an AI reviewer counts if it
comes from the reviewer's own account, not the author's. After that the author may merge. Repository admins may merge
without an approval.

## Consequences

- The `dev` ruleset lets admins bypass its rules (#214, 7.6a, applied 2026-12-15).
- Requiring the approval in the ruleset waits for a second reviewer or an AI reviewer account that can approve
  (#214, 7.6 and 7.8). Until then it is followed, not enforced.

## Source

The addendum on [#214](https://github.com/ThinkFlowLab/OpenVoice/issues/214#issuecomment-7643460401);
[contributors.md](../contributors.md#4-review-and-merge).
