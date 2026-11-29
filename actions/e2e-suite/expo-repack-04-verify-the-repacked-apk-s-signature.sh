#!/usr/bin/env bash
set -euo pipefail
work="$RUNNER_TEMP/expo-repack"
output="$work/out/$(basename "$SOURCE_APP")"
apksigner_bin=apksigner
if [ -n "$ANDROID_BUILD_TOOLS_DIR" ]; then
  apksigner_bin="$ANDROID_BUILD_TOOLS_DIR/apksigner"
fi
if ! command -v "$apksigner_bin" >/dev/null 2>&1 && [ ! -x "$apksigner_bin" ]; then
  echo "::error::apksigner was not found at '$apksigner_bin'. A repacked APK whose signature nobody verified cannot be installed on the emulator; install the Android build-tools, or set android-build-tools-dir."
  exit 1
fi
signer_digests() {
  "$apksigner_bin" verify --print-certs "$1" \
    | grep -iE 'certificate SHA-256 digest' \
    | sed -E 's/.*digest:[[:space:]]*//' \
    | LC_ALL=C sort
}
repacked_signers=$(signer_digests "$output")
if [ -z "$repacked_signers" ]; then
  echo "::error::apksigner reported no signer certificate for the repacked APK, so it is unsigned or unreadable."
  exit 1
fi
base_signers=$(signer_digests "$SOURCE_APP")
if [ -z "$base_signers" ]; then
  echo "::error::apksigner reported no signer certificate for the base APK, so what the repack must match cannot be established."
  exit 1
fi
if [ "$repacked_signers" != "$base_signers" ]; then
  echo "::error::The repacked APK is signed by a different certificate than the base it was built from, so a device refuses to install it over the base. Point keystore-path at the key the base was signed with."
  exit 1
fi
if ! unzip -Z1 "$output" | grep -Fx 'assets/index.android.bundle' > /dev/null; then
  echo "::error::The repacked APK lost its embedded JavaScript bundle."
  exit 1
fi
echo "Repacked APK carries the base's signer and assets/index.android.bundle."
