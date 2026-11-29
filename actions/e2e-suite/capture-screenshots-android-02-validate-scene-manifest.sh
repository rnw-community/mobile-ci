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
if [ -z "$SCENES_JSON" ]; then
  echo "::error::scenes is required - capture-screenshots-android is scene-manifest-driven only (there is no flow-discovery mode on Android)."
  exit 1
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
        (has("settleSeconds") and ((.settleSeconds | type) != "number" or (.settleSeconds | floor) != .settleSeconds or .settleSeconds < 0 or .settleSeconds > 120)) or
        (has("platforms") and ((.platforms | type) != "array" or (.platforms | length) == 0 or any(.platforms[]; . != "ios" and . != "android"))) or
        (has("locales") and ((.locales | type) != "array" or (.locales | length) == 0 or any(.locales[]; (type != "string") or (test("^[A-Za-z0-9_-]+$") | not)))) or
        (has("appearances") and ((.appearances | type) != "array" or (.appearances | length) == 0 or any(.appearances[]; . != "light" and . != "dark")))
    )]
' <<< "$SCENES_JSON")
if [ "$invalid" != '[]' ]; then
  echo "::error::scenes has invalid entries (each needs a unique 'name' matching ^[A-Za-z0-9_-]+\$, exactly one of a non-empty 'deepLink' or a screenshots-dir-relative 'flow' without '..' segments, optional integer 'settleSeconds' 0-120, optional non-empty 'platforms' subset of [\"ios\",\"android\"], optional non-empty 'locales' of ^[A-Za-z0-9_-]+\$ strings, optional non-empty 'appearances' subset of [\"light\",\"dark\"]): $invalid"
  exit 1
fi
duplicate_names=$(jq -r '[.[].name] | group_by(.) | map(select(length > 1)[0]) | join(", ")' <<< "$SCENES_JSON")
if [ -n "$duplicate_names" ]; then
  echo "::error::scenes has duplicate scene names ($duplicate_names); each name is an output path segment and must be unique."
  exit 1
fi
selected=$(jq -c '[.[] | select(if has("platforms") then (.platforms | index("android")) != null else true end)]' <<< "$SCENES_JSON")
if [ "$(jq 'length' <<< "$selected")" -lt 1 ]; then
  echo "::error::no scene in scenes applies to platform 'android' - every scene's platforms filter excludes it."
  exit 1
fi
needs_maestro=$(jq -r 'any(.[]; has("flow"))' <<< "$selected")
if [ "$needs_maestro" = 'true' ] && [ -z "$SCREENSHOTS_DIR" ]; then
  echo "::error::screenshots-dir is required because at least one android-applicable scene declares a flow."
  exit 1
fi
echo "needs-maestro=$needs_maestro" >> "$GITHUB_OUTPUT"
