#!/usr/bin/env bash
set -euo pipefail
if [ -z "$KEYCHAIN_PATH" ] || [ ! -s "$WWDR_PATH" ]; then
  echo "::error::The install step recorded no keychain or WWDR certificate; it must succeed before the WWDR intermediate is added."
  exit 1
fi
wwdr_sha256=$(printf '%s' "$WWDR_SHA256" | tr '[:lower:]' '[:upper:]')
wwdr_sha1=$(shasum -a 1 "$WWDR_PATH" | awk '{print toupper($1)}')
if ! held=$(security find-certificate -a -Z "$KEYCHAIN_PATH"); then
  echo "::error::Could not list the certificates in '$KEYCHAIN_PATH'."
  exit 1
fi
if grep -qF -e "SHA-256 hash: ${wwdr_sha256}" -e "SHA-1 hash: ${wwdr_sha1}" <<EOF; then
$held
EOF
  echo "The distribution certificate already brought the WWDR intermediate into the keychain; not importing it a second time."
  exit 0
fi
security import "$WWDR_PATH" -A -t cert -f x509 -k "$KEYCHAIN_PATH"
echo "Added the WWDR intermediate to '$KEYCHAIN_PATH'."
