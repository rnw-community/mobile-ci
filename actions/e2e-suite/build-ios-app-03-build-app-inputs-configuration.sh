#!/usr/bin/env bash
set -euo pipefail
if [ "$RCT_USE_PREBUILT_RNCORE_ENABLED" = 'true' ]; then
  export RCT_USE_PREBUILT_RNCORE=1
fi
if [ "$RCT_USE_RN_DEP_ENABLED" = 'true' ]; then
  export RCT_USE_RN_DEP=1
fi
if [ "$EXPO_USE_PRECOMPILED_MODULES_ENABLED" = 'true' ]; then
  export EXPO_USE_PRECOMPILED_MODULES=1
fi
mkdir -p "$DERIVED_DATA_DIR"
build_start=$(date +%s)
xcodebuild build \
  -workspace "$WORKSPACE" \
  -scheme "$SCHEME" \
  -sdk iphonesimulator \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA_DIR" \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGN_IDENTITY=- \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  PROVISIONING_PROFILE_SPECIFIER= \
  ONLY_ACTIVE_ARCH=YES \
  ARCHS="$ARCHS" \
  EXCLUDED_ARCHS="$EXCLUDED_ARCHS"
build_end=$(date +%s)
{
  echo "### iOS build: ${SCHEME} (cold — native build ran)"
  echo "Duration: $((build_end - build_start))s"
} >> "$GITHUB_STEP_SUMMARY"
