# macOS release comparison (#245)

A release may tie or improve each median independently. Any slower median, wrong result or missing
evidence blocks publication. This is an operational rule with zero tolerance. Preserve all trials.

## Activate once, as repository admin

1. Freeze releases, retire the old macos-release.yml workflow on all dispatchable refs, drain old
   runs and prevent their reruns. Restrict creation, updates and deletion of macos-v* tags to the
   release identity. Protect dev/main and review workflow changes. Fast-forward main to gated dev.
2. Create the **macos-public** environment for the **dev branch only**, require a designated
   maintainer reviewer, prevent self-review and disable admin bypass. Store MACOS_RELEASE_TOKEN
   **only there**, a fine-grained token for the dedicated release identity scoped to this repo with
   Contents read/write and Workflows read/write. GitHub refuses to create the release tag at a main
   commit whose `.github/workflows/` files differ from dev's without the Workflows permission. Leave it unset until protections are in place. Never use a repo-wide fallback.
3. Create the **release-signing** environment for the **dev and main branches only** (the candidate
   workflow runs from dev on main's commit), require a designated maintainer reviewer and disable
   admin bypass. Store `OPENVOICE_SIGN_P12` (the base64 of the `.p12`) and
   `OPENVOICE_SIGN_P12_PASSWORD` **only there**. Its certificate must match
   `apps/macos/signing/release-cert.sha256`; see the [macOS README](../../apps/macos/README.md#signing).
   Only the candidate workflow's `sign` job reads them.
4. Keep that workflow the sole release writer. No parallel API/UI edits, draft publication, manual
   tagging, legacy reruns or other writers. GitHub has no conditional publish against Latest. The shared
   concurrency group serializes promotions through the final check and publish. It cannot lock out
   admins or external credentials. If exclusivity cannot be guaranteed, keep the token unset.
   Without it publication fails. A failed upload or recheck may leave a draft. Inspect and discard it
   before retrying. Never publish it by hand.

## Decide which measurements count

Before testing, log both DMG digests, the trial order and the fixed sample counts below with the
reviewer. Use the first scheduled comparison for that pair. Keep every attempt, including aborted
runs. Never replace a slow trial, add samples after seeing the medians or rebuild to try for a pass.
A failed comparison still blocks release. Further runs can diagnose the cause but cannot replace it.

If the test setup breaks (for example, the external recorder stops), stop and log the fault and
partial traces immediately. The reviewer must verify the fault before a fresh full comparison of
both builds. A timeout, incorrect paste or slower median is not a setup fault. Withhold approval
if the attempt history is incomplete. The verifier sees only the submitted receipt.

To estimate noise, run the same DMG on both sides separately and report the spread across sessions.
Keep those results out of the release receipt. The ten warm trials share a launch, so treating all
50 as independent can understate uncertainty. A statistically inconclusive result cannot waive a
measured slowdown.

## Measure the first baseline without publishing

Use the current public DMG on a designated 16 GB Apple Silicon Mac. From the repository root run

~~~sh
repo=ThinkFlowLab/OpenVoice
gh api "repos/$repo/releases/latest" > latest.json
tag=$(jq -er .tag_name latest.json)
gh release download "$tag" -R "$repo" -p '*.dmg' -D baseline
shasum -a 256 baseline/*.dmg
apps/macos/scripts/release-verify.sh baseline/*.dmg "${tag#macos-v}"
~~~

Check the digest against the asset in latest.json before installing. In a clean test account install
the app from that image. Record setup, downloads and the first relaunch separately. Use only authorized
permissions. Prefetch the same weights for both apps. Keep a stable pseudonym for the physical machine,
chip, macOS build, model snapshot manifest hash, settings file hash and synthetic WAV SHA-256.
Freeze runtime, model, speed, clean-up off, automatic insertion, audio path, gain, input and power.
Use a fixed speaker position and one trimmed fixture saying “The quick brown fox jumps over the lazy dog.”
Save the WAV outside git. The exact expected string includes the final period.

**textedit-16gb-arm64-v1** uses one screen and audio timebase. Confirm the blank external TextEdit
document has focus before each utterance. Check the complete string appears at the cursor exactly once,
with no extra text or duplicate five seconds later. Use integer milliseconds at the same resolution.

- Five process-cold launches per build. Before each, verify the app, Host and all model processes
  exited. Start at launch, refocus TextEdit, start Transcribe as soon as ready and play at listening.
  Stop at the first complete correct paste. Include loading and speech. Record retained-model
  relaunch separately, outside this receipt.
- Immediately follow each cold trial with ten warm dictations in the same listening session.
  Measure last audible speech to complete correct paste, including silence detection. Clear the target
  between utterances. Alternate builds by matched pair. Keep failures and timeouts in their slots.
- Save dated evidence with the reviewer, including raw traces, run order, commit, service log timings,
  per-process idle and post-dictation RSS plus peak memory. Use five matched separate idle observations.
  Keep personal data out of the repository. The verifier reports count, minimum, median and maximum.

Create a JSON object with a baseline key. Each build record has these exact fields

- identity for baseline is {"tag":"macos-v0.1.N","sha256":"<hex>"}. For candidate use
  {"version":"0.1.N","sha":"<full commit>","sha256":"<hex>","run":"<run ID>","attempt":"<attempt>"}.
- machine has integer ram_gib (16) and string fields mac, chip (e.g. Apple M2), os_build, model_sha256, settings_sha256,
  fixture_sha256 and protocol (textedit-16gb-arm64-v1). All digests are lowercase hex.
- cold and warm are arrays of 5 and 50 pairs respectively. Each pair is [milliseconds,"exactly-once"]
  for a verified correct paste. Record any failure with its actual outcome instead. Never omit it.

~~~sh
python3 .github/release/gate.py baseline baseline.json latest.json baseline/*.dmg
~~~

This command only checks the baseline. There is no first-release override. Use a fresh matched
comparison against Latest for every promotion.

## Promote the measured image

CI success on main builds an artifact using dev's workflow. Alternatively run macos-candidate.yml on
main. Other branches are for build checks. The run's `sign` job waits for a maintainer's approval in
the `release-signing` environment; the artifact exists only after it. Download the named artifact within 14 days. Use the main
commit in its name, even if the Actions run shows dev. Record the run ID and attempt from Actions.
Verify and install this exact DMG. A rebuild requires new evidence. Record both builds under baseline
and candidate in pair.json. Set SHA, VERSION, RUN and ATTEMPT to the candidate values. If main moves
before promotion, the promote job stops and names the commit the run built: build main again and measure.

~~~sh
gh run download "$RUN" -R "$repo" -n "OpenVoice-macos-$SHA-$ATTEMPT" -D candidate
shasum -a 256 candidate/*.dmg
OPENVOICE_SIGN_CERT_SHA256=$(cat apps/macos/signing/release-cert.sha256) \
  apps/macos/scripts/release-verify.sh candidate/*.dmg "$VERSION"
gh api "repos/$repo/releases/latest" > latest.json
python3 .github/release/gate.py compare pair.json latest.json candidate/*.dmg \
  --sha "$SHA" --version "$VERSION" --run "$RUN" --attempt "$ATTEMPT"
~~~

Only after success, a maintainer may submit the receipt. Keep the raw JSON unchanged, without duplicate
keys. Inputs are visible to repository users. Share the fingerprint and supporting evidence with the reviewer.

~~~sh
receipt=$(cat pair.json)
printf '%s' "$receipt" | shasum -a 256
gh workflow run macos-promote.yml -R "$repo" --ref dev -f receipt="$receipt"
~~~

Approval attests to the matching receipt fingerprint in the run summary, actual machine, traces,
settings, correctness and exact DMGs. JSON alone cannot prove physical testing. The promote job accepts an
automatic candidate after dev has moved on, as long as `macos-candidate.yml` is the same on dev as
at the run's commit. If it changed, fast-forward main to dev, let CI build a new candidate and
remeasure. If site deployment
fails after publication, rerun only the site workflow on main.

---

[Non-normative benchmark draft for #266/#265](benchmark-draft-v0.2.1/benchmark-v0.2.1.md) — planning only. No profile is runnable. This draft grants no acceptance or release approval and leaves D-010 unchanged.
