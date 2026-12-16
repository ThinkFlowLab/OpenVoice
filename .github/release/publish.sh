set -euo pipefail
: "${GH_TOKEN:?Configure the protected macos-public environment first}"
repo="repos/$GITHUB_REPOSITORY"
name="OpenVoice-$VERSION-arm64.dmg"
tag="macos-v$VERSION"
previous=$(jq -er .tag_name "$RUNNER_TEMP/latest.json")
# Remove unpublished drafts for this tag: from an earlier failed attempt, and this one's if it fails.
# Publication is serialized, so they are ours; a release once public is never a draft again.
drop_drafts() {
  gh api --paginate "$repo/releases?per_page=100" -q ".[] | select(.draft and .tag_name == \"$tag\") | .id" |
    while read -r old; do gh api --method DELETE "$repo/releases/$old" > /dev/null; done
}
drop_drafts
trap '[[ $? == 0 ]] || drop_drafts' EXIT
(cd artifacts && sha256sum "$name" > "$name.sha256")
gh release create "$tag" --repo "$GITHUB_REPOSITORY" --draft --target "$SHA" \
  --generate-notes --notes-start-tag "$previous" --title "OpenVoice for macOS $VERSION" \
  --notes-file "$RUNNER_TEMP/release-notes.md" "artifacts/$name" "artifacts/$name.sha256"
id=$(gh release view "$tag" -R "$GITHUB_REPOSITORY" --json apiUrl -q '.apiUrl | split("/") | last')
[[ "$id" =~ ^[1-9][0-9]*$ ]]
digest() { sha256sum "artifacts/$1" | cut -d' ' -f1; }
gh api "$repo/releases/$id" | jq -e --arg tag "$tag" --arg sha "$SHA" --arg name "$name" \
  --arg dmg "sha256:$(digest "$name")" --arg sum "sha256:$(digest "$name.sha256")" '
  .draft and .tag_name == $tag and .target_commitish == $sha and (.assets|length) == 2
  and (.assets | all(.state == "uploaded") and any(.name == $name and .digest == $dmg)
  and any(.name == ($name + ".sha256") and .digest == $sum))'
# The only public transition. Re-read Latest after upload, under the same writer lock.
bash .github/release/check.sh
gh api --method PATCH "$repo/releases/$id" -F draft=false -F prerelease=false -f make_latest=true \
  | jq -e '.draft == false and .prerelease == false'
