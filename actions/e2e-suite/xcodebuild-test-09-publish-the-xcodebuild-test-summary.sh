#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
command -v jq >/dev/null 2>&1 || { echo "::error::'jq' is required to read the .xcresult summary but is not on PATH."; exit 1; }
if [ ! -e "$RESULT_BUNDLE_PATH" ]; then
  echo "::error::No result bundle at '$RESULT_BUNDLE_PATH'; xcodebuild produced no test evidence, which is never a pass."
  exit 1
fi
summary_json="${RUNNER_TEMP}/xcresult-summary-$$.json"
if ! xcrun xcresulttool get test-results summary --path "$RESULT_BUNDLE_PATH" --format json > "$summary_json"; then
  echo "::error::'xcrun xcresulttool get test-results summary' failed for '$RESULT_BUNDLE_PATH'; the run cannot be verified and is not treated as a pass."
  exit 1
fi
total=$(jq -r '.totalTestCount // 0' "$summary_json")
passed=$(jq -r '.passedTests // 0' "$summary_json")
failed=$(jq -r '.failedTests // 0' "$summary_json")
skipped=$(jq -r '.skippedTests // 0' "$summary_json")
expected_failures=$(jq -r '.expectedFailures // 0' "$summary_json")
{
  echo "tests-total=$total"
  echo "tests-failed=$failed"
} >> "$GITHUB_OUTPUT"
shard_label=''
if [ "$SHARD_COUNT" != '1' ]; then
  shard_label=" — shard ${SHARD_INDEX}/${SHARD_COUNT}"
fi
{
  echo "### xcodebuild test — \`${SCHEME}\`${shard_label}"
  echo
  echo '| Total | Passed | Failed | Skipped | Expected failures |'
  echo '| ----- | ------ | ------ | ------- | ----------------- |'
  echo "| $total | $passed | $failed | $skipped | $expected_failures |"
} >> "$GITHUB_STEP_SUMMARY"
rm -f "$summary_json"
if [ "$total" -eq 0 ]; then
  echo '::error::The result bundle reports zero executed tests. A test run that ran nothing is a configuration failure, not a pass.'
  exit 1
fi
echo "Executed $total test(s): $passed passed, $failed failed, $skipped skipped."
