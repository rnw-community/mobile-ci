#!/usr/bin/env bash
set -euo pipefail
test -n "${SIMULATOR_UDID:-}" || { echo "::error::SIMULATOR_UDID is not set; the simulator boot step must run before the slim check."; exit 1; }
case "$SIMULATOR_SLIM_REPAIR" in
  true|false) ;;
  *)
    echo "::error::simulator-slim-repair '$SIMULATOR_SLIM_REPAIR' must be 'true' or 'false'."
    exit 1
    ;;
esac
if [ -n "$SIMULATOR_REQUIRES" ] && ! grep -qE '^[A-Za-z0-9_-]+(,[A-Za-z0-9_-]+)*$' <<EOF; then
$SIMULATOR_REQUIRES
EOF
  echo "::error::simulator-requires '$SIMULATOR_REQUIRES' must be a comma-separated list of simslim feature IDs (letters, digits, '-', '_'); run 'simslim doctor --list' for the IDs."
  exit 1
fi
if [ -n "$SIMULATOR_SLIM_PROFILE" ]; then
  if [ "$SIMULATOR_SLIM_PROFILE" = 'bundled' ]; then
    SIMULATOR_SLIM_PROFILE="$(cd "$GITHUB_ACTION_PATH/../.." 2>/dev/null && pwd)/profiles/ci.json"
    echo "simulator-slim-profile 'bundled' resolved to this release's shipped profile '$SIMULATOR_SLIM_PROFILE'."
  fi
  if [ ! -f "$SIMULATOR_SLIM_PROFILE" ]; then
    echo "::error::simulator-slim-profile '$SIMULATOR_SLIM_PROFILE' does not exist or is not a file ('bundled' resolves to this release's profiles/ci.json, any other value against the workspace)."
    exit 1
  fi
  echo "Verifying simulator $SIMULATOR_UDID against slim profile '$SIMULATOR_SLIM_PROFILE'."
  if simslim verify "$SIMULATOR_UDID" --profile "$SIMULATOR_SLIM_PROFILE"; then
    :
  elif [ "$SIMULATOR_SLIM_REPAIR" != "true" ]; then
    echo "::error::Simulator '$SIMULATOR_UDID' drifted from slim profile '$SIMULATOR_SLIM_PROFILE' (see the drift listed above). Re-run 'simslim on $SIMULATOR_UDID --profile $SIMULATOR_SLIM_PROFILE' on the host, or set simulator-slim-repair: 'true' to repair in-job."
    exit 1
  else
    echo "::warning::Simulator '$SIMULATOR_UDID' drifted from slim profile '$SIMULATOR_SLIM_PROFILE'; repairing in-job with 'simslim on' (a shutdown, an offline write and one boot). Fix the host's provisioning so every shard stops paying for this."
    if ! simslim on "$SIMULATOR_UDID" --profile "$SIMULATOR_SLIM_PROFILE"; then
      echo "::error::'simslim on' failed to repair simulator '$SIMULATOR_UDID' against profile '$SIMULATOR_SLIM_PROFILE'."
      exit 1
    fi
    command -v perl >/dev/null 2>&1 || { echo "::error::'perl' is required to bound 'xcrun simctl bootstatus' with a timeout but is not on PATH."; exit 1; }
    if ! perl -e 'alarm shift; exec @ARGV' 300 xcrun simctl bootstatus "$SIMULATOR_UDID" -b; then
      echo "::error::Simulator '$SIMULATOR_UDID' did not report booted within 300s after the slim repair reboot."
      exit 1
    fi
    if ! simslim verify "$SIMULATOR_UDID" --profile "$SIMULATOR_SLIM_PROFILE"; then
      echo "::error::Simulator '$SIMULATOR_UDID' still does not match slim profile '$SIMULATOR_SLIM_PROFILE' after 'simslim on'; the runtime may predate iOS 18.5 (the earliest with persistent overrides) or the profile may be invalid."
      exit 1
    fi
  fi
fi
if [ -n "$SIMULATOR_SLIM_PROFILE" ]; then
  if measurement=$(simslim measure "$SIMULATOR_UDID" 2>&1); then
    {
      echo "### Slim simulator \`$SIMULATOR_UDID\`"
      echo
      echo "Profile: \`$SIMULATOR_SLIM_PROFILE\`"
      echo
      echo '```text'
      printf '%s\n' "$measurement"
      echo '```'
    } >> "$GITHUB_STEP_SUMMARY"
  else
    echo "::warning::'simslim measure' failed for '$SIMULATOR_UDID'; continuing without a footprint figure."
  fi
fi
if [ -n "$SIMULATOR_REQUIRES" ]; then
  echo "Checking required simulator features: $SIMULATOR_REQUIRES"
  if ! simslim doctor "$SIMULATOR_UDID" --requires "$SIMULATOR_REQUIRES"; then
    echo "::error::Simulator '$SIMULATOR_UDID' cannot serve required features '$SIMULATOR_REQUIRES' (see the BROKEN lines above); keep the backing daemons with the profile's 'keep'/'except' and re-run 'simslim on' on the host."
    exit 1
  fi
fi
