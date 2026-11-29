#!/usr/bin/env bash
set -euo pipefail
case "$SETTLE_SECONDS" in
  ''|*[!0-9]*)
    echo "::error::settle-seconds '$SETTLE_SECONDS' must be a non-negative integer."
    exit 1
    ;;
esac
if [ "$SETTLE_SECONDS" -gt 120 ]; then
  echo "::error::settle-seconds '$SETTLE_SECONDS' must be at most 120."
  exit 1
fi
case "$LAUNCH_SETTLE_SECONDS" in
  ''|*[!0-9]*)
    echo "::error::launch-settle-seconds '$LAUNCH_SETTLE_SECONDS' must be a non-negative integer."
    exit 1
    ;;
esac
if [ "$LAUNCH_SETTLE_SECONDS" -gt 120 ]; then
  echo "::error::launch-settle-seconds '$LAUNCH_SETTLE_SECONDS' must be at most 120."
  exit 1
fi
if [ -z "$SCENES_JSON" ]; then
  if [ -z "$SCREENSHOTS_DIR" ]; then
    echo "::error::screenshots-dir is required when scenes is empty (legacy flow-discovery mode)."
    exit 1
  fi
  if [ -n "$SEED_COMMAND" ]; then
    echo "::error::seed-command is set but scenes is empty; the seed hook only runs in scene-manifest (direct) mode, so it would be silently skipped."
    exit 1
  fi
  echo "needs-maestro=true" >> "$GITHUB_OUTPUT"
  exit 0
fi
if ! jq empty <<< "$SCENES_JSON" 2>/dev/null; then
  echo "::error::scenes is not valid JSON."
  exit 1
fi
if [ "$(jq 'type' <<< "$SCENES_JSON")" != '"array"' ]; then
  echo "::error::scenes must be a JSON array."
  exit 1
fi
if [ "$(jq 'length' <<< "$SCENES_JSON")" -lt 1 ]; then
  echo "::error::scenes must have at least one entry."
  exit 1
fi
non_objects=$(jq -c '[.[] | select(type != "object")]' <<< "$SCENES_JSON")
if [ "$non_objects" != '[]' ]; then
  echo "::error::scenes has non-object entries: $non_objects"
  exit 1
fi
invalid=$(jq -c '
    [.[] | select(
        ((.name // "") | (type != "string") or (test("^[A-Za-z0-9_-]+$") | not)) or
        (([has("deepLink"), has("flow")] | map(select(.)) | length) != 1) or
        (has("deepLink") and ((.deepLink | type) != "string" or .deepLink == "")) or
        (has("flow") and ((.flow | type) != "string" or .flow == "" or (.flow | startswith("/")) or ((.flow | split("/")) | any(. == "..")))) or
        (has("flow") and has("readySelector")) or
        (has("readySelector") and ((.readySelector | ((type == "string" and . != "") or (type == "object" and (keys == ["id"]) and ((.id | type) == "string") and (.id != "")))) | not)) or
        (has("settleSeconds") and ((.settleSeconds | type) != "number" or (.settleSeconds | floor) != .settleSeconds or .settleSeconds < 0 or .settleSeconds > 120)) or
        (has("platforms") and ((.platforms | type) != "array" or (.platforms | length) == 0 or any(.platforms[]; . != "ios" and . != "android"))) or
        (has("locales") and ((.locales | type) != "array" or (.locales | length) == 0 or any(.locales[]; (type != "string") or (test("^[A-Za-z0-9_-]+$") | not)))) or
        (has("appearances") and ((.appearances | type) != "array" or (.appearances | length) == 0 or any(.appearances[]; . != "light" and . != "dark")))
    )]
' <<< "$SCENES_JSON")
if [ "$invalid" != '[]' ]; then
  echo "::error::scenes has invalid entries (each needs a unique 'name' matching ^[A-Za-z0-9_-]+\$, exactly one of a non-empty 'deepLink' or a screenshots-dir-relative 'flow' without '..' segments, a 'readySelector' that is a non-empty string or a {\"id\": \"<testID>\"} object and is set only alongside 'deepLink', optional integer 'settleSeconds' 0-120, optional non-empty 'platforms' subset of [\"ios\",\"android\"], optional non-empty 'locales' of ^[A-Za-z0-9_-]+\$ strings, optional non-empty 'appearances' subset of [\"light\",\"dark\"]): $invalid"
  exit 1
fi
duplicate_names=$(jq -r '[.[].name] | group_by(.) | map(select(length > 1)[0]) | join(", ")' <<< "$SCENES_JSON")
if [ -n "$duplicate_names" ]; then
  echo "::error::scenes has duplicate scene names ($duplicate_names); each name is an output path segment and must be unique."
  exit 1
fi
missing_ready=$(jq -r '[.[] | select(has("deepLink") and (if has("platforms") then (.platforms | index("ios")) != null else true end) and (has("readySelector") | not)) | .name] | join(", ")' <<< "$SCENES_JSON")
if [ -n "$missing_ready" ]; then
  echo "::error::ios-applicable deep-link scenes ($missing_ready) declare no 'readySelector'. A deep link only asks SpringBoard to hand the screen to the app; nothing in simctl reports whether it did, so without a selector that must be visible before the screencap a cell that never left the home screen is captured and reported as a pass. Add a readySelector naming an element the scene always renders - a string matched as text/regex, or {\"id\": \"<testID>\"}."
  exit 1
fi
selected=$(jq -c '[.[] | select(if has("platforms") then (.platforms | index("ios")) != null else true end)]' <<< "$SCENES_JSON")
if [ "$(jq 'length' <<< "$selected")" -lt 1 ]; then
  echo "::error::no scene in scenes applies to platform 'ios' - every scene's platforms filter excludes it."
  exit 1
fi
if [ "$(jq -r 'any(.[]; has("flow"))' <<< "$selected")" = 'true' ] && [ -z "$SCREENSHOTS_DIR" ]; then
  echo "::error::screenshots-dir is required because at least one ios-applicable scene declares a flow."
  exit 1
fi
has_deeplink=$(jq -r 'any(.[]; has("deepLink"))' <<< "$selected")
needs_maestro=$(jq -r 'any(.[]; has("flow") or has("deepLink"))' <<< "$selected")
echo "has-deeplink=$has_deeplink" >> "$GITHUB_OUTPUT"
echo "needs-maestro=$needs_maestro" >> "$GITHUB_OUTPUT"
