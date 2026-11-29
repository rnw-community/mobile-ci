#!/usr/bin/env bash
set -euo pipefail
if [ ! -d "$SOURCE_DIR" ]; then
  echo "::error::source-dir '$SOURCE_DIR' does not exist or is not a directory."
  exit 1
fi
case "$RELEASE_TAG" in
  ''|*/*)
    echo "::error::tag must be a non-empty release tag without '/'; got '$RELEASE_TAG'."
    exit 1
    ;;
esac
case "$PRUNE_PREFIX" in
  *[!A-Za-z0-9._-]*)
    echo "::error::prune-prefix must be empty or only [A-Za-z0-9._-]; got '$PRUNE_PREFIX'."
    exit 1
    ;;
esac
case "$PRUNE_KEEP" in
  ''|*[!0-9]*)
    echo "::error::prune-keep must be a non-negative integer; got '$PRUNE_KEEP'."
    exit 1
    ;;
esac
case "$PRUNE_GRACE_MINUTES" in
  ''|*[!0-9]*)
    echo "::error::prune-grace-minutes must be a non-negative integer; got '$PRUNE_GRACE_MINUTES'."
    exit 1
    ;;
esac
for tool in node gh; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "::error::$tool is required but was not found on PATH."
    exit 1
  fi
done
