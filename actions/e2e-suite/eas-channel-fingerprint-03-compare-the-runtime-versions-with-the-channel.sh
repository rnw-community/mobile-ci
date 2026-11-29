#!/usr/bin/env bash
set -euo pipefail
fail() {
  echo "::error::$*"
  exit 1
}
export EXPO_TOKEN="${EXPO_TOKEN_INPUT:-${EXPO_TOKEN:-}}"
[ -n "$EXPO_TOKEN" ] || fail "eas-channel-fingerprint needs an Expo access token: set expo-token or EXPO_TOKEN."
eas() {
  npx --yes "eas-cli@${EAS_CLI_VERSION}" "$@" --json --non-interactive
}

changed=()
reasons=()
rows=''
count="$(jq 'length' <<< "$TARGETS")"
index=0
while [ "$index" -lt "$count" ]; do
  target="$(jq -c ".[$index]" <<< "$TARGETS")"
  index=$((index + 1))
  name="$(jq -r .name <<< "$target")"
  platform="$(jq -r .platform <<< "$target")"
  channel="$(jq -r .channel <<< "$target")"
  runtime="$(jq -r --arg name "$name" '.[$name] // ""' <<< "$RUNTIMES" 2>/dev/null || true)"
  [ -n "$runtime" ] || fail "No runtime version was resolved for $name; refusing to decide."

  latest_updates=''
  latest_build=''
  verdict=native
  reason=''
  if ! view="$(eas channel:view "$channel")" \
    || ! branches="$(jq -r '.currentPage.updateBranches[]?.name' <<< "$view" 2>/dev/null)"; then
    reason="$name: channel $channel could not be read (it does not exist, or EAS is unreachable)"
  else
    if [ "$BASELINE" = update-or-build ]; then
      while IFS= read -r branch; do
        [ -n "$branch" ] || continue
        if ! list="$(eas update:list --branch "$branch" --platform "$platform" --limit 1)" \
          || ! update_runtime="$(jq -er '.currentPage | arrays | (.[0].runtimeVersion // "")' <<< "$list" 2>/dev/null)"; then
          reason="$name: the updates on branch $branch of channel $channel could not be read"
          break
        fi
        if [ -n "$update_runtime" ]; then
          latest_updates="${latest_updates:+$latest_updates, }$update_runtime"
          [ "$update_runtime" != "$runtime" ] || verdict=ota
        fi
      done <<< "$branches"
    fi
    if [ -z "$reason" ]; then
      if ! builds="$(eas build:list --channel "$channel" --platform "$platform" --status finished --limit 1)" \
        || ! latest_build="$(jq -er 'arrays | (.[0] | (.runtime.version // .runtimeVersion)) // ""' <<< "$builds" 2>/dev/null)"; then
        reason="$name: the builds on channel $channel could not be read"
      elif [ -n "$latest_build" ] && [ "$latest_build" = "$runtime" ]; then
        verdict=ota
      fi
    fi
    if [ -n "$reason" ]; then
      verdict=native
    elif [ "$verdict" = native ] && [ "$BASELINE" = build ]; then
      reason="$name: runtime $runtime is not the latest finished build's (${latest_build:-none}) on channel $channel"
    elif [ "$verdict" = native ]; then
      reason="$name: runtime $runtime is on neither the latest update (${latest_updates:-none}) nor the latest build (${latest_build:-none}) of channel $channel"
    fi
  fi
  if [ "$verdict" = native ]; then
    changed+=("$name")
    reasons+=("$reason")
  fi
  rows="${rows}| ${name} | \`${channel}\` | \`${runtime}\` | \`${latest_updates:-none}\` | \`${latest_build:-none}\` | ${verdict} |"$'\n'
  echo "$name ($platform) on $channel: runtime $runtime, latest update ${latest_updates:-none}, latest build ${latest_build:-none}: $verdict."
done

if [ "${#changed[@]}" -eq 0 ]; then
  decision=ota
  if [ "$BASELINE" = build ]; then
    reason="every target's runtime version matches the latest finished build on its channel"
  else
    reason="every target's runtime version matches the latest update or build on its channel"
  fi
else
  decision=native
  reason="$(IFS=';'; printf '%s' "${reasons[*]}" | sed 's/;/; /g')"
fi
{
  echo "decision=$decision"
  echo "reason=$reason"
  echo "changed-targets=$(IFS=,; printf '%s' "${changed[*]:-}")"
  echo "runtime-versions=$RUNTIMES"
} >> "$GITHUB_OUTPUT"
{
  echo "### EAS channel comparison: \`$decision\`"
  echo
  echo "$reason."
  echo
  echo "| Target | Channel | This commit | Latest update | Latest build | Decision |"
  echo "| --- | --- | --- | --- | --- | --- |"
  printf '%s' "$rows"
} >> "$GITHUB_STEP_SUMMARY"
echo "Decision: $decision ($reason)."
