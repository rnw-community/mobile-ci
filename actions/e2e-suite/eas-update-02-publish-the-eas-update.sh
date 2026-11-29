#!/usr/bin/env bash
set -euo pipefail
fail() {
  echo "::error::$*"
  exit 1
}
valid_name() {
  grep -Eq '^[A-Za-z0-9][A-Za-z0-9._/-]*$' <<EOF
$1
EOF
}
case "$PLATFORM" in
  all) platforms='ios android' ;;
  ios|android) platforms="$PLATFORM" ;;
  *) fail "platform must be all, ios or android; got '$PLATFORM'." ;;
esac
for flag in "auto-create-channel=$AUTO_CREATE_CHANNEL" "skip-if-published=$SKIP_IF_PUBLISHED" "skip-stale=$SKIP_STALE"; do
  case "${flag#*=}" in
    true|false) ;;
    *) fail "${flag%%=*} must be true or false; got '${flag#*=}'." ;;
  esac
done
case "$ROLLOUT_PERCENTAGE" in
  '') ;;
  *[!0-9]*|0|0*) fail "rollout-percentage must be a whole number from 1 to 100; got '$ROLLOUT_PERCENTAGE'." ;;
  *) [ "$ROLLOUT_PERCENTAGE" -le 100 ] || fail "rollout-percentage must be a whole number from 1 to 100; got '$ROLLOUT_PERCENTAGE'." ;;
esac
[ -z "$PRIVATE_KEY_PATH" ] || [ -f "$PRIVATE_KEY_PATH" ] || fail "private-key-path '$PRIVATE_KEY_PATH' is not a file under the app directory."
[ -z "$INPUT_DIR" ] || [ -d "$INPUT_DIR" ] || fail "input-dir '$INPUT_DIR' is not a directory under the app directory."
valid_name "$CHANNEL" || fail "channel must start with a letter or digit and contain only [A-Za-z0-9._/-]; got '$CHANNEL'."
branch="${BRANCH:-$CHANNEL}"
valid_name "$branch" || fail "branch must start with a letter or digit and contain only [A-Za-z0-9._/-]; got '$branch'."
grep -Eq '^[0-9A-Za-z][0-9A-Za-z.+-]*$' <<EOF || fail "eas-cli-version must be a pinned npm version; got '$EAS_CLI_VERSION'."
$EAS_CLI_VERSION
EOF
export EXPO_TOKEN="${EXPO_TOKEN_INPUT:-${EXPO_TOKEN:-}}"
[ -n "$EXPO_TOKEN" ] || fail "eas-update needs an Expo access token: set expo-token or EXPO_TOKEN."

skip() {
  {
    echo "published=false"
    echo "skipped-reason=$1"
  } >> "$GITHUB_OUTPUT"
}
if [ "$SKIP_STALE" = true ] && [ -f "${GITHUB_EVENT_PATH:-}" ] && jq -e '.pull_request.number' "$GITHUB_EVENT_PATH" > /dev/null 2>&1; then
  pr_number="$(jq -r '.pull_request.number' "$GITHUB_EVENT_PATH")"
  event_head="$(jq -r '.pull_request.head.sha' "$GITHUB_EVENT_PATH")"
  live_head="$(GH_TOKEN="$STALE_CHECK_TOKEN" gh api "repos/${GITHUB_REPOSITORY}/pulls/${pr_number}" --jq '.head.sha')" \
    || fail "Cannot read pull request #${pr_number}'s current head, so this run cannot prove it is not stale; grant pull-requests: read or set skip-stale false."
  if [ "$live_head" != "$event_head" ]; then
    echo "::warning::Pull request #${pr_number} moved on to ${live_head}; this run is for ${event_head}, so nothing is published."
    skip stale-head
    exit 0
  fi
fi

message="$MESSAGE"
if [ -z "$message" ]; then
  message="$(git log -1 --format='%h %s' 2>/dev/null || true)"
  message="${message:-${GITHUB_SHA:0:7}}"
fi
[ -n "$message" ] || fail "message is empty and no commit is checked out to describe the update."
environment="${ENVIRONMENT:-$PROFILE_ENVIRONMENT}"
while IFS= read -r line; do
  [ -n "$line" ] && export "${line?}"
done <<< "$PROFILE_ENV"
[ -z "$EAS_PROFILE" ] || export EAS_BUILD_PROFILE="$EAS_PROFILE"

eas() {
  npx --yes "eas-cli@${EAS_CLI_VERSION}" "$@" --json --non-interactive
}

config="$RUNNER_TEMP/eas-update-config.json"
npx expo config --json --type public > "$config" || fail "npx expo config failed, so the update's project id is unknown; install the app's dependencies first."
project_id="$(jq -r '.extra.eas.projectId // ""' "$config")"
[ -n "$project_id" ] || fail "The app config sets no extra.eas.projectId; run eas init once and commit it."
updates_url="$(jq -r --arg id "$project_id" '.updates.url // "https://u.expo.dev/\($id)"' "$config")"
scheme="${SCHEME:-exp+$(jq -r '.slug // ""' "$config")}"

expected_runtime() {
  case "$1" in
    ios) printf '%s' "$EXPECTED_IOS_RUNTIME" ;;
    android) printf '%s' "$EXPECTED_ANDROID_RUNTIME" ;;
  esac
}
create_channel=false
if [ "$branch" = "$CHANNEL" ]; then
  target=(--channel "$CHANNEL")
  if [ "$AUTO_CREATE_CHANNEL" = false ]; then
    eas channel:view "$CHANNEL" > /dev/null \
      || fail "Channel '$CHANNEL' could not be read and auto-create-channel is false; create it, or check EXPO_TOKEN."
  fi
else
  target=(--branch "$branch")
  if view="$(eas channel:view "$CHANNEL")"; then
    served="$(jq -r '[.currentPage.updateBranches[]?.name] | join(", ")' <<< "$view" 2>/dev/null || true)"
    jq -e --arg branch "$branch" 'any(.currentPage.updateBranches[]?; .name == $branch)' <<< "$view" > /dev/null 2>&1 \
      || fail "Channel '$CHANNEL' serves ${served:-no branch}, not $branch; an update published there would reach no build on the channel."
  elif [ "$AUTO_CREATE_CHANNEL" = true ]; then
    create_channel=true
  else
    fail "Channel '$CHANNEL' could not be read and auto-create-channel is false; create it, or check EXPO_TOKEN."
  fi
fi


precheck_err="$RUNNER_TEMP/eas-update-runtime.err"
for platform in $platforms; do
  expected="$(expected_runtime "$platform")"
  [ -n "$expected" ] || continue
  resolved="$(npx --no-install expo-updates runtimeversion:resolve --platform "$platform" 2> "$precheck_err" | jq -r '.runtimeVersion // ""' 2>> "$precheck_err" || true)"
  [ -n "$resolved" ] || fail "expo-updates resolved no ${platform} runtime under the env eas update would publish with ($(tr '\n' ' ' < "$precheck_err" | cut -c1-300)); nothing was published."
  [ "$resolved" = "$expected" ] \
    || fail "This app config resolves ${platform} runtime ${resolved} under the env eas update would publish with, but ${expected} was expected; nothing was published. Align eas-profile / extra-env with the build the update is meant for."
done

result="$RUNNER_TEMP/eas-update.json"
head="$(git rev-parse HEAD 2>/dev/null || true)"
published=true
if [ "$SKIP_IF_PUBLISHED" = true ] && [ -n "$head" ]; then
  existing='[]'
  check_err="$RUNNER_TEMP/eas-update-existing.err"
  for platform in $platforms; do
    if ! listed="$(eas update:list --branch "$branch" --platform "$platform" --limit 1 2> "$check_err")" \
      || ! group="$(jq -er '.currentPage[0].group // ""' <<< "$listed" 2>> "$check_err")"; then
      echo "::notice::Could not read branch ${branch}'s latest ${platform} update ($(tr '\n' ' ' < "$check_err" | cut -c1-300)); publishing."
      break
    fi
    [ -n "$group" ] || break
    if ! viewed="$(npx --yes "eas-cli@${EAS_CLI_VERSION}" update:view "$group" --json 2> "$check_err")" \
      || ! entry="$(jq -c --arg p "$platform" '[.[] | select(.platform == $p)] | first // empty' <<< "$viewed" 2>> "$check_err")"; then
      echo "::notice::Could not read update group ${group} ($(tr '\n' ' ' < "$check_err" | cut -c1-300)); publishing."
      break
    fi
    [ -n "$entry" ] || break
    found_commit="$(jq -r '.gitCommitHash // ""' <<< "$entry")"
    found_runtime="$(jq -r '.runtimeVersion // ""' <<< "$entry")"
    expected="$(expected_runtime "$platform")"
    if [ "$found_commit" != "$head" ] || { [ -n "$expected" ] && [ "$found_runtime" != "$expected" ]; }; then
      echo "Branch ${branch}'s latest ${platform} update is commit ${found_commit:-unknown}, runtime ${found_runtime}; publishing ${head}."
      break
    fi
    existing="$(jq -c --argjson entry "$entry" '. + [$entry]' <<< "$existing")"
  done
  if [ "$(jq 'length' <<< "$existing")" -eq "$(wc -w <<< "$platforms")" ]; then
    echo "Branch $branch already has this commit ($head) for $platforms; not publishing it again."
    printf '%s\n' "$existing" > "$result"
    published=false
  fi
fi

if [ "$published" = true ]; then
  args=(update --message "$message" --platform "$PLATFORM" "${target[@]}")
  [ -z "$environment" ] || args+=(--environment "$environment")
  [ -z "$ROLLOUT_PERCENTAGE" ] || args+=(--rollout-percentage "$ROLLOUT_PERCENTAGE")
  [ -z "$PRIVATE_KEY_PATH" ] || args+=(--private-key-path "$PRIVATE_KEY_PATH")
  [ -z "$INPUT_DIR" ] || args+=(--skip-bundler --input-dir "$INPUT_DIR")
  eas "${args[@]}" > "$result" || fail "eas update failed for channel '$CHANNEL'."
fi
if ! jq -e 'type == "array" and length > 0 and all(.[]; type == "object" and ([.id, .group, .platform, .runtimeVersion] | all(type == "string" and length > 0)))' "$result" > /dev/null 2>&1; then
  fail "eas update printed output that is not the JSON array of updates eas-cli documents; refusing to report it published."
fi
for platform in $platforms; do
  count="$(jq --arg p "$platform" '[.[] | select(.platform == $p)] | length' "$result")"
  [ "$count" -eq 1 ] || fail "eas update returned ${count} ${platform} update(s), expected one; no ${platform} update can be reported published."
  expected="$(expected_runtime "$platform")"
  actual="$(jq -r --arg p "$platform" '.[] | select(.platform == $p) | .runtimeVersion' "$result")"
  [ -z "$expected" ] || [ "$expected" = "$actual" ] \
    || fail "eas update published ${platform} runtime ${actual}, but ${expected} was expected, although the same env resolved ${expected} before publishing (an EAS environment variable from --environment can do this): roll the update back with eas update:roll-back-to-embedded or republish."
done
if [ "$create_channel" = true ]; then
  eas channel:create "$CHANNEL" > /dev/null || fail "eas channel:create '$CHANNEL' failed after publishing to branch $branch."
  eas channel:edit "$CHANNEL" --branch "$branch" > /dev/null || fail "eas channel:edit could not point channel '$CHANNEL' at branch $branch."
fi

jq -c --arg url "$updates_url" --arg scheme "$scheme" --arg platforms "$platforms" '
  ($platforms | split(" ")) as $wanted
  | [.[] | select(.platform as $p | $wanted | index($p))]
  | map(. + {manifestUrl: "\($url)/group/\(.group)"} | . + {deepLink: "\($scheme)://expo-development-client/?url=\(.manifestUrl | @uri)"})
  | (map(.group) | unique) as $groups
  | (map(.runtimeVersion) | unique) as $runtimes
  | {branch: .[0].branch,
     shared: (if ($groups | length) == 1 then .[0] else {} end),
     runtime: (if ($runtimes | length) == 1 then $runtimes[0] else "" end),
     byPlatform: (map({key: .platform, value: .}) | from_entries)}' "$result" > "$RUNNER_TEMP/eas-update-summary.json"
summary="$RUNNER_TEMP/eas-update-summary.json"
{
  echo "published=$published"
  echo "skipped-reason=$([ "$published" = true ] || echo already-published)"
  echo "channel=$CHANNEL"
  echo "branch=$(jq -r '.branch // ""' "$summary")"
  echo "update-group-id=$(jq -r '.shared.group // ""' "$summary")"
  echo "runtime-version=$(jq -r '.runtime' "$summary")"
  echo "manifest-url=$(jq -r '.shared.manifestUrl // ""' "$summary")"
  echo "deep-link=$(jq -r '.shared.deepLink // ""' "$summary")"
  for platform in ios android; do
    echo "${platform}-update-id=$(jq -r --arg p "$platform" '.byPlatform[$p].id // ""' "$summary")"
    echo "${platform}-runtime-version=$(jq -r --arg p "$platform" '.byPlatform[$p].runtimeVersion // ""' "$summary")"
    echo "${platform}-manifest-url=$(jq -r --arg p "$platform" '.byPlatform[$p].manifestUrl // ""' "$summary")"
    echo "${platform}-deep-link=$(jq -r --arg p "$platform" '.byPlatform[$p].deepLink // ""' "$summary")"
  done
  echo "updates=$(jq -c . "$result")"
} >> "$GITHUB_OUTPUT"
{
  echo "### EAS update on channel \`$CHANNEL\`"
  echo
  echo "| Platform | Update | Group | Runtime version |"
  echo "| --- | --- | --- | --- |"
  jq -r '.byPlatform[] | "| \(.platform) | `\(.id)` | `\(.group)` | `\(.runtimeVersion)` |"' "$summary"
} >> "$GITHUB_STEP_SUMMARY"
jq -r '.byPlatform[] | "Published \(.platform) update \(.id) (group \(.group), runtime \(.runtimeVersion)) to branch \(.branch)."' "$summary"
