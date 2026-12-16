set -euo pipefail
# Is run $1 (the Actions API's JSON for it) a finished candidate build of main's $SHA, attempt $ATTEMPT,
# made with the build workflow dev ($GITHUB_SHA) has now? Needs dev's history checked out.
workflow=.github/workflows/macos-candidate.yml
jq -e --arg repo "$GITHUB_REPOSITORY" --arg sha "$SHA" --arg attempt "$ATTEMPT" --arg path "$workflow" '
  .path == $path and .head_repository.full_name == $repo
  and .conclusion == "success" and .status == "completed" and (.run_attempt|tostring) == $attempt
  and ((.event == "workflow_run" and .head_branch == "dev")
    or (.event == "workflow_dispatch" and .head_branch == "main" and .head_sha == $sha))' "$1" > /dev/null
# A workflow_run build runs dev's workflow at the time (its head_sha) on main's commit. Later dev commits
# elsewhere keep the measured artifact; a changed build workflow needs a new build and new evidence.
built=$(jq -er .head_sha "$1")
[[ "$built" =~ ^[0-9a-f]{40}$ ]]
git merge-base --is-ancestor "$built" "$GITHUB_SHA"
git diff --quiet "$built" "$GITHUB_SHA" -- "$workflow"
