#!/usr/bin/env bash
command -v timeout >/dev/null 2>&1 || { echo "::error::'timeout' (GNU coreutils) is required to bound the adb diagnostic and teardown calls below but is not on PATH."; exit 1; }