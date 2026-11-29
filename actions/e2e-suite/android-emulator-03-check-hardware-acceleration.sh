#!/usr/bin/env bash
set -euo pipefail
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
emulator_bin="$sdk/emulator/emulator"
if [ -z "$sdk" ] || [ ! -x "$emulator_bin" ]; then
  echo "::error::No Android emulator binary at '$emulator_bin'; the SDK setup step did not install the emulator package."
  exit 1
fi
status=0
report="$("$emulator_bin" -accel-check 2>&1)" || status=$?
accel_status="$(printf '%s\n' "$report" | awk 'state == 1 { print; exit } /^accel:$/ { state = 1 }' | tr -d '[:space:]')"
detail="$(printf '%s\n' "$report" | awk 'state == 2 && $0 == "accel" { exit } state == 2 { print } state == 1 { state = 2 } state == 0 && /^accel:$/ { state = 1 }')"
if [ "$status" -ne 0 ] || [ "$accel_status" != 0 ]; then
  printf '%s\n' "$report"
  echo "::error::emulator -accel-check reports no usable hardware acceleration (exit $status, status '${accel_status:-missing}'): ${detail:-no detail}. Refusing to boot the emulator under software emulation, which boots far too slowly for a CI budget and then fails as an unrelated timeout. Give the runner read/write access to /dev/kvm (x86_64 Linux) or move the job to a pool that has it."
  exit 1
fi
echo "Hardware acceleration: $detail"
{
  echo '### Android emulator'
  echo
  echo "Hardware acceleration: $detail"
  echo
} >> "$GITHUB_STEP_SUMMARY"
