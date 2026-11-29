#!/usr/bin/env bash
set -euo pipefail
if ! xcrun simctl status_bar "$SIMULATOR_UDID" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100; then
  echo "::error::'xcrun simctl status_bar override' failed for simulator '$SIMULATOR_UDID'; set status-bar-override to 'false' to capture with the real status bar instead."
  exit 1
fi
