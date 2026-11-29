#!/usr/bin/env bash
set -euo pipefail
case "$ENABLED" in
  true | false) ;;
  *)
    echo "::error::runs-on-cache-bypass: enabled must be 'true' or 'false', got '$ENABLED'"
    exit 1
    ;;
esac
applied=false
if [ "$ENABLED" = true ]; then
  if [ -n "${ZCTIONS_RESULTS_URL:-}" ] || [ -n "${ZCTIONS_CACHE_URL:-}" ]; then
    applied=true
  else
    echo "::notice::runs-on-cache-bypass: not a RunsOn s3-cache runner, nothing to bypass"
  fi
fi
echo "applied=$applied" >> "$GITHUB_OUTPUT"
