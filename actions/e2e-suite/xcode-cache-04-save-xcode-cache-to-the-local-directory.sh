#!/usr/bin/env bash
set -euo pipefail
command -v rsync >/dev/null 2>&1 || { echo "::error::'rsync' is required by the local cache backend but is not on PATH."; exit 1; }
cd "$WORKING_DIRECTORY"
case "$CACHE_KEY" in
  ''|*/*|*..*) echo "::error::Refusing to use cache key '$CACHE_KEY' as a directory name under local-dir; it is not a single safe path component."; exit 1 ;;
esac
mkdir -p "$LOCAL_DIR"
entry="$LOCAL_DIR/$CACHE_KEY"
staging="$(mktemp -d "$LOCAL_DIR/.staging-XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/derived-data" "$staging/spm-clones" "$staging/cas"
rsync -a "$DERIVED_DATA_DIR/" "$staging/derived-data/"
rsync -a "$SPM_CLONES_DIR/" "$staging/spm-clones/"
rsync -a "$CAS_DIR/" "$staging/cas/"
date -u '+%Y-%m-%dT%H:%M:%SZ' > "$staging/.complete"
if [ -e "$entry" ] || ! mv "$staging" "$entry" 2>/dev/null; then
  echo "::notice::'$CACHE_KEY' is already published; keeping that entry and discarding this identical one."
  rm -rf "$staging"
fi
echo "Saved the local cache entry $CACHE_KEY"
