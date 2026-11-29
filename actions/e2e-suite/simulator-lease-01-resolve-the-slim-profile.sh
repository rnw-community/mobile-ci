#!/usr/bin/env bash
set -euo pipefail
if [ "$SLIM_PROFILE" = 'bundled' ]; then
  SLIM_PROFILE="$(cd "$GITHUB_ACTION_PATH/../.." 2>/dev/null && pwd)/profiles/ci.json"
  echo "slim-profile 'bundled' resolved to this release's shipped profile '$SLIM_PROFILE'."
fi
if [ ! -f "$SLIM_PROFILE" ]; then
  echo "::error::slim-profile '$SLIM_PROFILE' does not exist ('bundled' resolves to this release's profiles/ci.json, any other value against the checkout)."
  exit 1
fi
echo "path=$SLIM_PROFILE" >> "$GITHUB_OUTPUT"
