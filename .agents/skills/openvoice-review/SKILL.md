---
name: openvoice-review
description: Review an OpenVoice pull request. Load before reviewing a PR.
---

Read [AGENTS.md](../../../AGENTS.md) and the review list in
[code-standards.md](../../../docs/code-standards.md#review) first; this file
adds only the traps that list doesn't name. Review the diff against the PR's
actual base, and report each problem with file, line and the input that
breaks it.

1. **Scope.** Count added plus deleted lines; over 200 needs a reason in the
   description. In a stack, each PR says `Depends on #N` and carries no
   rebuilt copies of another PR's commits; fetch the head and check.
2. **Evidence.** The **Checked:** section names the commit and the machine,
   and keeps faked-model tests, a live run on a Mac and skipped checks
   apart. Pick what the change needs with
   [openvoice-verify](../openvoice-verify/SKILL.md).
3. **macOS app.**
   - Nothing slow on the main actor: model loading, file deletion, process
     waits.
   - A process ID, path or port saved to disk can belong to something else
     after a restart; check it is still ours before ending or adopting it.
   - Text is pasted where the cursor is now. Anything held back (a full stop,
     a confirmation) must not land later in another app or field.
   - Permissions (microphone, Input Monitoring, Accessibility) can be
     missing or revoked at any time.
4. **Host.** Fail soft after recognition; no transcript, audio or tool
   result in logs; model routes stay on loopback unless the user opted in;
   every queue, wait and upload has a limit.
5. **Bundle and release.** A change to `apps/macos/scripts/` can break the
   disk image without failing CI. Ask for a by-hand `macos-candidate` run on
   the branch, and compare its DMG size with the last release.
6. **Recurring problems.** A problem seen in an earlier review gets a test,
   lint or CI check, not another comment.

Approve only at a head whose required checks (`host`, `repo-rules`, `docs`,
`app`) passed. The branch need not be up to date with `dev`: the merge queue
runs the checks again on the PR merged onto the latest `dev`.
