#!/usr/bin/env bash
set -euo pipefail
if ! command -v node >/dev/null 2>&1; then
  echo "::error::node is required to generate the Expo Updates manifest but was not found on PATH."
  exit 1
fi
