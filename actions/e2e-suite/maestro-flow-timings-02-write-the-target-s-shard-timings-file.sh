#!/usr/bin/env bash
set -euo pipefail
if [ -z "$TARGET" ]; then
  echo "::error::select needs target."
  exit 1
fi
file="$RUNNER_TEMP/maestro-shard-timings-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}-$$.json"
python3 -I "$GITHUB_ACTION_PATH/../../scripts/maestro/flow-timings.py" select --target "$TARGET" --output "$file"
echo "file=$file" >> "$GITHUB_OUTPUT"
