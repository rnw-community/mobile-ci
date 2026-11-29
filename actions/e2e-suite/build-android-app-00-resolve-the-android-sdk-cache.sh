#!/usr/bin/env bash
set -euo pipefail

sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    echo "::error::Neither sha256sum nor shasum is available, so the Android SDK cache key cannot be computed."
    return 1
  fi
}

tilde='~'
if [ -n "${ANDROID_SDK_ROOT:-}" ]; then
  root="$ANDROID_SDK_ROOT"
  path_root="$root"
else
  root="$HOME/.android/sdk"
  path_root="$tilde/.android/sdk"
fi

read -r -a packages <<< "${SDK_PACKAGES//$'\n'/ }"
manifest="$RUNNER_TEMP/android-sdk-manifest.$$"
{
  printf 'cmdline-tools;%s\n' "$CMDLINE_TOOLS_VERSION"
  if [ "${#packages[@]}" -gt 0 ]; then
    printf '%s\n' "${packages[@]}" | LC_ALL=C sort -u
  fi
  if [ -n "$APP_DIR" ]; then
    for file in android/build.gradle android/build.gradle.kts \
                android/settings.gradle android/settings.gradle.kts \
                android/gradle.properties android/gradle/libs.versions.toml \
                android/app/build.gradle android/app/build.gradle.kts; do
      if [ -f "$APP_DIR/$file" ]; then
        printf 'pin %s %s\n' "$file" "$(sha256_stdin < "$APP_DIR/$file")"
      fi
    done
    for module_file in react-native/gradle/libs.versions.toml expo-modules-autolinking/package.json; do
      digest=none
      dir="$APP_DIR"
      while :; do
        if [ -f "$dir/node_modules/$module_file" ]; then
          digest="$(sha256_stdin < "$dir/node_modules/$module_file")"
          break
        fi
        case "$dir" in
          .|/) break ;;
        esac
        dir="$(dirname "$dir")"
      done
      printf 'module %s %s\n' "$module_file" "$digest"
    done
  fi
} > "$manifest"

digest="$(sha256_stdin < "$manifest")"
rm -f "$manifest"
if [ -z "$digest" ]; then
  echo "::error::The Android SDK package manifest hashed to nothing."
  exit 1
fi
key="android-sdk-v1-${RUNNER_OS}-${RUNNER_ARCH}-cmdline-${CMDLINE_TOOLS_VERSION}-$(printf '%s' "$digest" | cut -c1-16)"

echo "Android SDK root: $root"
echo "Android SDK cache key: $key"
{
  echo "root=$root"
  echo "key=$key"
  echo 'paths<<ANDROID_SDK_CACHE_PATHS_EOF'
  for package_dir in cmdline-tools platform-tools build-tools platforms ndk cmake licenses; do
    echo "$path_root/$package_dir"
  done
  echo 'ANDROID_SDK_CACHE_PATHS_EOF'
} >> "$GITHUB_OUTPUT"
