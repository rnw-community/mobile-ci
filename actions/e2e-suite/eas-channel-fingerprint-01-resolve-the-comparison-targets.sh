#!/usr/bin/env bash
set -euo pipefail
fail() {
  echo "::error::$*"
  exit 1
}
grep -Eq '^[0-9A-Za-z][0-9A-Za-z.+-]*$' <<EOF || fail "eas-cli-version must be a pinned npm version; got '$EAS_CLI_VERSION'."
$EAS_CLI_VERSION
EOF
case "$BASELINE" in
  update-or-build|build) ;;
  *) fail "baseline must be update-or-build or build; got '$BASELINE'." ;;
esac
name_pattern='^[A-Za-z0-9][A-Za-z0-9._/-]*$'
if [ -n "$TARGETS" ]; then
  targets="$(jq -c --arg pattern "$name_pattern" '
    if type == "array" and length > 0 and all(.[]; type == "object"
        and (.name | type == "string" and test("^[A-Za-z0-9._-]+$"))
        and (.platform == "ios" or .platform == "android")
        and (.channel | type == "string" and test($pattern))
        and ((.envLines // "") | type == "string")
        and ((.buildProfile // "") | type == "string"))
    then map({name, platform, channel, envLines: (.envLines // ""), buildProfile: (.buildProfile // "")})
    else error("invalid") end' <<< "$TARGETS" 2>/dev/null)" \
    || fail "targets must be a non-empty JSON array of {name, platform: ios|android, channel, envLines?, buildProfile?}."
else
  case "$PLATFORM" in
    all) platforms='["ios","android"]' ;;
    ios|android) platforms="[\"$PLATFORM\"]" ;;
    *) fail "platform must be all, ios or android; got '$PLATFORM'." ;;
  esac
  channel="${CHANNEL:-$PROFILE_CHANNEL}"
  [ -n "$channel" ] || fail "There is no channel to compare with: set channel, or an eas-profile whose eas.json build profile sets one."
  grep -Eq "$name_pattern" <<EOF || fail "channel must start with a letter or digit and contain only [A-Za-z0-9._/-]; got '$channel'."
$channel
EOF
  targets="$(jq -c --arg channel "$channel" --arg env "$PROFILE_ENV" --arg profile "$EAS_PROFILE" \
    'map({name: ., platform: ., channel: $channel, envLines: $env, buildProfile: $profile})' <<< "$platforms")"
fi
[ -n "${EXPO_TOKEN_INPUT:-${EXPO_TOKEN:-}}" ] || fail "eas-channel-fingerprint needs an Expo access token: set expo-token or EXPO_TOKEN."
echo "targets=$targets" >> "$GITHUB_OUTPUT"
