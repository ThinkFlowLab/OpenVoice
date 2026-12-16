# D-005: PRs go to `dev`; every green commit on `main` is a release

**Status:** Accepted, 2026-12-11. Its release rule is replaced by D-010; PRs still go to `dev`.

## Context

A release needed a maintainer to push a tag, which made a draft pre-release, and then to publish the draft by hand,
so users waited for someone to remember. Releasing every merge to `main` would instead ship each PR on its own,
including ones that should go out together.

## Decision

Pull requests go to `dev`, the default branch. A maintainer fast-forwards `main` to `dev`. Every commit on `main`
that passes CI is released automatically as `macos-v0.1.N`, N being the commit count. A fast-forward is one release,
of its head.

## Consequences

- The version counts commits and says nothing about features (D-003).
- Only admins move `main`, and only forward along `dev`'s history (the `main (releases)` ruleset).
- Pull requests don't run the 30-minute release build; it can be run by hand on a branch without publishing.

## Source

[#191](https://github.com/ThinkFlowLab/OpenVoice/pull/191), for [#142](https://github.com/ThinkFlowLab/OpenVoice/issues/142).
