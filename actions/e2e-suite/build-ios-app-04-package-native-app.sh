#!/usr/bin/env bash
set -euo pipefail
app_path="$DERIVED_DATA_DIR/Build/Products/${CONFIGURATION}-iphonesimulator/${SCHEME}.app"
test -d "$app_path"
test -f "$app_path/main.jsbundle"
mkdir -p "$OUTPUT_DIR"
ditto "$app_path" "$OUTPUT_DIR/Base.app"
echo "app-path=$OUTPUT_DIR/Base.app" >> "$GITHUB_OUTPUT"
