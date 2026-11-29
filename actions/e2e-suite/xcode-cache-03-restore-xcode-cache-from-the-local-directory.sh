#!/usr/bin/env bash
set -euo pipefail
command -v rsync >/dev/null 2>&1 || { echo "::error::'rsync' is required by the local cache backend but is not on PATH."; exit 1; }
cd "$WORKING_DIRECTORY"
case "$CACHE_KEY" in
  ''|*/*|*..*) echo "::error::Refusing to use cache key '$CACHE_KEY' as a directory name under local-dir; it is not a single safe path component."; exit 1 ;;
esac
entry="$LOCAL_DIR/$CACHE_KEY"
if [ ! -f "$entry/.complete" ]; then
  echo "cache-hit=false" >> "$GITHUB_OUTPUT"
  echo "Local cache miss for $CACHE_KEY"
  exit 0
fi
rsync -a --delete "$entry/derived-data/" "$DERIVED_DATA_DIR/"
rsync -a --delete "$entry/spm-clones/" "$SPM_CLONES_DIR/"
rsync -a --delete "$entry/cas/" "$CAS_DIR/"
echo "cache-hit=true" >> "$GITHUB_OUTPUT"
echo "Local cache hit for $CACHE_KEY"
