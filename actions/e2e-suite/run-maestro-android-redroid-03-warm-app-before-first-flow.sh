#!/usr/bin/env bash
set -euo pipefail
case "$APP_WARM_SECONDS" in
  ''|*[!0-9]*|0[0-9]*)
    echo "::error::app-warm-seconds '$APP_WARM_SECONDS' must be a non-negative integer without leading zeros."
    exit 1
    ;;
esac
echo "Warming '$APP_ID': launch, settle ${APP_WARM_SECONDS}s, force-stop."
if ! adb -s "$ANDROID_SERIAL" shell monkey -p "$APP_ID" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; then
  echo "::warning::Warm-up launch of '$APP_ID' reported a non-zero status; continuing (warming is best-effort)."
fi
sleep "$APP_WARM_SECONDS"
adb -s "$ANDROID_SERIAL" shell am force-stop "$APP_ID" >/dev/null 2>&1 || true
