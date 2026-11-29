#!/usr/bin/env bash
set -euo pipefail
if ! command -v python3 >/dev/null 2>&1; then
  echo "::error::rerun-infra-failures needs python3 on PATH and found none."
  exit 1
fi
