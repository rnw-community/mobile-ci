#!/usr/bin/env bash
set -euo pipefail
test -n "$DEVICE_NAME" || { echo "::error::device-name is required; it derives the raw/android/<device-slug> output path segment."; exit 1; }
case "$DEVICE_NAME" in
  *[!A-Za-z0-9\ ._-]*)
    echo "::error::device-name '$DEVICE_NAME' must match ^[A-Za-z0-9 ._-]+\$."
    exit 1
    ;;
esac
slug=$(printf '%s' "$DEVICE_NAME" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
test -n "$slug" || { echo "::error::device-name '$DEVICE_NAME' slugified to an empty string."; exit 1; }
rm -rf "$OUTPUT_DIR/raw/android/$slug"
echo "slug=$slug" >> "$GITHUB_OUTPUT"
