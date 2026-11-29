#!/usr/bin/env bash
set -euo pipefail
: "${CERTIFICATE_BASE64:?certificate-base64 is required for mode 'install'}"
: "${CERTIFICATE_PASSWORD:?certificate-password is required for mode 'install'}"
: "${PROFILE_BASE64:?profile-base64 is required for mode 'install'}"
: "${ASC_KEY_BASE64:?asc-key-base64 is required for mode 'install'}"
: "${ASC_KEY_ID:?asc-key-id is required for mode 'install'}"
: "${EXPECTED_APPLICATION_IDENTIFIER:?expected-application-identifier is required for mode 'install'}"
command -v jq >/dev/null 2>&1 || { echo "::error::'jq' is required to record the signing state but is not on PATH."; exit 1; }
case "$KEYCHAIN_NAME" in
  ''|.|..|*[!A-Za-z0-9._-]*) echo "::error::keychain-name '$KEYCHAIN_NAME' must be a plain path component of letters, digits, '.', '_' or '-' — never '.' or '..', which would make teardown remove RUNNER_TEMP itself."; exit 1 ;;
esac
case "$ASC_KEY_ID" in
  ''|*[!A-Za-z0-9]*) echo "::error::asc-key-id must be non-empty and alphanumeric."; exit 1 ;;
esac

state_dir="$RUNNER_TEMP/${KEYCHAIN_NAME}"
state_file="$state_dir/state.json"
keychain="$state_dir/${KEYCHAIN_NAME}.keychain-db"
certificate="$state_dir/distribution.p12"
profile="$state_dir/profile.mobileprovision"
profile_plist="$state_dir/profile.plist"
wwdr="$state_dir/wwdr.cer"
asc_key="$state_dir/AuthKey_${ASC_KEY_ID}.p8"
profiles_dir="$HOME/Library/MobileDevice/Provisioning Profiles"

umask 077
if [ -e "$state_dir" ]; then
  echo "::error::'$state_dir' already exists; another apple-signing install with keychain-name '$KEYCHAIN_NAME' is still active on this runner. Give this job a distinct keychain-name or serialise the two."
  exit 1
fi
mkdir -p "$state_dir"
chmod 700 "$state_dir"

previous_keychains=$(security list-keychains -d user | sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//')
profile_uuid=''
profile_owned='false'

record_state() {
  jq -n \
    --arg stateDir "$state_dir" \
    --arg keychain "$keychain" \
    --arg profileUuid "$profile_uuid" \
    --arg ascKey "$asc_key" \
    --arg profilesDir "$profiles_dir" \
    --arg profileOwned "$profile_owned" \
    --arg previousKeychains "$previous_keychains" \
    '{stateDir: $stateDir, keychain: $keychain, profileUuid: $profileUuid, ascKey: $ascKey, profilesDir: $profilesDir, profileOwned: ($profileOwned == "true"), previousKeychains: ($previousKeychains | split("\n") | map(select(length > 0)))}' \
    > "$state_file"
  chmod 600 "$state_file"
}
record_state

printf '%s' "$CERTIFICATE_BASE64" | /usr/bin/base64 -D > "$certificate"
printf '%s' "$ASC_KEY_BASE64" | /usr/bin/base64 -D > "$asc_key"
printf '%s' "$PROFILE_BASE64" | /usr/bin/base64 -D > "$profile"
chmod 600 "$certificate" "$asc_key" "$profile"
for written in "$certificate" "$asc_key" "$profile"; do
  if [ ! -s "$written" ]; then
    echo "::error::A base64 input decoded to an empty file ($(basename "$written")); the secret is unset or not base64."
    exit 1
  fi
done

curl --fail --silent --show-error --location "$WWDR_URL" --output "$wwdr"
echo "$WWDR_SHA256  $wwdr" | shasum -a 256 -c -

security cms -D -i "$profile" > "$profile_plist"
profile_uuid=$(/usr/libexec/PlistBuddy -c 'Print :UUID' "$profile_plist")
application_identifier=$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$profile_plist")
if [ "$application_identifier" != "$EXPECTED_APPLICATION_IDENTIFIER" ]; then
  echo "::error::The provisioning profile declares application-identifier '$application_identifier', not the expected '$EXPECTED_APPLICATION_IDENTIFIER'."
  exit 1
fi
mkdir -p "$profiles_dir"
installed_profile="$profiles_dir/$profile_uuid.mobileprovision"
if [ -e "$installed_profile" ]; then
  echo "::notice::'$profile_uuid.mobileprovision' is already installed on this runner; leaving it in place and not removing it at teardown."
else
  cp "$profile" "$installed_profile"
  profile_owned='true'
fi
record_state

keychain_password="$(openssl rand -hex 24)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut "$KEYCHAIN_TIMEOUT_SECONDS" "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$certificate" -P "$CERTIFICATE_PASSWORD" -A -t cert -f pkcs12 -k "$keychain"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" > /dev/null

search_list=("$keychain")
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  [ "$entry" = "$keychain" ] && continue
  search_list+=("$entry")
done <<< "$previous_keychains"
security list-keychains -d user -s "${search_list[@]}"

{
  echo "profile-uuid=$profile_uuid"
  echo "keychain-path=$keychain"
  echo "asc-key-path=$asc_key"
  echo "wwdr-path=$wwdr"
} >> "$GITHUB_OUTPUT"
echo "Installed signing material for $EXPECTED_APPLICATION_IDENTIFIER (profile $profile_uuid)."
