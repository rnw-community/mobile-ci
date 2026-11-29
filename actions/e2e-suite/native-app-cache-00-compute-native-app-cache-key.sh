#!/usr/bin/env bash
set -euo pipefail
echo "key=native-app-v1-${PROFILE}-${RUNNER_OS}-${ARCH}-${TOOLCHAIN}-${FINGERPRINT}" >> "$GITHUB_OUTPUT"
