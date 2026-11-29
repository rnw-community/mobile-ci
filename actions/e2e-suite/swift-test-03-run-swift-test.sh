#!/usr/bin/env bash
set -euo pipefail
cd "$PACKAGE_PATH"
swift --version
log="${RUNNER_TEMP}/swift-test-$$.log"
status=0
# shellcheck disable=SC2086
swift test --parallel $EXTRA_ARGS 2>&1 | tee "$log" || status="${PIPESTATUS[0]}"
echo "log=$log" >> "$GITHUB_OUTPUT"
echo "status=$status" >> "$GITHUB_OUTPUT"
exit "$status"
