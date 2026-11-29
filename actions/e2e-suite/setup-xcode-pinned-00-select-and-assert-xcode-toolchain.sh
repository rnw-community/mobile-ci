#!/usr/bin/env bash
set -euo pipefail
xcode_app="/Applications/Xcode_${XCODE_VERSION}.app"
if [ -d "$xcode_app" ]; then
  developer_dir="$xcode_app/Contents/Developer"
elif developer_dir=$(xcode-select -p 2> /dev/null) && [ -n "$developer_dir" ]; then
  echo "::notice::$xcode_app is not installed; asserting the selected Xcode at $developer_dir instead."
else
  echo "::error::Xcode ${XCODE_VERSION} is not installed on this runner ($xcode_app missing, and no Xcode is selected)."
  exit 1
fi
if ! version_output=$("$developer_dir/usr/bin/xcodebuild" -version); then
  echo "::error::$developer_dir/usr/bin/xcodebuild -version failed."
  exit 1
fi
printf '%s\n' "$version_output"
if ! grep -Fqx "Xcode ${XCODE_VERSION}" <<< "$version_output" || ! grep -Fqx "Build version ${XCODE_BUILD}" <<< "$version_output"; then
  echo "::error::The Xcode at $developer_dir is not Xcode ${XCODE_VERSION} (Build version ${XCODE_BUILD})."
  exit 1
fi
echo "DEVELOPER_DIR=$developer_dir" >> "$GITHUB_ENV"
echo "developer-dir=$developer_dir" >> "$GITHUB_OUTPUT"
echo "toolchain-key=xcode-${XCODE_VERSION}-${XCODE_BUILD}" >> "$GITHUB_OUTPUT"
