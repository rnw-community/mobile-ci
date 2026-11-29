#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
for value in "$SHARD_INDEX" "$SHARD_COUNT"; do
  if ! grep -qE '^[0-9]+$' <<EOF; then
$value
EOF
    echo "::error::shard-index and shard-count must be non-negative integers (got '$SHARD_INDEX'/'$SHARD_COUNT')."
    exit 1
  fi
done
if [ "$SHARD_COUNT" -lt 1 ]; then
  echo "::error::shard-count must be at least 1 (got '$SHARD_COUNT')."
  exit 1
fi
if [ "$SHARD_INDEX" -ge "$SHARD_COUNT" ]; then
  echo "::error::shard-index '$SHARD_INDEX' is out of range for shard-count '$SHARD_COUNT'."
  exit 1
fi

candidates=()
while IFS= read -r identifier; do
  [ -n "$identifier" ] || continue
  candidates+=("$identifier")
done <<< "$(printf '%s\n' "$ONLY_TESTING" | tr '[:blank:]' '\n')"

if [ "${#candidates[@]}" -eq 0 ]; then
  if [ "$SHARD_COUNT" -eq 1 ]; then
    echo 'Not sharded and no only-testing list; the whole scheme is tested.'
    printf 'only-testing<<ONLY_TESTING_EOF\nONLY_TESTING_EOF\n' >> "$GITHUB_OUTPUT"
    exit 0
  fi
  command -v jq >/dev/null 2>&1 || { echo "::error::'jq' is required to enumerate the tests to shard but is not on PATH."; exit 1; }
  # The .xctestrun was already resolved once, by the screen-capture
  # step; sharding is the caller that cannot continue without it.
  if [ -z "$XCTESTRUN" ]; then
    echo "::error::${XCTESTRUN_PROBLEM}"
    exit 1
  fi
  xctestrun="$XCTESTRUN"

  enumeration="${RUNNER_TEMP}/xcodebuild-test-enumeration-$$.json"
  rm -f "$enumeration"
  echo "Enumerating the individual tests declared by $xctestrun"
  if xcodebuild test-without-building \
      -xctestrun "$xctestrun" \
      -destination "platform=iOS Simulator,id=$DESTINATION_ID" \
      -enumerate-tests \
      -test-enumeration-style flat \
      -test-enumeration-format json \
      -test-enumeration-output-path "$enumeration" > /dev/null; then
    while IFS= read -r identifier; do
      [ -n "$identifier" ] || continue
      candidates+=("$identifier")
    done < <(jq -r '[.. | objects | .enabledTests? // empty | .[]? | .identifier? // empty] | unique | .[]' "$enumeration")
  else
    echo '::warning::xcodebuild -enumerate-tests failed; falling back to sharding by whole test target, which is coarser and fails when there are fewer targets than shards.'
  fi
  rm -f "$enumeration"

  if [ "${#candidates[@]}" -eq 0 ]; then
    echo "Falling back to the test targets declared by $xctestrun"
    while IFS= read -r target; do
      [ -n "$target" ] || continue
      candidates+=("$target")
    done < <(
      plutil -convert json -o - "$xctestrun" \
        | jq -r '[.TestConfigurations[]?.TestTargets[]?.BlueprintName] | unique | .[]'
    )
  fi
  if [ "${#candidates[@]}" -eq 0 ]; then
    echo "::error::Neither test enumeration nor '$xctestrun' yielded a single test identifier; there is nothing to shard."
    exit 1
  fi
fi

selected=()
index=0
for identifier in "${candidates[@]}"; do
  if [ "$((index % 10#$SHARD_COUNT))" -eq "$((10#$SHARD_INDEX))" ]; then
    selected+=("$identifier")
  fi
  index=$((index + 1))
done
if [ "${#selected[@]}" -eq 0 ]; then
  echo "::error::Shard ${SHARD_INDEX}/${SHARD_COUNT} selected none of the ${#candidates[@]} test identifier(s); reduce shard-count so every shard has work instead of shipping a green empty run."
  exit 1
fi
echo "Shard ${SHARD_INDEX}/${SHARD_COUNT} runs ${#selected[@]} of ${#candidates[@]} test identifier(s):"
printf '  %s\n' "${selected[@]}"
{
  printf 'only-testing<<ONLY_TESTING_EOF\n'
  printf '%s\n' "${selected[@]}"
  printf 'ONLY_TESTING_EOF\n'
} >> "$GITHUB_OUTPUT"
