#!/usr/bin/env bash
set -euo pipefail
case "$APP_WARM_SECONDS" in
  ''|*[!0-9]*|0[0-9]*)
    echo "::error::app-warm-seconds '$APP_WARM_SECONDS' must be a non-negative integer without leading zeros."
    exit 1
    ;;
esac
echo "Warming '$APP_ID': launch, settle ${APP_WARM_SECONDS}s, terminate."
xcrun simctl launch "$SIMULATOR_UDID" "$APP_ID"
sleep "$APP_WARM_SECONDS"
if ! xcrun simctl terminate "$SIMULATOR_UDID" "$APP_ID"; then
  if grep -qF "UIKitApplication:${APP_ID}[" <<EOF; then
$(xcrun simctl spawn "$SIMULATOR_UDID" launchctl list 2>/dev/null)
EOF
    echo "::error::simctl terminate failed for '$APP_ID' and the app is still running; the first flow would not start from a terminated app."
    exit 1
  fi
  echo "::warning::simctl terminate failed for '$APP_ID'; the app had already exited on its own during the warm-up settle."
fi
