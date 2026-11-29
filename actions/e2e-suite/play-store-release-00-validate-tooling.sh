#!/usr/bin/env bash
set -euo pipefail
if ! command -v node >/dev/null 2>&1; then
  echo "::error::node 18 or newer is required by play-store-release but was not found on PATH."
  exit 1
fi
