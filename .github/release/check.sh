set -euo pipefail
repo="repos/$GITHUB_REPOSITORY"
[[ "$(gh api "$repo/commits/dev" -q .sha)" == "$GITHUB_SHA" ]]
[[ "$(gh api "$repo/commits/main" -q .sha)" == "$SHA" ]]
# A pre-existing tag could silently redirect --target. Fail on API errors too.
tag="macos-v$VERSION"
gh api "$repo/git/matching-refs/tags/$tag" | jq -e --arg ref "refs/tags/$tag" 'type == "array" and all(.ref != $ref)'
gh api "$repo/releases/latest" > "$RUNNER_TEMP/latest.json"
python3 -I .github/release/gate.py compare "$RUNNER_TEMP/receipt.json" "$RUNNER_TEMP/latest.json" \
  "artifacts/OpenVoice-$VERSION-arm64.dmg" --sha "$SHA" --version "$VERSION" --run "$RUN" --attempt "$ATTEMPT"
