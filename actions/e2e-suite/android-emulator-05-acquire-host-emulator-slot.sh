#!/usr/bin/env bash
set -euo pipefail
if [ -z "$EMULATOR_SLOTS_DIR" ]; then
  echo 'slot=' >> "$GITHUB_OUTPUT"
  exit 0
fi

fail() {
  echo "::error::$1"
  exit 1
}

case "$EMULATOR_SLOT_TIMEOUT_MINUTES" in
  '' | *[!0-9]*) fail "emulator-slot-timeout-minutes '$EMULATOR_SLOT_TIMEOUT_MINUTES' must be a non-negative integer." ;;
esac
for tool in flock setsid; do
  command -v "$tool" >/dev/null 2>&1 || fail "'$tool' (util-linux) is required to hold a host emulator slot but is not on PATH, and emulator-slots-dir is set."
done
[ -d "$EMULATOR_SLOTS_DIR" ] || fail "emulator-slots-dir '$EMULATOR_SLOTS_DIR' is not a directory on this runner. The fleet must create it on a local filesystem and bind-mount it read-write into every runner container on the host before a job may set it."
slots=()
for slot in "$EMULATOR_SLOTS_DIR"/slot-*; do
  [ -f "$slot" ] && slots+=("$slot")
done
[ "${#slots[@]}" -gt 0 ] || fail "emulator-slots-dir '$EMULATOR_SLOTS_DIR' holds no slot-* files. The fleet pre-creates one file per emulator the host may run at once; without them no slot can ever be taken."
for slot in "${slots[@]}"; do
  [ -w "$slot" ] || fail "Slot file '$slot' is not writable by this runner; the slot directory must be bind-mounted read-write."
done

record="$RUNNER_TEMP/mobile-ci-emulator-slot"
hold_seconds=21600

process_running() {
  local state
  state="$(cut -d' ' -f3 "/proc/$1/stat" 2>/dev/null)" || return 1
  [ -n "$state" ] && [ "$state" != Z ]
}

try_slot() {
  local slot="$1" ready holder status
  ready="$RUNNER_TEMP/mobile-ci-emulator-slot-ready.$$"
  rm -f "$ready" "$ready.tmp"
  # shellcheck disable=SC2016 # expanded by the holder's own sh.
  setsid -w flock -n -o -x -E 75 "$slot" sh -c 'read -r _ _ _ _ pgid _ < "/proc/$$/stat"; printf "%s\n" "$pgid" > "$1.tmp" && mv "$1.tmp" "$1"; exec sleep "$2"' sh "$ready" "$hold_seconds" < /dev/null > /dev/null 2>&1 &
  holder=$!
  while [ ! -s "$ready" ] && process_running "$holder"; do
    sleep 0.1
  done
  if [ -s "$ready" ]; then
    printf '%s\t%s\n' "$(cat "$ready")" "$slot" > "$record"
    rm -f "$ready"
    return 0
  fi
  status=0
  wait "$holder" || status=$?
  rm -f "$ready" "$ready.tmp"
  [ "$status" -eq 75 ] && return 1
  fail "flock on slot file '$slot' failed with exit status $status rather than reporting it busy."
}

deadline=$((SECONDS + EMULATOR_SLOT_TIMEOUT_MINUTES * 60))
next_log=0
acquired=''
while :; do
  busy=''
  for slot in "${slots[@]}"; do
    if try_slot "$slot"; then
      acquired="$slot"
      break
    fi
    busy="$busy $(basename "$slot")"
  done
  [ -n "$acquired" ] && break
  if [ "$SECONDS" -ge "$deadline" ]; then
    fail "No emulator slot in '$EMULATOR_SLOTS_DIR' freed up within $EMULATOR_SLOT_TIMEOUT_MINUTES minute(s); busy:$busy. The host is running as many emulators as the fleet allows; raise emulator-slot-timeout-minutes or add capacity."
  fi
  if [ "$SECONDS" -ge "$next_log" ]; then
    echo "All ${#slots[@]} emulator slot(s) in '$EMULATOR_SLOTS_DIR' are busy:$busy; waiting up to $EMULATOR_SLOT_TIMEOUT_MINUTES minute(s) in total."
    next_log=$((SECONDS + 60))
  fi
  sleep 5
done

slot_name="$(basename "$acquired")"
echo "Holding emulator slot $slot_name of ${#slots[@]} in '$EMULATOR_SLOTS_DIR' (holder process group $(cut -f1 "$record"))."
echo "slot=$slot_name" >> "$GITHUB_OUTPUT"
{
  echo
  echo "Emulator slot: \`$slot_name\` of ${#slots[@]} in \`$EMULATOR_SLOTS_DIR\`"
} >> "$GITHUB_STEP_SUMMARY"
