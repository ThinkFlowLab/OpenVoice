# D-004: Only the README has a Chinese twin

**Status:** Accepted, 2026-12-05

## Context

The README, the product definition and the diagrams had Chinese twins, and each change had to update both. With a
doc per subsystem and an API reference on the way, twinning every page would double the work of each docs change.

## Decision

Docs are written in English. Only the root `README.md` has a Chinese twin, `README.zh-CN.md`, and a PR that changes
one changes the other. Older Chinese pages, such as `docs/product-definition.zh-CN.md`, may stay; the English page is
the reference.

## Consequences

- CI's `docs` job fails a PR that changes only one README.
- Contributors who read Chinese get the README in Chinese and the rest in English.

## Source

The maintainers' decision of 2026-12-05; the rule in [AGENTS.md](../../AGENTS.md) and
[contributors.md](../contributors.md#writing).
