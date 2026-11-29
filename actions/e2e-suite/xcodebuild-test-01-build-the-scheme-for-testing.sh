#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
args=()
while IFS= read -r argument; do
  [ -n "$argument" ] || continue
  args+=("$argument")
done <<< "$COMMON_ARGS"
printf 'xcodebuild'
printf ' %q' "${args[@]}" build-for-testing
printf '\n'
xcodebuild "${args[@]}" build-for-testing
