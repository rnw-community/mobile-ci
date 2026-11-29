#!/usr/bin/env bash
set -euo pipefail
case "$SIMULATOR_REDUCE_MOTION" in
  true) xcrun simctl spawn "$SIMULATOR_UDID" defaults write com.apple.Accessibility ReduceMotionEnabled -bool true ;;
  false) ;;
  *)
    echo "::error::simulator-reduce-motion '$SIMULATOR_REDUCE_MOTION' must be 'true' or 'false'."
    exit 1
    ;;
esac
