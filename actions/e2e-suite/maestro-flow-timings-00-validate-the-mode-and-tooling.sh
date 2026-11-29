#!/usr/bin/env bash
set -euo pipefail
case "$MODE" in
  fetch|select|record) ;;
  *)
    echo "::error::mode must be fetch, select or record, got '$MODE'."
    exit 1
    ;;
esac
if ! command -v python3 >/dev/null 2>&1; then
  echo "::error::maestro-flow-timings needs python3 on PATH and found none."
  exit 1
fi
