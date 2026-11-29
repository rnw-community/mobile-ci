#!/usr/bin/env bash
set -euo pipefail
test -n "$SIMULATOR_DEVICE" || { echo "::error::simulator-device is required for capture-screenshots-ios; deterministic capture needs a pinned device."; exit 1; }
slug=$(printf '%s' "$SIMULATOR_DEVICE" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
test -n "$slug" || { echo "::error::simulator-device '$SIMULATOR_DEVICE' slugified to an empty string."; exit 1; }
rm -rf "$OUTPUT_DIR/raw/ios/$slug"
echo "slug=$slug" >> "$GITHUB_OUTPUT"
