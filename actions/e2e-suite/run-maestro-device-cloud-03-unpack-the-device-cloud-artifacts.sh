#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$ARTIFACTS_DIR"
if [ -f "$WORK/artifacts.zip" ]; then
  if command -v unzip >/dev/null 2>&1; then
    unzip -q -o "$WORK/artifacts.zip" -d "$ARTIFACTS_DIR/device-cloud"
  else
    python3 -m zipfile -e "$WORK/artifacts.zip" "$ARTIFACTS_DIR/device-cloud"
  fi
else
  echo "::warning::Device Cloud produced no artifacts archive for this run."
fi
if [ -f "$WORK/report.xml" ]; then
  mkdir -p "$ARTIFACTS_DIR/junit"
  cp "$WORK/report.xml" "$ARTIFACTS_DIR/junit/report.xml"
fi
if [ -f "$WORK/result.json" ]; then
  cp "$WORK/result.json" "$ARTIFACTS_DIR/device-cloud-result.json"
fi
