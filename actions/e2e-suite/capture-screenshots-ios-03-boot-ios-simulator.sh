#!/usr/bin/env bash
set -euo pipefail
command -v jq >/dev/null 2>&1 || { echo "::error::'jq' is required to resolve simulator-device from 'xcrun simctl list -j devices available' but is not on PATH; install it on every host in the macOS pool (see docs/self-hosted-runners.md)."; exit 1; }
devices_json=$(xcrun simctl list -j devices available)
if ! jq -e 'type == "object" and ((.devices | type) == "object")' >/dev/null 2>&1 <<< "$devices_json"; then
  echo "::error::'xcrun simctl list -j devices available' did not return a JSON object with a 'devices' map, so simulator-device '$SIMULATOR_DEVICE' cannot be resolved."
  exit 1
fi
if ! candidates=$(jq -r --arg name "$SIMULATOR_DEVICE" '
    [ .devices
      | to_entries[]
      | (.key | sub("^com\\.apple\\.CoreSimulator\\.SimRuntime\\."; "")) as $runtime
      | .value[]
      | select(.name == $name)
      | {
          runtime: $runtime,
          udid: (.udid // ""),
          version: (($runtime | capture("(?<v>[0-9]+(?:-[0-9]+)*)$") | .v | split("-") | map(tonumber)) // [])
        }
    ]
    | sort_by(.version)
    | reverse
    | .[]
    | [.runtime, .udid, (.version | join("."))]
    | @tsv
' <<< "$devices_json"); then
  echo "::error::Could not parse 'xcrun simctl list -j devices available' while resolving simulator-device '$SIMULATOR_DEVICE'."
  exit 1
fi
candidate_runtimes=()
candidate_udids=()
candidate_versions=()
candidate_descriptions=()
while IFS="$(printf '\t')" read -r runtime udid version; do
  [ -n "$runtime" ] || continue
  if [ -z "$udid" ]; then
    echo "::error::'xcrun simctl list -j devices available' reported a simulator named '$SIMULATOR_DEVICE' under runtime '$runtime' with no udid."
    exit 1
  fi
  candidate_runtimes+=("$runtime")
  candidate_udids+=("$udid")
  candidate_versions+=("$version")
  candidate_descriptions+=("'$SIMULATOR_DEVICE' udid=$udid runtime=$runtime")
done <<< "$candidates"
if [ "${#candidate_udids[@]}" -eq 0 ]; then
  echo "::error::simulator-device '$SIMULATOR_DEVICE' has no exact match among available simulators. Available devices:"
  xcrun simctl list devices available
  exit 1
fi
if [ "${#candidate_udids[@]}" -gt 1 ]; then
  duplicated_runtimes=$(printf '%s\n' "${candidate_runtimes[@]}" | sort | uniq -d | tr '\n' ' ')
  if [ -n "${duplicated_runtimes% }" ]; then
    echo "::error::simulator-device '$SIMULATOR_DEVICE' matches more than one available simulator under the same runtime (${duplicated_runtimes% }), which breaks capture-screenshots-ios's deterministic-device guarantee - no runtime ordering can break that tie and whichever one booted would depend on listing order. Matching simulators:"
    printf '%s\n' "${candidate_descriptions[@]}"
    echo "::error::Delete the duplicate simulator(s) on this runner pool so at most one simulator per runtime is named '$SIMULATOR_DEVICE'."
    exit 1
  fi
  for candidate_version in "${candidate_versions[@]}"; do
    if [ -z "$candidate_version" ]; then
      echo "::error::simulator-device '$SIMULATOR_DEVICE' matches ${#candidate_udids[@]} available simulators, at least one under a runtime identifier carrying no parseable version, so the newest-runtime tie-break cannot order them. Matching simulators:"
      printf '%s\n' "${candidate_descriptions[@]}"
      exit 1
    fi
  done
  newest_version_count=0
  for candidate_version in "${candidate_versions[@]}"; do
    if [ "$candidate_version" = "${candidate_versions[0]}" ]; then
      newest_version_count=$((newest_version_count + 1))
    fi
  done
  if [ "$newest_version_count" -gt 1 ]; then
    echo "::error::simulator-device '$SIMULATOR_DEVICE' matches $newest_version_count available simulators under distinct runtimes that resolve to the same version, so the newest-runtime tie-break cannot order them. Matching simulators:"
    printf '%s\n' "${candidate_descriptions[@]}"
    exit 1
  fi
  candidate_summary=$(printf '%s; ' "${candidate_descriptions[@]}")
  echo "::notice::simulator-device '$SIMULATOR_DEVICE' matches ${#candidate_udids[@]} available simulators (${candidate_summary%; }); booting udid=${candidate_udids[0]} because runtime ${candidate_runtimes[0]} is the newest runtime version among them."
fi
device_udid="${candidate_udids[0]}"
device_runtime="${candidate_runtimes[0]}"
command -v perl >/dev/null 2>&1 || { echo "::error::'perl' is required to bound 'xcrun simctl bootstatus' with a timeout but is not on PATH (macOS ships it by default; something removed it from this runner)."; exit 1; }
echo "Booting simulator: '$SIMULATOR_DEVICE' udid=$device_udid runtime=$device_runtime"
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
