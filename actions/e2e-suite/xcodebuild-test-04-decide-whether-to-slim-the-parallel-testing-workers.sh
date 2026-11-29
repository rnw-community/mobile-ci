#!/usr/bin/env bash
set -euo pipefail
case "$SLIM_WORKERS" in
  auto|true|false) ;;
  *) echo "::error::slim-workers must be 'auto', 'true' or 'false' (got '$SLIM_WORKERS')."; exit 1 ;;
esac
if [ "$SLIM_WORKERS" = 'true' ] && [ "$PARALLEL_TESTING" != 'YES' ]; then
  echo "::error::slim-workers 'true' asks for the parallel-testing worker clones to be slimmed, but parallel-testing is '$PARALLEL_TESTING', so Xcode boots no worker clones. Set parallel-testing to 'YES', or slim-workers to 'auto'."
  exit 1
fi
if [ "$SLIM_WORKERS" = 'true' ] && [ -z "$SLIM_PROFILE" ]; then
  echo "::error::slim-workers 'true' needs a slim-profile to slim the worker clones with; pass the lease's own (simulator-lease defaults to 'bundled')."
  exit 1
fi
if [ "$SLIM_WORKERS" = 'false' ] || [ "$PARALLEL_TESTING" != 'YES' ]; then
  echo 'enabled=false' >> "$GITHUB_OUTPUT"
  exit 0
fi
if [ -z "$SLIM_PROFILE" ]; then
  echo "::notice::parallel-testing is 'YES' but slim-profile is empty, so every worker clone boots stock (simslim keeps disable overrides keyed by UDID and a clone gets a new one). Pass the lease's slim-profile to slim them as they boot."
  echo 'enabled=false' >> "$GITHUB_OUTPUT"
  exit 0
fi
if [ "$SLIM_PROFILE" = 'bundled' ]; then
  SLIM_PROFILE="$(cd "$GITHUB_ACTION_PATH/../.." 2>/dev/null && pwd)/profiles/ci.json"
  echo "slim-profile 'bundled' resolved to this release's shipped profile '$SLIM_PROFILE'."
else
  case "$SLIM_PROFILE" in
    /*) ;;
    *) SLIM_PROFILE="$GITHUB_WORKSPACE/$SLIM_PROFILE" ;;
  esac
fi
if [ ! -f "$SLIM_PROFILE" ]; then
  echo "::error::slim-profile '$SLIM_PROFILE' does not exist ('bundled' resolves to this release's profiles/ci.json, any other value against the repository root)."
  exit 1
fi
{
  echo 'enabled=true'
  echo "profile=$SLIM_PROFILE"
} >> "$GITHUB_OUTPUT"
