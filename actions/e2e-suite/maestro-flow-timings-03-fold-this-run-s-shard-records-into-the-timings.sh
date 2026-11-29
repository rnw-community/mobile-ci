#!/usr/bin/env bash
set -euo pipefail
if [ -z "$RECORDS_DIR" ] || [ -z "$ARTIFACT_PREFIX" ] || [ -z "$ARTIFACT_NAME" ]; then
  echo "::error::record needs records-dir, artifact-prefix and artifact-name."
  exit 1
fi
out="$RUNNER_TEMP/maestro-flow-timings-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}"
mkdir -p "$out"
python3 -I "$GITHUB_ACTION_PATH/../../scripts/maestro/flow-timings.py" record \
  --records-dir "$RECORDS_DIR" --artifact-prefix "$ARTIFACT_PREFIX" --output "$out/flow-timings.json"
echo "dir=$out" >> "$GITHUB_OUTPUT"
