#!/usr/bin/env bash
set -euo pipefail
command -v adb >/dev/null 2>&1 || { echo "::error::'adb' is required but is not on PATH."; exit 1; }
test -n "$ANDROID_SERIAL" || { echo "::error::android-serial is required; this action drives an already-booted device and never boots one itself."; exit 1; }
for dim in "$DISPLAY_WIDTH" "$DISPLAY_HEIGHT" "$DISPLAY_DENSITY"; do
  case "$dim" in
    ''|*[!0-9]*|0*)
      echo "::error::width/height/density must each be a positive integer without leading zeros; got width='$DISPLAY_WIDTH' height='$DISPLAY_HEIGHT' density='$DISPLAY_DENSITY'."
      exit 1
      ;;
  esac
done
sdk=$(adb -s "$ANDROID_SERIAL" shell getprop ro.build.version.sdk </dev/null | tr -d '[:space:]')
case "$sdk" in
  ''|*[!0-9]*)
    echo "::error::Could not read ro.build.version.sdk from '$ANDROID_SERIAL' (got '$sdk'); is the device booted and adb-reachable?"
    exit 1
    ;;
esac
if [ "$sdk" -lt 33 ]; then
  echo "::error::Device '$ANDROID_SERIAL' runs API level $sdk, but per-app locales ('cmd locale set-app-locales') require API 33+. Use a newer image."
  exit 1
fi
adb -s "$ANDROID_SERIAL" shell wm size "${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}"
adb -s "$ANDROID_SERIAL" shell wm density "$DISPLAY_DENSITY"
