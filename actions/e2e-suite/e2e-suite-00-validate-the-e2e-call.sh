#!/usr/bin/env bash
set -euo pipefail
case "$PLATFORM" in
  ios) farm_abi=arm64 devices=simulators abis_input=ios-simulator-archs local_driver=local driver_input=ios-driver ;;
  android) farm_abi=arm64-v8a devices=emulators abis_input=android-abis local_driver=avd driver_input=android-driver ;;
  *)
    echo "::error::e2e-suite platform must be 'ios' or 'android'; got '$PLATFORM'."
    exit 1
    ;;
esac
case "$TEST_FRAMEWORK" in
  maestro) exit 0 ;;
  e2e | both) ;;
  *)
    echo "::error::test-framework must be 'maestro', 'e2e' or 'both'; got '$TEST_FRAMEWORK'."
    exit 1
    ;;
esac
fail=0
if [ -z "$E2E_DIR" ]; then
  echo "::error::test-framework '$TEST_FRAMEWORK' needs e2e-dir: the directory of the e2e project."
  fail=1
fi
case "$SIMLOCK_URL" in
  http://* | https://*) ;;
  *)
    echo "::error::test-framework '$TEST_FRAMEWORK' needs simlock-url, an http(s) URL of the simlock gateway or worker; got '$SIMLOCK_URL'."
    fail=1
    ;;
esac
if [ "$HAS_SIMLOCK_TOKEN" != true ]; then
  echo "::error::test-framework '$TEST_FRAMEWORK' needs the simlock-token secret: pass it by name from the calling workflow."
  fail=1
fi
for pair in "e2e-workers=$E2E_WORKERS" "e2e-retries=$E2E_RETRIES"; do
  case "${pair#*=}" in
    '' | *[!0-9]*)
      echo "::error::${pair%%=*} must be a whole number; got '${pair#*=}'."
      fail=1
      ;;
  esac
done
case "$E2E_WORKERS" in
  '' | *[!0-9]*) ;;
  *)
    if [ "$((10#$E2E_WORKERS))" -lt 1 ]; then
      echo "::error::e2e-workers must be at least 1; got '$E2E_WORKERS'."
      fail=1
    fi
    ;;
esac
case ",$ABIS," in
  ,, | *",$farm_abi,"*) ;;
  *)
    echo "::error::test-framework '$TEST_FRAMEWORK' runs the app on the farm's $farm_abi $devices; $abis_input '$ABIS' builds no $farm_abi."
    fail=1
    ;;
esac
if [ "$TEST_FRAMEWORK" = e2e ] && [ "$DRIVER" != "$local_driver" ]; then
  echo "::error::test-framework 'e2e' brings its own devices; $driver_input '$DRIVER' applies only to the Maestro suite."
  fail=1
fi
exit "$fail"
