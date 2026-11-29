#!/usr/bin/env bash
set -euo pipefail
command -v jq >/dev/null 2>&1 || { echo "::error::'jq' is required to read the lease file but is not on PATH."; exit 1; }
leases=()
if [ -n "$LEASE_FILE_INPUT" ]; then
  if [ ! -f "$LEASE_FILE_INPUT" ]; then
    echo "::warning::No lease file at '$LEASE_FILE_INPUT'; the acquire call never completed, so there is nothing to release."
    exit 0
  fi
  leases+=("$LEASE_FILE_INPUT")
else
  while IFS= read -r candidate; do
    leases+=("$candidate")
  done < <(find "$RUNNER_TEMP" -maxdepth 1 -type f -name 'simulator-lease-*.json' | LC_ALL=C sort)
  if [ "${#leases[@]}" -eq 0 ]; then
    echo "::warning::No simulator lease files under '$RUNNER_TEMP'; the acquire call never completed, so there is nothing to release."
    exit 0
  fi
fi
failures=0
for lease in "${leases[@]}"; do
  udid=$(jq -r '.udid // empty' "$lease")
  if [ -z "$udid" ]; then
    echo "::error::Lease file '$lease' carries no udid; refusing to guess which simulator to delete."
    failures=$((failures + 1))
    continue
  fi
  device_name=$(
    xcrun simctl list devices -j \
      | jq -r --arg udid "$udid" '[.devices[][] | select(.udid == $udid) | .name] | first // empty'
  ) || device_name=''
  [ -n "$device_name" ] || device_name=$(jq -r '.name // empty' "$lease")
  case "$device_name" in
    mobile-ci-template-*)
      echo "::error::Simulator '$udid' is the host template '$device_name'; templates are provisioning state shared by every later job and are never deleted by 'mode: release'."
      failures=$((failures + 1))
      continue
      ;;
  esac
  echo "Releasing simulator $udid (lease $lease)"
  xcrun simctl shutdown "$udid" 2>/dev/null || true
  if ! xcrun simctl delete "$udid"; then
    echo "::error::'xcrun simctl delete $udid' failed; the leased simulator is still on this runner."
    failures=$((failures + 1))
    continue
  fi
  rm -f "$lease"
done
if [ "$failures" -gt 0 ]; then
  echo "::error::${failures} simulator lease(s) could not be released."
  exit 1
fi
