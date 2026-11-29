#!/usr/bin/env bash
set -euo pipefail
test -f "$APK_PATH" || { echo "::error::apk-path '$APK_PATH' is not a file."; exit 1; }
adb -s "$ANDROID_SERIAL" install -r "$APK_PATH"
