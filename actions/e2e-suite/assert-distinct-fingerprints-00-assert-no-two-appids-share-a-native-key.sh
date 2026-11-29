#!/usr/bin/env bash
set -euo pipefail
case "$PLATFORM" in
  ios|android) ;;
  *)
    echo "::error::Unsupported platform '$PLATFORM'; expected 'ios' or 'android'."
    exit 1
    ;;
esac
bash "$ASSERT_SCRIPT" "$PLATFORM" "$PLANS" "${REQUIRE_APP_ID:-true}"
