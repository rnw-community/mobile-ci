#!/usr/bin/env bash
set -euo pipefail
available_devices=$(xcrun simctl list devices available)
device_name_of() {
  printf '%s\n' "$1" \
    | sed -E 's/^[[:space:]]+//' \
    | sed -E 's/[[:space:]]+$//' \
    | sed -E 's/ \([0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\) \([A-Za-z ]+\)$//'
}
if [ -n "$SIMULATOR_DEVICE" ]; then
  device_line=''
  while IFS= read -r line; do
    udid=$(grep -oE '[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}' <<< "$line" || true)
    [ -n "$udid" ] || continue
    if [ "$(device_name_of "$line")" = "$SIMULATOR_DEVICE" ]; then
      device_line="$line"
      break
    fi
  done <<< "$available_devices"
  if [ -z "$device_line" ]; then
    echo "::error::simulator-device '$SIMULATOR_DEVICE' has no exact match among available simulators. Available devices:"
    echo "$available_devices"
    exit 1
  fi
else
  device_line=$(grep -E '^\s+iPhone.*\(' <<< "$available_devices" | tail -1)
  test -n "$device_line"
  echo "::notice::No simulator-device pinned; booted '$(device_name_of "$device_line")' via the last-available heuristic. Pin simulator-device to stop this choice from silently changing when the runner pool's device set changes."
fi
device_udid=$(grep -oE '[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}' <<< "$device_line")
test -n "$device_udid"
command -v perl >/dev/null 2>&1 || { echo "::error::'perl' is required to bound 'xcrun simctl bootstatus' with a timeout but is not on PATH (macOS ships it by default; something removed it from this runner)."; exit 1; }
echo "Booting simulator: $device_line"
xcrun simctl boot "$device_udid" || true
bootstatus_timeout_seconds=300
if perl -e 'alarm shift; exec @ARGV' "$bootstatus_timeout_seconds" xcrun simctl bootstatus "$device_udid" -b; then
  :
else
  bootstatus_exit=$?
  if [ "$bootstatus_exit" -eq 142 ]; then
    echo "::error::xcrun simctl bootstatus timed out after ${bootstatus_timeout_seconds}s waiting for simulator '$device_udid' to report booted; treating it as wedged."
  else
    echo "::error::xcrun simctl bootstatus failed for simulator '$device_udid' (exit $bootstatus_exit)."
  fi
  exit 1
fi
echo "SIMULATOR_UDID=$device_udid" >> "$GITHUB_ENV"
