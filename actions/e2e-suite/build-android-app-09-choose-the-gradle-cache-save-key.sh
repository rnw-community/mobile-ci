#!/usr/bin/env bash
set -euo pipefail
key=''
if [ "$EVENT_NAME" = 'pull_request' ]; then
  echo 'Pull request: the Gradle cache is restored but not saved; a pull-request save is scoped to its own ref and uploads gigabytes no other run can restore.'
elif [ "$CACHE_HIT" != 'true' ]; then
  case "$BUILD_OUTCOME" in
    success)
      key="$CACHE_KEY"
      ;;
    failure|cancelled)
      key="${CACHE_KEY}-partial-${RUN_ID}-${RUN_ATTEMPT}"
      echo "::notice::The build did not succeed (${BUILD_OUTCOME}); saving the Gradle cache it warmed as ${key} so the next build restores it."
      ;;
  esac
fi
echo "key=${key}" >> "$GITHUB_OUTPUT"
