#!/usr/bin/env bash
set -euo pipefail
command -v jq >/dev/null 2>&1 || { echo "::error::'jq' is required to resolve the simulator device type and runtime but is not on PATH."; exit 1; }
command -v perl >/dev/null 2>&1 || { echo "::error::'perl' is required to bound 'xcrun simctl bootstatus' with a timeout but is not on PATH (macOS ships it by default; something removed it from this runner)."; exit 1; }
if [ -z "$DEVICE_TYPE" ]; then
  echo "::error::device-type is required for mode 'acquire'; this action never guesses a device."
  exit 1
fi
case "$NAME_PREFIX" in
  ''|*[!A-Za-z0-9._-]*) echo "::error::name-prefix '$NAME_PREFIX' must be non-empty and contain only letters, digits, '.', '_' or '-'."; exit 1 ;;
  mobile-ci-template-*) echo "::error::name-prefix '$NAME_PREFIX' is inside the reserved 'mobile-ci-template-' namespace, which 'mode: release' refuses to delete; a lease named from it would leak a simulator on this runner."; exit 1 ;;
esac
if ! grep -qE '^[1-9][0-9]*$' <<EOF; then
$BOOT_TIMEOUT_SECONDS
EOF
  echo "::error::boot-timeout-seconds '$BOOT_TIMEOUT_SECONDS' must be a positive integer."
  exit 1
fi
case "$TEMPLATE_STRATEGY" in
  none|auto) ;;
  *) echo "::error::template-strategy must be 'none' or 'auto' (got '$TEMPLATE_STRATEGY')."; exit 1 ;;
esac
if [ "$TEMPLATE_STRATEGY" = 'auto' ]; then
  echo "::notice::template-strategy 'auto' is deprecated and now leases exactly like 'none': simslim keeps a device's disable overrides on the host keyed by its UDID, so a clone of a slim template comes up stock, and slimming a created device before its first boot already costs one boot. No template is cloned or left behind."
fi

device_type_id=$(
  xcrun simctl list devicetypes -j \
    | jq -r --arg name "$DEVICE_TYPE" '[.devicetypes[] | select(.name == $name) | .identifier] | first // empty'
)
if [ -z "$device_type_id" ]; then
  echo "::error::device-type '$DEVICE_TYPE' has no exact match among the installed simulator device types. Installed device types:"
  xcrun simctl list devicetypes
  exit 1
fi

if [ "$RUNTIME" = 'latest' ]; then
  runtime_id=$(
    xcrun simctl list runtimes -j \
      | jq -r '[.runtimes[] | select(.isAvailable and (.identifier | contains("iOS")))] | sort_by(.version | split(".") | map(tonumber)) | last.identifier // empty'
  )
else
  runtime_id=$(
    xcrun simctl list runtimes -j \
      | jq -r --arg id "$RUNTIME" '[.runtimes[] | select(.isAvailable and .identifier == $id) | .identifier] | first // empty'
  )
fi
if [ -z "$runtime_id" ] || [ "$runtime_id" = 'null' ]; then
  echo "::error::No available iOS runtime matching '$RUNTIME' on this runner. Available runtimes:"
  xcrun simctl list runtimes
  exit 1
fi

template_used=''
device_name="${NAME_PREFIX}-${GITHUB_RUN_ID:-0}-${GITHUB_RUN_ATTEMPT:-0}-${RANDOM}"
if [ -n "$TEMPLATE_DEVICE" ]; then
  template_udid=$(
    xcrun simctl list devices -j \
      | jq -r --arg name "$TEMPLATE_DEVICE" --arg deviceType "$device_type_id" --arg runtime "$runtime_id" \
        '[.devices | to_entries[] | select(.key == $runtime) | .value[] | select(.name == $name and .isAvailable == true and .deviceTypeIdentifier == $deviceType and .state == "Shutdown") | .udid] | first // empty'
  )
  if [ -z "$template_udid" ]; then
    echo "::error::No shut-down device named '$TEMPLATE_DEVICE' of type '$device_type_id' on runtime '$runtime_id'. A clone of anything else would run the tests on a device the lease does not describe. Devices with that name:"
    xcrun simctl list devices -j \
      | jq -r --arg name "$TEMPLATE_DEVICE" '.devices | to_entries[] | .key as $runtime | .value[] | select(.name == $name) | "  \(.udid)  runtime=\($runtime)  type=\(.deviceTypeIdentifier)  state=\(.state)  available=\(.isAvailable)"'
    exit 1
  fi
  echo "Cloning template device '$TEMPLATE_DEVICE' ($template_udid) into '$device_name'"
  udid=$(xcrun simctl clone "$template_udid" "$device_name")
  template_used="$TEMPLATE_DEVICE"
else
  udid=$(xcrun simctl create "$device_name" "$device_type_id" "$runtime_id")
fi
if ! grep -qE '^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$' <<EOF; then
$udid
EOF
  echo "::error::The leased device for '$device_name' has no UDID; simctl create/clone did not produce one."
  exit 1
fi

lease_file="$LEASE_FILE_INPUT"
if [ -z "$lease_file" ]; then
  lease_file="${RUNNER_TEMP}/simulator-lease-${udid}.json"
fi
lease_created=0
set -o noclobber
if ! {
  mkdir -p "$(dirname "$lease_file")" \
    && jq -n \
      --arg udid "$udid" \
      --arg name "$device_name" \
      --arg deviceType "$device_type_id" \
      --arg runtime "$runtime_id" \
      --arg createdAt "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
      '{udid: $udid, name: $name, deviceType: $deviceType, runtime: $runtime, createdAt: $createdAt}' \
      > "$lease_file" \
    && lease_created=1 \
    && {
      echo "udid=$udid"
      echo "name=$device_name"
      echo "lease-file=$lease_file"
    } >> "$GITHUB_OUTPUT"
}; then
  set +o noclobber
  echo "::error::Could not record the lease for simulator '$udid' at '$lease_file'; deleting the device now rather than leaking one no release call can find. If the file already exists, another job on this runner owns that lease path - give this job a distinct lease-file."
  xcrun simctl delete "$udid" 2>/dev/null || true
  if [ "$lease_created" -eq 1 ]; then
    rm -f "$lease_file"
  fi
  exit 1
fi
set +o noclobber
echo "template=$template_used" >> "$GITHUB_OUTPUT"

echo "Leased simulator $device_name ($udid) on $runtime_id"
if [ -n "$SLIM_PROFILE" ] && [ "$SLIM_REPAIR" = 'true' ]; then
  echo 'booted=false' >> "$GITHUB_OUTPUT"
  echo "Leaving '$udid' shut down: the slim step applies '$SLIM_PROFILE' before its first boot and boots it once, already slim."
  exit 0
fi
echo 'booted=true' >> "$GITHUB_OUTPUT"
xcrun simctl boot "$udid" || true
if perl -e 'alarm shift; exec @ARGV' "$BOOT_TIMEOUT_SECONDS" xcrun simctl bootstatus "$udid" -b; then
  echo "Simulator $udid reported booted."
else
  bootstatus_exit=$?
  if [ "$bootstatus_exit" -eq 142 ]; then
    echo "::error::xcrun simctl bootstatus timed out after ${BOOT_TIMEOUT_SECONDS}s waiting for simulator '$udid' to report booted; treating it as wedged."
  else
    echo "::error::xcrun simctl bootstatus failed for simulator '$udid' (exit $bootstatus_exit)."
  fi
  exit 1
fi
