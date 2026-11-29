#!/usr/bin/env bash
set -euo pipefail
cd "$APP_DIR"
if ! version="$(node -p "require(require.resolve('react-native/package.json', { paths: [process.cwd()] })).version" 2>/dev/null)"; then
  echo "::error::Cannot resolve react-native from '$APP_DIR'; install the app's dependencies before this step."
  exit 1
fi
case "$version" in
  ''|*[!0-9A-Za-z.+-]*)
    echo "::error::react-native reported an unusable version '$version'."
    exit 1
    ;;
esac
echo "path=$HOME/Library/Caches/ReactNative" >> "$GITHUB_OUTPUT"
echo "key=rn-prebuilts-v1-${RUNNER_OS_NAME}-${RUNNER_ARCH_NAME}-${version}_" >> "$GITHUB_OUTPUT"
