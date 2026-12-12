#!/usr/bin/env bash
# A desktop workflow may already have exercised this exact PR merge checkout.
set -euo pipefail
api="repos/$GITHUB_REPOSITORY/actions"
archive=securemesh-linux-x64.tar.gz
commit=$(git rev-parse HEAD)
[[ "$commit" == "$GITHUB_SHA" && "$SOURCE_HEAD" =~ ^[0-9a-f]{40}$ ]]
runs=$(gh api "$api/workflows/desktop-bundles.yml/runs?head_sha=$SOURCE_HEAD&per_page=20") || exit 0
while read -r run; do
  jobs=$(gh api "$api/runs/$run/jobs?per_page=100") || continue
  jq -e 'any(.jobs[]; (.name | startswith("desktop (ubuntu-24.04, linux,")) and .conclusion == "success")' <<<"$jobs" >/dev/null || continue
  artifacts=$(gh api "$api/runs/$run/artifacts?name=securemesh-linux-candidate") || continue
  entry=$(jq -r '.artifacts[] | select(.name=="securemesh-linux-candidate" and (.expired|not)) | [.id,.digest] | @tsv' <<<"$artifacts")
  [[ -n "$entry" ]] || continue
  read -r id digest <<<"$entry"
  [[ "$id" =~ ^[0-9]+$ && "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]
  zip="$RUNNER_TEMP/desktop-candidate.zip"
  gh api "$api/artifacts/$id/zip" > "$zip"
  python3 tests/android/linux_bundle.py "$zip" "$digest" "$commit" "$RUNNER_TEMP/$archive" || {
    status=$?
    [[ $status == 3 ]] && continue
    exit "$status"
  }
  echo "run=$run" >> "$GITHUB_OUTPUT"
  echo "id=$id" >> "$GITHUB_OUTPUT"
  exit 0
done < <(jq -r --arg head "$SOURCE_HEAD" --arg repo "$GITHUB_REPOSITORY" \
  '.workflow_runs[] | select(.head_sha==$head and .head_repository.full_name==$repo and (.event=="pull_request" or .event=="workflow_dispatch")) | .id' <<<"$runs")
