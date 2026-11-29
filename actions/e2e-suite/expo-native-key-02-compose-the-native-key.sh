#!/usr/bin/env bash
set -euo pipefail
case "$IOS_SIMULATOR_ARCHS" in
  arm64|x86_64) ;;
  *)
    echo "::error::ios-simulator-archs must be 'arm64' or 'x86_64'; got '$IOS_SIMULATOR_ARCHS'. A universal or unknown simulator slice has no single host that is guaranteed to run it, so no key is composed for it."
    exit 1
    ;;
esac
if [ -z "$FINGERPRINT" ]; then
  echo "::error::@expo/fingerprint produced an empty hash; a base binary must never be published or fetched under an empty key."
  exit 1
fi

sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    echo "::error::Neither sha256sum nor shasum is available, so the native key cannot be composed."
    return 1
  fi
}

if [ -n "$SECRETS_DIGEST" ] && ! grep -qE '^[0-9a-f]{64}$' <<EOF; then
$SECRETS_DIGEST
EOF
  echo "::error::secrets-digest must be a lowercase SHA-256 hex digest; anything else may be a secret value, which must never enter the key."
  exit 1
fi

identity_lines=("$PLATFORM" "$FLAVOR" "$TOOLCHAIN" "$BUILD_ACTION_HASH" "$CONFIG_HASH")
if [ "$PLATFORM" = ios ] && [ "$IOS_SIMULATOR_ARCHS" != arm64 ]; then
  identity_lines+=("ios-simulator-archs=$IOS_SIMULATOR_ARCHS")
fi
if [ -n "$SECRETS_DIGEST" ]; then
  identity_lines+=("build-secrets=$SECRETS_DIGEST")
fi
identity=$(printf '%s\n' "${identity_lines[@]}" | sha256_stdin)
if [ -z "$identity" ]; then
  echo "::error::The build identity came out empty."
  exit 1
fi

key="${FINGERPRINT}-$(printf '%s' "$identity" | cut -c1-12)"
echo "key=$key" >> "$GITHUB_OUTPUT"
if [ "$PLATFORM" = ios ]; then
  echo "Native key ($PLATFORM/$FLAVOR/$IOS_SIMULATOR_ARCHS): $key"
else
  echo "Native key ($PLATFORM/$FLAVOR): $key"
fi
echo "  fingerprint=$FINGERPRINT toolchain=${TOOLCHAIN:-none} build-action=$BUILD_ACTION_HASH config=$CONFIG_HASH secrets=$([ -n "$SECRETS_DIGEST" ] && echo digested || echo none)"
