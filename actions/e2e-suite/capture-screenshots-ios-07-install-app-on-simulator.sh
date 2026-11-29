#!/usr/bin/env bash
set -euo pipefail
test -d "$APP_PATH"
xcrun simctl install "$SIMULATOR_UDID" "$APP_PATH"
