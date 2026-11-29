#!/usr/bin/env bash
set -euo pipefail
fail() {
  echo "::error::$1"
  exit 1
}
case "$MODE" in
  start) ;;
  stop) exit 0 ;;
  *) fail "android-emulator mode '$MODE' is not 'start' or 'stop'." ;;
esac
matches() {
  [[ "$1" =~ ^($2)$ ]]
}
matches "$API_LEVEL" '[A-Za-z0-9._-]+' || fail "api-level '$API_LEVEL' must match ^[A-Za-z0-9._-]+\$; it becomes part of the sdkmanager package name."
matches "$TARGET" '[A-Za-z0-9._-]+' || fail "target '$TARGET' must match ^[A-Za-z0-9._-]+\$; it becomes part of the sdkmanager package name."
matches "$ARCH" '[A-Za-z0-9._-]+' || fail "arch '$ARCH' must match ^[A-Za-z0-9._-]+\$; it becomes part of the sdkmanager package name."
[ -z "$PROFILE" ] || matches "$PROFILE" '[A-Za-z0-9 ._-]+' || fail "profile '$PROFILE' must match ^[A-Za-z0-9 ._-]+\$."
matches "$AVD_NAME" '[A-Za-z0-9._-]+' || fail "avd-name '$AVD_NAME' must match ^[A-Za-z0-9._-]+\$."
if ! matches "$PORT" '[1-9][0-9]*' || [ "$PORT" -lt 5554 ] || [ "$PORT" -gt 5682 ] || [ $((PORT % 2)) -ne 0 ]; then
  fail "port '$PORT' must be an even number from 5554 to 5682, the emulator's console port range."
fi
[ -z "$RAM_SIZE" ] || matches "$RAM_SIZE" '[0-9]+[MG]?' || fail "ram-size '$RAM_SIZE' must be a number of MB, optionally suffixed M or G."
[ -z "$HEAP_SIZE" ] || matches "$HEAP_SIZE" '[0-9]+[MG]?' || fail "heap-size '$HEAP_SIZE' must be a number of MB, optionally suffixed M or G."
[ -z "$CORES" ] || matches "$CORES" '[0-9]+' || fail "cores '$CORES' must be a whole number."
case "$WIPE_DATA" in
  true | false) ;;
  *) fail "wipe-data '$WIPE_DATA' must be 'true' or 'false'." ;;
esac
if ! matches "$BOOT_TIMEOUT_SECONDS" '[0-9]+' || [ "$BOOT_TIMEOUT_SECONDS" -eq 0 ]; then
  fail "boot-timeout-seconds '$BOOT_TIMEOUT_SECONDS' must be a positive whole number."
fi
command -v timeout >/dev/null 2>&1 || fail "'timeout' (GNU coreutils) is required to bound the adb calls during boot and teardown but is not on PATH."
