#!/usr/bin/env bash
set -euo pipefail
if [ -z "$DEFAULT_BRANCH" ]; then
  echo "::error::default-branch is empty, so an artifact built by a pull request cannot be told apart from one built by the default branch. Pass it explicitly."
  exit 1
fi
listing="$RUNNER_TEMP/expo-base-binary-artifacts.$$.json"
if ! gh api "repos/${GITHUB_REPOSITORY}/actions/artifacts?name=${ARTIFACT_NAME}&per_page=100" > "$listing"; then
  echo "::error::The artifacts API query for $ARTIFACT_NAME failed. An unreadable API is not an absent base."
  rm -f "$listing"
  exit 1
fi
artifact_id=$(jq -r --arg branch "$DEFAULT_BRANCH" '
  [.artifacts[]
    | select(.expired | not)
    | select(.workflow_run.head_branch == $branch)
    | select(.workflow_run.head_repository_id == .workflow_run.repository_id)]
  | sort_by(.created_at) | last | .id // empty' "$listing")
rm -f "$listing"
if [ -z "$artifact_id" ]; then
  {
    echo "found=false"
    echo "path="
    echo "source=none"
  } >> "$GITHUB_OUTPUT"
  echo "::notice::No $DEFAULT_BRANCH-built artifact named $ARTIFACT_NAME; this build has to produce one."
  exit 0
fi

scratch="$RUNNER_TEMP/expo-base-binary-unzip.$$"
rm -rf "$scratch"
mkdir -p "$scratch"
archive="$RUNNER_TEMP/expo-base-binary-${ARTIFACT_NAME}.zip"
rm -f "$archive"
gh api "repos/${GITHUB_REPOSITORY}/actions/artifacts/${artifact_id}/zip" > "$archive"
unzip -q -o "$archive" -d "$scratch"
rm -f "$archive"
unpacked=$(find "$scratch" -type f | LC_ALL=C sort | head -1)
if [ -z "$unpacked" ]; then
  echo "::error::Artifact $ARTIFACT_NAME ($artifact_id) unpacked to nothing; a base that cannot be read is not a base."
  rm -rf "$scratch"
  exit 1
fi
mkdir -p "$DESTINATION"
base_path="$DESTINATION/$(basename "$unpacked")"
cp "$unpacked" "$base_path"
rm -rf "$scratch"
{
  echo "found=true"
  echo "path=$base_path"
  echo "source=artifact"
} >> "$GITHUB_OUTPUT"
echo "Downloaded the base binary $ARTIFACT_NAME into $base_path."
