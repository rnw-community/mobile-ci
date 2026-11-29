#!/usr/bin/env bash
set -euo pipefail
if [ -n "$PLUTIL_SHIM_DIR" ]; then
  PATH="$PLUTIL_SHIM_DIR:$PATH"
fi
repack_env=()
while IFS= read -r line; do
  [ -n "$line" ] || continue
  case "$line" in
    *=*) ;;
    *)
      echo "::error::repack-env line '$line' is missing '='; expected KEY=VALUE."
      exit 1
      ;;
  esac
  name="${line%%=*}"
  case "$name" in
    ''|[!A-Za-z_]*|*[!A-Za-z0-9_]*)
      echo "::error::repack-env variable name '$name' must match ^[A-Za-z_][A-Za-z0-9_]*\$."
      exit 1
      ;;
  esac
  if [ "$name" = PATH ] && [ -n "$PLUTIL_SHIM_DIR" ]; then
    echo "::error::repack-env may not set 'PATH' on a host with no plutil: the stand-in @expo/repack-app converts the Info.plist with is on the PATH this step provides."
    exit 1
  fi
  case "$name" in
    PLATFORM|SOURCE_APP|REPACK_VERSION|REPACK_ENV|NODE_ENV|KEYSTORE_PATH|KEYSTORE_PASSWORD|KEYSTORE_KEY_ALIAS|KEYSTORE_KEY_PASSWORD|ANDROID_BUILD_TOOLS_DIR|VERBOSE|PLUTIL_SHIM_DIR)
      echo "::error::repack-env may not set '$name'; it is this step's own control variable, and overwriting it would repack something other than what the inputs asked for."
      exit 1
      ;;
  esac
  repack_env+=("$line")
done <<< "$REPACK_ENV"

work="$RUNNER_TEMP/expo-repack"
output="$work/out/$(basename "$SOURCE_APP")"

args=(--platform "$PLATFORM" --source-app "$SOURCE_APP" --output "$output")
args+=(--working-directory "$work/scratch")
args+=(--embed-bundle-assets)
if [ "$PLATFORM" = android ]; then
  if [ -n "$ANDROID_BUILD_TOOLS_DIR" ]; then
    args+=(--android-build-tools-dir "$ANDROID_BUILD_TOOLS_DIR")
  fi
  if [ -n "$KEYSTORE_PATH" ]; then
    keystore_path="$KEYSTORE_PATH"
    case "$keystore_path" in
      /*) ;;
      *) keystore_path="${GITHUB_WORKSPACE:-$PWD}/$keystore_path" ;;
    esac
    if [ ! -f "$keystore_path" ]; then
      echo "::error::No keystore at '$keystore_path'. A repacked APK signed with anything other than the key the base was signed with cannot be installed over it."
      exit 1
    fi
    args+=(--ks "$keystore_path")
    if [ -n "$KEYSTORE_PASSWORD" ]; then
      args+=(--ks-pass env:KEYSTORE_PASSWORD)
    fi
    if [ -n "$KEYSTORE_KEY_ALIAS" ]; then
      args+=(--ks-key-alias "$KEYSTORE_KEY_ALIAS")
    fi
    if [ -n "$KEYSTORE_KEY_PASSWORD" ]; then
      args+=(--ks-key-pass env:KEYSTORE_KEY_PASSWORD)
    fi
  fi
fi
if [ "$VERBOSE" = 'true' ]; then
  args+=(--verbose)
fi

env ${repack_env[@]+"${repack_env[@]}"} \
  npx --yes "@expo/repack-app@${REPACK_VERSION}" "${args[@]}" .
if [ ! -e "$output" ]; then
  echo "::error::@expo/repack-app exited 0 but wrote nothing to $output."
  exit 1
fi
