#!/usr/bin/env bash
set -euo pipefail
case "$PLATFORM" in
  ios|android) ;;
  *)
    echo "::error::Unsupported platform '$PLATFORM'; expected 'ios' or 'android'."
    exit 1
    ;;
esac

sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    echo "::error::Neither sha256sum nor shasum is available, so no component of the native key can be hashed."
    return 1
  fi
}

directory_digest() {
  local root="$1" file
  find "$root" -type f ! -name '.DS_Store' ! -name '*.md' -print0 \
    | LC_ALL=C sort -z \
    | while IFS= read -r -d '' file; do
        printf '%s %s\n' "${file#"$root"/}" "$(sha256_stdin < "$file")"
      done \
    | sha256_stdin
}

if [ "$PLATFORM" = ios ]; then
  action_dirs="build-ios-app setup-xcode-pinned"
else
  action_dirs="build-android-app"
fi

build_action_list="$RUNNER_TEMP/expo-native-key-build-actions.$$"
: > "$build_action_list"
for name in $action_dirs; do
  dir="$ACTIONS_ROOT/$name"
  if [ ! -d "$dir" ]; then
    echo "::error::Cannot hash the mobile-ci build action: '$name' is not a directory next to expo-native-key. The key would lose the component that invalidates a base when the build action changes."
    exit 1
  fi
  printf '%s %s\n' "$name" "$(directory_digest "$dir")" >> "$build_action_list"
done
build_action_hash=$(sha256_stdin < "$build_action_list")
rm -f "$build_action_list"
if [ -z "$build_action_hash" ]; then
  echo "::error::The build-action hash came out empty."
  exit 1
fi

config_path="$WORKING_DIRECTORY/$FINGERPRINT_CONFIG"
if [ -f "$config_path" ]; then
  config_hash=$(sha256_stdin < "$config_path")
else
  config_hash=none
  echo "::warning::No fingerprint config at '$config_path'. Packages @expo/fingerprint ignores by default can change native code without changing the key, so a repack can land on a stale base - see docs/repack.md for the contract this file is meant to state."
fi

echo "build-action-hash=$build_action_hash" >> "$GITHUB_OUTPUT"
echo "config-hash=$config_hash" >> "$GITHUB_OUTPUT"
