#!/usr/bin/env bash
set -euo pipefail
work="$RUNNER_TEMP/expo-repack"
output="$work/out/$(basename "$SOURCE_APP")"
mkdir -p "$(dirname "$OUTPUT_PATH")"
if [ "$PLATFORM" = ios ]; then
  if [ ! -f "$output/main.jsbundle" ]; then
    echo "::error::The repacked .app has no main.jsbundle; the re-bundle did not land."
    exit 1
  fi
  tar -czf "$OUTPUT_PATH" -C "$(dirname "$output")" "$(basename "$output")"
else
  cp "$output" "$OUTPUT_PATH"
fi
echo "app-path=$OUTPUT_PATH" >> "$GITHUB_OUTPUT"
echo "Repacked $PLATFORM binary written to $OUTPUT_PATH."
