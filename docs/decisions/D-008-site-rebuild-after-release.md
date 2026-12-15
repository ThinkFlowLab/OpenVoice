# D-008: The release workflow starts the site rebuild on `main`

**Status:** Accepted, 2026-12-15

## Context

The website names the latest release, so it is rebuilt after each one. The Site workflow followed the release with a
`workflow_run` trigger, but GitHub records such runs on the default branch, `dev`. A by-hand build of `dev` therefore
rebuilt `main`'s site, and a real release's deploy was refused by the `github-pages` environment.

## Decision

The `github-pages` environment deploys from `main` only. After a published release, the release job starts the Site
workflow on `main` with `gh workflow run`; the Site workflow has no `workflow_run` trigger.

## Consequences

- Builds that publish nothing (by hand on a branch, a tag's draft) don't touch the site.
- The release job has `actions: write`. If starting the Site workflow fails, the release still counts.

## Source

[#236](https://github.com/ThinkFlowLab/OpenVoice/issues/236), [#238](https://github.com/ThinkFlowLab/OpenVoice/pull/238).
