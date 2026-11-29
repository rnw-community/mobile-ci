#!/usr/bin/env bash
set -euo pipefail
if [ "${RUNNER_ENVIRONMENT:-}" != 'self-hosted' ]; then
  echo 'ready=false' >> "$GITHUB_OUTPUT"
  exit 0
fi
sdkmanager=''
for candidate in "$SDK_ROOT"/cmdline-tools/*/bin/sdkmanager; do
  if [ -x "$candidate" ]; then
    sdkmanager="$candidate"
    break
  fi
done
if [ -z "$sdkmanager" ] || [ ! -f "$SDK_ROOT/licenses/android-sdk-license" ] || [ ! -w "$SDK_ROOT" ]; then
  echo 'ready=false' >> "$GITHUB_OUTPUT"
  exit 0
fi
if [ -z "${REQUIRED_PACKAGES//[[:space:]]/}" ]; then
  pins=''
  dir="$APP_DIR"
  while :; do
    if [ -f "$dir/node_modules/react-native/gradle/libs.versions.toml" ]; then
      pins="$dir/node_modules/react-native/gradle/libs.versions.toml"
      break
    fi
    case "$dir" in
      .|/) break ;;
    esac
    dir="$(dirname "$dir")"
  done
  pin() {
    sed -n "/^$1[[:space:]]*=/{s/^[^=]*=[[:space:]]*\"\([^\"]*\)\".*/\1/p;q;}" "$pins"
  }
  if [ -n "$pins" ]; then
    build_tools="$(pin buildTools)"
    compile_sdk="$(pin compileSdk)"
    ndk_version="$(pin ndkVersion)"
  fi
  if [ -z "$pins" ] || [ -z "$build_tools" ] || [ -z "$compile_sdk" ] || [ -z "$ndk_version" ]; then
    echo "The Android SDK packages this build needs cannot be read from react-native's libs.versions.toml, so the cached SDK is used instead."
    echo 'ready=false' >> "$GITHUB_OUTPUT"
    exit 0
  fi
  REQUIRED_PACKAGES="build-tools;$build_tools platforms;android-$compile_sdk ndk;$ndk_version"
fi
read -r -a required <<< "$REQUIRED_PACKAGES"
for package in ${required[@]+"${required[@]}"}; do
  if [ ! -d "$SDK_ROOT/${package//;//}" ]; then
    echo "The image's Android SDK at $SDK_ROOT lacks $package, so the cached SDK is used instead."
    echo 'ready=false' >> "$GITHUB_OUTPUT"
    exit 0
  fi
done
{
  echo "ANDROID_HOME=$SDK_ROOT"
  echo "ANDROID_SDK_ROOT=$SDK_ROOT"
} >> "$GITHUB_ENV"
dirname "$sdkmanager" >> "$GITHUB_PATH"
if [ -x "$SDK_ROOT/platform-tools/adb" ]; then
  echo "$SDK_ROOT/platform-tools" >> "$GITHUB_PATH"
fi
echo 'ready=true' >> "$GITHUB_OUTPUT"
echo "Using the Android SDK baked into the image at $SDK_ROOT; no SDK cache is restored or saved."
