#!/usr/bin/env bash
set -euo pipefail
case "$MODE" in
  acquire|release) ;;
  *) echo "::error::mode must be 'acquire' or 'release' (got '$MODE'); a mistyped mode would skip both steps and leak the leased device behind a green run."; exit 1 ;;
esac
