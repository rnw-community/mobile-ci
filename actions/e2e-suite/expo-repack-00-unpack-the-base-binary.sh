#!/usr/bin/env bash
set -euo pipefail
case "$PLATFORM" in
  ios|android) ;;
  *)
    echo "::error::Unsupported platform '$PLATFORM'; expected 'ios' or 'android'."
    exit 1
    ;;
esac
case "$BASE_PATH" in
  /*) ;;
  *) BASE_PATH="$PWD/$BASE_PATH" ;;
esac
if [ ! -f "$BASE_PATH" ]; then
  echo "::error::No base binary at '$BASE_PATH'."
  exit 1
fi

work="$RUNNER_TEMP/expo-repack"
rm -rf "$work"
mkdir -p "$work/base" "$work/out" "$work/scratch"

if [ "$PLATFORM" = ios ]; then
  tar -xzf "$BASE_PATH" -C "$work/base"
  source_app=$(find "$work/base" -maxdepth 2 -name '*.app' -type d | LC_ALL=C sort | head -1)
  if [ -z "$source_app" ]; then
    echo "::error::'$BASE_PATH' holds no .app directory, so it is not an iOS simulator base binary."
    exit 1
  fi
  if [ ! -f "$source_app/main.jsbundle" ]; then
    echo "::error::The base .app has no embedded main.jsbundle, so it is a Debug build that loads JavaScript from a dev server. Repacking it would produce a binary whose JavaScript nobody controls; rebuild the base in Release."
    exit 1
  fi
else
  source_app="$BASE_PATH"
  if ! unzip -Z1 "$source_app" | grep -Fx 'assets/index.android.bundle' > /dev/null; then
    echo "::error::The base APK has no embedded assets/index.android.bundle, so it is a Debug build that loads JavaScript from a dev server. Repacking it would produce a binary whose JavaScript nobody controls; rebuild the base in Release."
    exit 1
  fi
fi

build_tools_dir="$ANDROID_BUILD_TOOLS_DIR"
case "$build_tools_dir" in
  ''|/*) ;;
  *) build_tools_dir="$PWD/$build_tools_dir" ;;
esac
sdk_root="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
if [ "$PLATFORM" = android ] && [ -z "$build_tools_dir" ] && [ -n "$sdk_root" ]; then
  if [ -n "$ANDROID_BUILD_TOOLS_VERSION" ]; then
    build_tools_dir="$sdk_root/build-tools/$ANDROID_BUILD_TOOLS_VERSION"
    for tool in apksigner zipalign; do
      if [ ! -x "$build_tools_dir/$tool" ]; then
        echo "::error::android-build-tools-version is '$ANDROID_BUILD_TOOLS_VERSION', but '$build_tools_dir/$tool' is not an installed tool. The repack signs and aligns the APK with the build-tools under the SDK at '$sdk_root'; install build-tools;$ANDROID_BUILD_TOOLS_VERSION there, or set android-build-tools-dir."
        exit 1
      fi
    done
  else
    for candidate in "$sdk_root"/build-tools/*/; do
      candidate="${candidate%/}"
      if [ -x "$candidate/apksigner" ] && [ -x "$candidate/zipalign" ]; then
        printf '%s\n' "$candidate"
      fi
    done > "$work/build-tools-candidates"
    build_tools_dir=$(sort -V "$work/build-tools-candidates" | tail -1)
    if [ -z "$build_tools_dir" ]; then
      echo "::error::An Android SDK is installed at '$sdk_root', but no directory under '$sdk_root/build-tools' holds both apksigner and zipalign. Install build-tools there, or set android-build-tools-dir or android-build-tools-version."
      exit 1
    fi
  fi
  echo "Android build-tools resolved from the SDK: $build_tools_dir"
fi

echo "source-app=$source_app" >> "$GITHUB_OUTPUT"
echo "build-tools-dir=$build_tools_dir" >> "$GITHUB_OUTPUT"
echo "Base binary accepted: $source_app"
