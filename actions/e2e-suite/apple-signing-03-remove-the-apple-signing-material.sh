#!/usr/bin/env bash
set -euo pipefail
case "$KEYCHAIN_NAME" in
  ''|.|..|*[!A-Za-z0-9._-]*) echo "::error::keychain-name '$KEYCHAIN_NAME' must be a plain path component of letters, digits, '.', '_' or '-' — never '.' or '..', which would make teardown remove RUNNER_TEMP itself."; exit 1 ;;
esac
state_dir="$RUNNER_TEMP/${KEYCHAIN_NAME}"
state_file="$state_dir/state.json"
if [ ! -f "$state_file" ]; then
  if [ -e "$state_dir" ]; then
    echo "::warning::'$state_dir' exists without a state file; removing it wholesale so no decoded secret survives this job."
    rm -rf "$state_dir"
    exit 0
  fi
  echo "::warning::No signing state under '$state_dir'; the install call never created anything, so there is nothing to remove."
  exit 0
fi
command -v jq >/dev/null 2>&1 || { echo "::error::'jq' is required to read the signing state but is not on PATH."; exit 1; }
keychain=$(jq -r '.keychain // empty' "$state_file")
profile_uuid=$(jq -r '.profileUuid // empty' "$state_file")
profiles_dir=$(jq -r '.profilesDir // empty' "$state_file")
profile_owned=$(jq -r '.profileOwned // false' "$state_file")

previous=()
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  [ "$entry" = "$keychain" ] && continue
  previous+=("$entry")
done < <(jq -r '.previousKeychains[]? // empty' "$state_file")
if [ "${#previous[@]}" -gt 0 ]; then
  security list-keychains -d user -s "${previous[@]}"
fi

if [ -n "$keychain" ]; then
  security delete-keychain "$keychain" 2>/dev/null || true
fi
if [ "$profile_owned" = 'true' ] && [ -n "$profile_uuid" ] && [ -n "$profiles_dir" ]; then
  rm -f "$profiles_dir/$profile_uuid.mobileprovision"
elif [ -n "$profile_uuid" ]; then
  echo "::notice::'$profile_uuid.mobileprovision' was already installed before this job; leaving it in place."
fi
rm -rf "$state_dir"
echo 'Removed the throwaway keychain, the decoded signing material and the App Store Connect key.'
