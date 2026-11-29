#!/usr/bin/env bash
set -euo pipefail
if [ "${TEST_STATUS:-1}" = '0' ]; then
  verdict='passed'
else
  verdict='failed'
fi
{
  echo "### swift test — \`$PACKAGE_PATH\` ($verdict)"
  echo
  echo '```text'
  grep -E '^(Test Suite .* (passed|failed)|Executed [0-9]+ test|.*Test run with [0-9]+ test)' "$TEST_LOG" | tail -40 || true
  echo '```'
} >> "$GITHUB_STEP_SUMMARY"
rm -f "$TEST_LOG"
