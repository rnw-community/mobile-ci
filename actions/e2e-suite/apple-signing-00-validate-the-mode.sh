#!/usr/bin/env bash
set -euo pipefail
case "$MODE" in
  install|remove) ;;
  *) echo "::error::mode must be 'install' or 'remove' (got '$MODE'); a mistyped mode would skip both steps and report a green no-op."; exit 1 ;;
esac
