#!/usr/bin/env bash
set -euo pipefail
has_paths=false
case "$CACHE_PATHS" in
  *[![:space:]]*) has_paths=true ;;
esac
if [ "$has_paths" = false ] && [ -z "$CACHE_KEY" ]; then
  echo "No install-cache paths or key set; the install cache is off."
  exit 0
fi
if [ "$has_paths" = false ] || [ -z "$CACHE_KEY" ]; then
  echo "::error::install-cache paths and key are set together: set both, or neither."
  exit 1
fi
key="install-cache-v1-${RUNNER_OS_NAME}-${CACHE_KEY}"
case "$CACHE_KEY" in
  *,*)
    echo "::error::install-cache key '$CACHE_KEY' contains a comma, which actions/cache rejects."
    exit 1
    ;;
esac
if [ "${#key}" -gt 512 ]; then
  echo "::error::install-cache key '$key' is longer than the 512 characters actions/cache accepts."
  exit 1
fi
echo "key=$key" >> "$GITHUB_OUTPUT"
