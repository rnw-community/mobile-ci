#!/usr/bin/env bash
set -euo pipefail
command -v simslim >/dev/null 2>&1 || { echo "::error::'simslim' is not on PATH after the install step."; exit 1; }
test -n "$SIMULATOR_UDID" || { echo '::error::No leased UDID; the acquire step must run before the slim check.'; exit 1; }
if [ ! -f "$SLIM_PROFILE" ]; then
  echo "::error::The resolved slim profile '$SLIM_PROFILE' does not exist; the profile step must run before the slim check."
  exit 1
fi
command -v perl >/dev/null 2>&1 || { echo "::error::'perl' is required to bound 'simslim on' and 'xcrun simctl bootstatus' with a timeout but is not on PATH."; exit 1; }
if [ "$LEASE_BOOTED" = 'false' ]; then
  echo "Applying '$SLIM_PROFILE' to the shut-down lease '$SIMULATOR_UDID' and booting it once with 'simslim on'."
  simslim_on_exit=0
  perl -e 'alarm shift; exec @ARGV' "$BOOT_TIMEOUT_SECONDS" simslim on "$SIMULATOR_UDID" --profile "$SLIM_PROFILE" || simslim_on_exit=$?
  if [ "$simslim_on_exit" -eq 142 ]; then
    echo "::error::'simslim on' did not slim and boot '$SIMULATOR_UDID' within ${BOOT_TIMEOUT_SECONDS}s; treating the boot as wedged."
    exit 1
  elif [ "$simslim_on_exit" -ne 0 ]; then
    echo "::error::'simslim on' failed to slim and boot '$SIMULATOR_UDID' with '$SLIM_PROFILE'."
    exit 1
  fi
  if ! perl -e 'alarm shift; exec @ARGV' "$BOOT_TIMEOUT_SECONDS" xcrun simctl bootstatus "$SIMULATOR_UDID" -b; then
    echo "::error::Simulator '$SIMULATOR_UDID' did not report booted within ${BOOT_TIMEOUT_SECONDS}s after 'simslim on'."
    exit 1
  fi
  if ! simslim verify "$SIMULATOR_UDID" --profile "$SLIM_PROFILE"; then
    echo "::error::Simulator '$SIMULATOR_UDID' does not match '$SLIM_PROFILE' after 'simslim on'; the runtime may predate iOS 18.5 (the earliest with persistent overrides) or the profile may be invalid."
    exit 1
  fi
elif simslim verify "$SIMULATOR_UDID" --profile "$SLIM_PROFILE"; then
  echo "Leased simulator $SIMULATOR_UDID already matches slim profile '$SLIM_PROFILE'."
elif [ "$SLIM_REPAIR" != 'true' ]; then
  echo "::error::Leased simulator '$SIMULATOR_UDID' does not match slim profile '$SLIM_PROFILE' and slim-repair is not 'true'. ${TEMPLATE_CLONED_FROM:+It was cloned from template '$TEMPLATE_CLONED_FROM', and a clone never inherits the disable overrides of its template (simslim keeps them on the host, keyed by UDID). }Set slim-repair to 'true' so the lease is slimmed before its first boot."
  exit 1
else
  echo "::notice::Leased simulator '$SIMULATOR_UDID' is not slim; applying '$SLIM_PROFILE' with 'simslim on' (a shutdown and one boot)."
  simslim_on_exit=0
  perl -e 'alarm shift; exec @ARGV' "$BOOT_TIMEOUT_SECONDS" simslim on "$SIMULATOR_UDID" --profile "$SLIM_PROFILE" || simslim_on_exit=$?
  if [ "$simslim_on_exit" -eq 142 ]; then
    echo "::error::'simslim on' did not apply '$SLIM_PROFILE' to '$SIMULATOR_UDID' and reboot it within ${BOOT_TIMEOUT_SECONDS}s; treating the boot as wedged."
    exit 1
  elif [ "$simslim_on_exit" -ne 0 ]; then
    echo "::error::'simslim on' failed to apply '$SLIM_PROFILE' to '$SIMULATOR_UDID'."
    exit 1
  fi
  if ! perl -e 'alarm shift; exec @ARGV' "$BOOT_TIMEOUT_SECONDS" xcrun simctl bootstatus "$SIMULATOR_UDID" -b; then
    echo "::error::Simulator '$SIMULATOR_UDID' did not report booted within ${BOOT_TIMEOUT_SECONDS}s after the slim reboot."
    exit 1
  fi
  if ! simslim verify "$SIMULATOR_UDID" --profile "$SLIM_PROFILE"; then
    echo "::error::Simulator '$SIMULATOR_UDID' still does not match '$SLIM_PROFILE' after 'simslim on'; the runtime may predate iOS 18.5 (the earliest with persistent overrides) or the profile may be invalid."
    exit 1
  fi
fi
measurement="${RUNNER_TEMP}/simslim-measure-$$.txt"
if simslim measure "$SIMULATOR_UDID" > "$measurement" 2>&1; then
  footprint=$(grep -E '[0-9]' "$measurement" | tail -n 1 | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
else
  footprint=''
  echo "::warning::'simslim measure' failed for '$SIMULATOR_UDID'; continuing without a footprint figure."
fi
{
  echo 'slimmed=true'
  echo "footprint=$footprint"
} >> "$GITHUB_OUTPUT"
{
  echo "### Slim simulator lease \`$SIMULATOR_UDID\`"
  echo
  echo "Profile: \`$SLIM_PROFILE\`"
  echo
  echo '```text'
  cat "$measurement"
  echo '```'
} >> "$GITHUB_STEP_SUMMARY"
rm -f "$measurement"
