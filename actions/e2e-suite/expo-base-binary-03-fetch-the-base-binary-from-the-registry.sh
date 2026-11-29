#!/usr/bin/env bash
set -euo pipefail
error_file="$RUNNER_TEMP/expo-base-binary-fetch.$$.err"
status=0
oras manifest fetch "$REFERENCE" > /dev/null 2> "$error_file" || status=$?
if [ "$status" -ne 0 ]; then
  if grep -qiE 'not found|NAME_UNKNOWN|MANIFEST_UNKNOWN|404' "$error_file"; then
    {
      echo "found=false"
      echo "path="
      echo "source=none"
    } >> "$GITHUB_OUTPUT"
    echo "::notice::No base binary published at $REFERENCE yet; this build has to produce one."
    rm -f "$error_file"
    exit 0
  fi
  echo "::error::Could not determine whether $REFERENCE exists (oras exited $status). An unreadable registry is not an absent base."
  cat "$error_file" >&2
  rm -f "$error_file"
  exit 1
fi
rm -f "$error_file"

if [ "${METADATA_ONLY:-false}" = 'true' ]; then
  {
    echo "found=true"
    echo "path="
    echo "source=ghcr"
  } >> "$GITHUB_OUTPUT"
  echo "The base binary $REFERENCE exists; nothing is pulled because this caller only asks whether it does."
  exit 0
fi

scratch="$RUNNER_TEMP/expo-base-binary-pull.$$"
rm -rf "$scratch"
mkdir -p "$scratch"
oras pull "$REFERENCE" --output "$scratch"
pulled=$(find "$scratch" -type f | LC_ALL=C sort | head -1)
if [ -z "$pulled" ]; then
  echo "::error::$REFERENCE exists but pulled no file; a base that cannot be read is not a base."
  rm -rf "$scratch"
  exit 1
fi
mkdir -p "$DESTINATION"
base_path="$DESTINATION/$(basename "$pulled")"
cp "$pulled" "$base_path"
rm -rf "$scratch"
{
  echo "found=true"
  echo "path=$base_path"
  echo "source=ghcr"
} >> "$GITHUB_OUTPUT"
echo "Pulled the base binary $REFERENCE into $base_path."
