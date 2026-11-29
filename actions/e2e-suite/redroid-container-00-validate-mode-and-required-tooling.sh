#!/usr/bin/env bash
set -euo pipefail
case "$MODE" in
  start|teardown) ;;
  *)
    echo "::error::mode '$MODE' must be 'start' or 'teardown'."
    exit 1
    ;;
esac
command -v timeout >/dev/null 2>&1 || { echo "::error::'timeout' (GNU coreutils) is required to bound the docker pull/teardown calls below but is not on PATH."; exit 1; }
