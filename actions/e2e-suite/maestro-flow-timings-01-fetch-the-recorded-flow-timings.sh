#!/usr/bin/env bash
set -euo pipefail
if [ -z "$ARTIFACT_NAME" ] || [ -z "$BRANCH" ]; then
  echo "::error::fetch needs artifact-name and branch."
  exit 1
fi
timings="$(python3 -I "$GITHUB_ACTION_PATH/../../scripts/maestro/flow-timings.py" fetch \
  --repository "$REPOSITORY" --name "$ARTIFACT_NAME" --branch "$BRANCH")"
printf 'timings=%s\n' "$timings" >> "$GITHUB_OUTPUT"
