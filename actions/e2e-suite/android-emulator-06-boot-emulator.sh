#!/usr/bin/env bash
set -euo pipefail
fail() {
  echo "::error::$1"
  exit 1
}
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
emulator_bin="$sdk/emulator/emulator"
[ -x "$emulator_bin" ] || fail "No Android emulator binary at '$emulator_bin'."
for tool in avdmanager adb; do
  command -v "$tool" >/dev/null 2>&1 || fail "'$tool' is not on PATH; the SDK setup step should have added cmdline-tools and platform-tools."
done

avd_home="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
mkdir -p "$avd_home"
export ANDROID_AVD_HOME="$avd_home"
echo "ANDROID_AVD_HOME=$avd_home" >> "$GITHUB_ENV"
config="$avd_home/$AVD_NAME.avd/config.ini"
package="system-images;android-$API_LEVEL;$TARGET;$ARCH"
sysdir="system-images/android-$API_LEVEL/$TARGET/$ARCH"

current_sysdir=''
if [ -f "$config" ]; then
  current_sysdir="$(sed -n 's/^image\.sysdir\.1[[:space:]]*=[[:space:]]*//p' "$config" | tail -n 1)"
  current_sysdir="${current_sysdir%/}"
fi
if [ "$current_sysdir" != "$sysdir" ]; then
  echo "Creating AVD '$AVD_NAME' for $package${current_sysdir:+ (replacing one built for $current_sysdir)}."
  create_args=(create avd --force -n "$AVD_NAME" --abi "$TARGET/$ARCH" --package "$package")
  [ -z "$PROFILE" ] || create_args+=(--device "$PROFILE")
  echo no | avdmanager "${create_args[@]}"
  [ -f "$config" ] || fail "avdmanager did not create '$config'."
else
  echo "Reusing AVD '$AVD_NAME' for $package."
fi

set_config() {
  local key="$1" value="$2"
  [ -n "$value" ] || return 0
  grep -v "^${key}[[:space:]]*=" "$config" > "$config.tmp" || true
  printf '%s=%s\n' "$key" "$value" >> "$config.tmp"
  mv "$config.tmp" "$config"
}
set_config hw.ramSize "$RAM_SIZE"
set_config hw.heapSize "$HEAP_SIZE"
set_config hw.cpu.ncore "$CORES"

serial="emulator-$PORT"
if timeout 30 adb devices | awk -v serial="$serial" 'NR > 1 && $1 == serial { found = 1 } END { exit !found }'; then
  fail "$serial is already attached to adb on this runner, so another emulator owns console port $PORT. Pass a different port, or move the job to a runner that does not share its adb server."
fi

read -r -a options <<< "$EMULATOR_OPTIONS"
[ "$WIPE_DATA" = true ] && options+=(-wipe-data)
log="$RUNNER_TEMP/mobile-ci-emulator-$PORT.log"
record="$RUNNER_TEMP/mobile-ci-emulator"
echo "Starting $emulator_bin -port $PORT -avd $AVD_NAME ${options[*]}"
nohup "$emulator_bin" -port "$PORT" -avd "$AVD_NAME" "${options[@]}" < /dev/null > "$log" 2>&1 &
emulator_pid=$!
printf '%s\t%s\n' "$serial" "$emulator_pid" > "$record"

show_log() {
  echo "Last emulator output ($log):"
  tail -n 50 "$log" || true
}

deadline=$((SECONDS + BOOT_TIMEOUT_SECONDS))
while :; do
  if ! kill -0 "$emulator_pid" 2>/dev/null; then
    status=0
    wait "$emulator_pid" || status=$?
    show_log
    fail "The emulator exited with status $status before $serial reported sys.boot_completed."
  fi
  booted="$(timeout 10 adb -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '[:space:]' || true)"
  [ "$booted" = 1 ] && break
  if [ "$SECONDS" -ge "$deadline" ]; then
    show_log
    fail "$serial did not report sys.boot_completed within $BOOT_TIMEOUT_SECONDS seconds."
  fi
  sleep 2
done
echo "$serial booted in ${SECONDS}s."
emulator_revision="$(sed -n 's/^Pkg\.Revision=//p' "$sdk/emulator/source.properties" 2>/dev/null | head -n 1 || true)"
image_revision="$(sed -n 's/^Pkg\.Revision=//p' "$sdk/$sysdir/source.properties" 2>/dev/null | head -n 1 || true)"
echo "Emulator ${emulator_revision:-revision unknown}, system image $package ${image_revision:-revision unknown}."

timeout 30 adb -s "$serial" shell input keyevent 82 || true
for setting in 'global window_animation_scale 0.0' 'global transition_animation_scale 0.0' 'global animator_duration_scale 0.0' 'secure spell_checker_enabled 0'; do
  read -r namespace key value <<< "$setting"
  timeout 30 adb -s "$serial" shell settings put "$namespace" "$key" "$value"
done

echo "android-serial=$serial" >> "$GITHUB_OUTPUT"
{
  echo "Booted \`$serial\` from AVD \`$AVD_NAME\` ($package) in ${SECONDS}s."
} >> "$GITHUB_STEP_SUMMARY"
