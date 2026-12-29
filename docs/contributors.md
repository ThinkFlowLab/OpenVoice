# Contributors

How work moves through OpenVoice, from an issue to a release. What a PR must contain and what reviewers check are in
[code-standards.md](code-standards.md); this page doesn't repeat them.

## 1. Issues

Use the bug report or feature request form. An issue opened from the command line or by a bot uses the same sections:

- **Bug:** what happened, how to reproduce it (Mac model, macOS and OpenVoice version), and what should happen
  instead. That last part is the acceptance criterion.
- **Feature:** the problem, the proposed change, and acceptance criteria someone can check.

Don't attach recordings or private transcripts (Local First).

## 2. Triage

A maintainer gives each issue:

- **one label:** `bug`, `enhancement` or `documentation`; `known-limit` puts it in the release notes' Known limits.
  `good first issue` and `help wanted` mark work open to anyone.
- **a milestone**, for a feature: Listen, Meetings, Speak, See or Converse, from the README's release plan. Work for a
  later milestone lands behind the Labs switch ([AGENTS.md](../AGENTS.md)).

To take an issue, say so in a comment. Read the comments first: someone may already be on it.

## 3. Pull requests

- Branch from `dev` and open the PR against `dev`, the default branch. Fill in the template.
- Keep it under 200 changed lines. Split larger work into a stack, each PR saying `Depends on #N`.
- Select checks using the [Contributor CI Matrix](contributor-ci-matrix.md) and report them under **Checked:**.
  Coding agents follow [openvoice-verify](../.agents/skills/openvoice-verify/SKILL.md).
- Keep the branch up to date with `dev`, and answer review comments in the PR.

## 4. Review and merge

- Reviewers follow [openvoice-review](../.agents/skills/openvoice-review/SKILL.md) and
  [code-standards.md](code-standards.md#review).
- A PR merges when `host`, `repo-rules`, `docs` and `app` satisfy their
  [required status checks](contributor-ci-matrix.md#ci-jobs-and-blocking-policy) on its head, the branch is up to date
  with `dev`, and someone other than the author has approved. An approval from an AI reviewer's own account counts. After that the
  author may merge. Repository admins may merge without an approval.
- A standalone PR is squash-merged. A stack merges in order with merge commits.

## 5. Release

A maintainer fast-forwards `main` to `dev`. After CI builds the candidate, follow the
[release procedure](verification/README.md). Publication triggers a site rebuild.

## Writing

- Docs are in English. The root `README.md` must have a Chinese twin, `README.zh-CN.md`; change both in the same PR
  (CI checks this). An older Chinese page such as `docs/product-definition.zh-CN.md` may stay; it needn't change with
  its English page, which is the reference.
- A choice that will constrain later work gets a record in [decisions](decisions/README.md).
- Write for the reader who acts on it: short sentences, the reason with the rule, no restating of the code. Agent-facing
  text follows the audit in [code-standards.md](code-standards.md#agent-facing-text).

## Optional pstack guides

Contributors may use [pstack](https://github.com/cursor/plugins/tree/main/pstack) guides with any editor. OpenVoice's
rules come first: load [pstack-house-rules](../.agents/skills/pstack-house-rules/SKILL.md), which installs the selected
guides.

| When | Guide |
| --- | --- |
| Before changing shared code, to find what else it reaches | `blast-radius` |
| While waiting on your PR | none: read `gh pr view N` and `gh pr checks N`, then fix conflicts, review comments and CI in that order |
| Before reporting a timing or size number | `benchmark-checklist`, `principle-explain-the-number` |
| For long or unattended work, to keep the **Checked:** evidence | `show-me-your-work` |
| When the same mistake comes back | `correct`, `principle-encode-lessons-in-structure` |
| When writing docs | `technical-writing` |

Autopilot and shipping stay off: a guide never permits committing, merging or publishing.

## Code of conduct

Be respectful and assume good intent. Criticise the code, not the person. No harassment of any kind. Report a problem
to a repository admin privately; they decide what happens, up to removing access.
