#!/usr/bin/env bash
emulator_record="${RUNNER_TEMP:-}/mobile-ci-emulator"
if [ -n "${RUNNER_TEMP:-}" ] && [ -f "$emulator_record" ]; then
  IFS=$'\t' read -r serial _ < "$emulator_record" || true
  if [ -n "${serial:-}" ]; then
    timeout 30 adb -s "$serial" emu kill || true
  fi
  rm -f "$emulator_record"
fi
grace_seconds="${EMULATOR_EXIT_GRACE_SECONDS:-15}"
own_tracking_id="${RUNNER_TRACKING_ID:-}"

started_by_this_job() {
  local environ="/proc/$1/environ" var value
  [ -r "$environ" ] || return 1
  if [ -n "$own_tracking_id" ]; then
    grep -qzFx -- "RUNNER_TRACKING_ID=$own_tracking_id" "$environ" 2>/dev/null
    return
  fi
  for var in GITHUB_RUN_ID GITHUB_RUN_ATTEMPT GITHUB_JOB RUNNER_NAME; do
    value="${!var:-}"
    [ -n "$value" ] || return 1
    grep -qzFx -- "$var=$value" "$environ" 2>/dev/null || return 1
  done
  return 0
}

list_own_processes() {
  local kind="$1" proc pid argv0
  for proc in /proc/[0-9]*; do
    pid="${proc#/proc/}"
    [ "$pid" = "$$" ] && continue
    argv0=''
    IFS= read -r -d '' argv0 2>/dev/null < "$proc/cmdline" || true
    [ -n "$argv0" ] || continue
    case "$kind:${argv0##*/}" in
      emulator:emulator | emulator:emulator64-* | emulator:emulator-headless | emulator:qemu-system-* | emulator:netsimd | emulator:crashpad_handler) ;;
      adb-server:adb) grep -qzFx -- fork-server "$proc/cmdline" 2>/dev/null || continue ;;
      *) continue ;;
    esac
    started_by_this_job "$pid" && printf '%s %s\n' "$pid" "$argv0"
  done
  return 0
}

stop_own_processes() {
  local kind="$1" deadline=$((SECONDS + grace_seconds)) survivors pid argv0
  survivors="$(list_own_processes "$kind")"
  while [ -n "$survivors" ] && [ "$SECONDS" -lt "$deadline" ]; do
    sleep 1
    survivors="$(list_own_processes "$kind")"
  done
  [ -n "$survivors" ] || return 0
  while read -r pid argv0; do
    if kill -KILL "$pid" 2>/dev/null; then
      echo "::warning::Killed leftover $kind process $pid ($argv0) still running ${grace_seconds}s after shutdown."
    fi
  done <<< "$survivors"
}

stop_own_processes emulator
if [ -n "$(list_own_processes adb-server)" ]; then
  timeout 10 adb kill-server || true
  stop_own_processes adb-server
fi

record="${RUNNER_TEMP:-}/mobile-ci-emulator-slot"
if [ -n "${RUNNER_TEMP:-}" ] && [ -f "$record" ]; then
  IFS=$'\t' read -r holder_pgid slot < "$record" || true
  if [ -n "${holder_pgid:-}" ] && grep -qzFx -- "$slot" "/proc/$holder_pgid/cmdline" 2>/dev/null; then
    kill -TERM -- "-$holder_pgid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      grep -qzFx -- "$slot" "/proc/$holder_pgid/cmdline" 2>/dev/null || break
      sleep 0.5
    done
    kill -KILL -- "-$holder_pgid" 2>/dev/null || true
    echo "Released emulator slot $(basename "$slot")."
  else
    echo "Emulator slot $(basename "${slot:-unknown}") holder is already gone; the kernel released its lock."
  fi
  rm -f "$record"
fi
