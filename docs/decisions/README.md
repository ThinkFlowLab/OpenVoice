# Decisions

One record per decision that shapes OpenVoice: what was decided, why, and what follows from it. The first records
cover decisions made before this folder existed. A record says where
the decision was made (an issue, a PR or a review) so the discussion can be read in full.

| Record | Decision | Date |
| --- | --- | --- |
| [D-001](D-001-local-first.md) | Local First: nothing leaves the computer without per-stage consent | 2026-12-03 |
| [D-002](D-002-one-streaming-route.md) | Audio streams to the host only over `/v1/listen` | 2026-12-07 |
| [D-003](D-003-milestones-and-labs.md) | Milestones are features; later ones land behind Labs (replaced by D-013) | 2026-12-07 |
| [D-004](D-004-readme-only-bilingual.md) | Only the README has a Chinese twin | 2026-12-05 |
| [D-005](D-005-dev-branch-continuous-release.md) | PRs go to `dev`; every green commit on `main` is a release | 2026-12-11 |
| [D-006](D-006-merge-rule.md) | A PR merges after one approval from someone other than its author | 2026-12-12 |
| [D-007](D-007-agent-skills-optional-pstack.md) | Agent skills live in the repository; pstack is optional | 2026-12-15 |
| [D-008](D-008-site-rebuild-after-release.md) | The release workflow starts the site rebuild on `main` | 2026-12-15 |
| [D-009](D-009-ask-before-acting.md) | A tool that changes anything runs only after the user says yes | 2026-12-07 |
| [D-010](D-010-native-gate.md) | Measure both dictation medians before publication | 2026-12-16 |
| [D-011](D-011-open-factory.md) | Trial Open Factory as a description of the contributor workflow | 2027-01-02 |
| [D-012](D-012-rust-macos.md) | Draft macOS Rust migration direction; choices and evidence pending | Pending |
| [D-013](D-013-roadmap-regrouped.md) | Four milestones: Meetings joins Listen, barge-in joins Speak, computer use is See | 2026-12-30 |

## Adding a record

- Take the next number. Numbers are never reused, and records are only added, not rewritten.
- To change a decision, add a new record that says which one it replaces, and change the old one's status to
  "Replaced by D-xxx". Fixing a typo or a broken link is fine.
- Sections: Status, Context, Decision, Consequences, Source. Keep it to a screen; link the discussion for detail.
- Add a record when a choice will constrain later work and someone could reasonably ask "why is it like this?".
