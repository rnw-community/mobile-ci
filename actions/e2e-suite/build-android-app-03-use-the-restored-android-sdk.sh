#!/usr/bin/env bash
set -euo pipefail
sdkmanager=''
for candidate in "$SDK_ROOT"/cmdline-tools/*/bin/sdkmanager; do
  if [ -x "$candidate" ]; then
    sdkmanager="$candidate"
    break
  fi
done
if [ -z "$sdkmanager" ] || [ ! -x "$SDK_ROOT/platform-tools/adb" ]; then
  echo "::warning::The Android SDK restored into $SDK_ROOT has no sdkmanager or adb, so it is installed through android-actions/setup-android instead."
  echo 'ready=false' >> "$GITHUB_OUTPUT"
  exit 0
fi
{
  echo "ANDROID_HOME=$SDK_ROOT"
  echo "ANDROID_SDK_ROOT=$SDK_ROOT"
} >> "$GITHUB_ENV"
{
  dirname "$sdkmanager"
  echo "$SDK_ROOT/platform-tools"
} >> "$GITHUB_PATH"
echo 'ready=true' >> "$GITHUB_OUTPUT"
echo "Using the Android SDK restored from the cache into $SDK_ROOT; sdkmanager is not run and nothing is downloaded."
