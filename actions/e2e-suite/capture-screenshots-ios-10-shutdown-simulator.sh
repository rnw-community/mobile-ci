#!/usr/bin/env bash
if [ -z "${SIMULATOR_UDID:-}" ]; then
  exit 0
fi
if command -v perl >/dev/null 2>&1; then
  perl -e 'alarm shift; exec @ARGV' 30 xcrun simctl shutdown "$SIMULATOR_UDID" || echo "::warning::xcrun simctl shutdown timed out or failed for simulator '$SIMULATOR_UDID'."
else
  echo "::warning::'perl' is not on PATH; skipping the bounded simulator shutdown."
fi
