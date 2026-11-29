#!/usr/bin/env bash
set -euo pipefail
case "$PLATFORM" in
  ios|android) ;;
  *) echo "::error::Unsupported platform '$PLATFORM'; expected 'ios' or 'android'."; exit 1 ;;
esac
if [ -z "$API_KEY" ]; then
  echo "::error::The Device Cloud API key is empty. Pass it as the calling workflow's device-cloud-api-key secret; the device-cloud driver never runs unauthenticated."
  exit 1
fi
if ! grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' <<EOF; then
$CLI_VERSION
EOF
  echo "::error::cli-version '$CLI_VERSION' must be an exact X.Y.Z version; a range would let the CLI change under a pinned workflow."
  exit 1
fi
case "$RETRIES" in
  ''|*[!0-9]*|0[0-9]*) echo "::error::retries '$RETRIES' must be a non-negative integer without leading zeros."; exit 1 ;;
esac
case "$FLOWS_MAX_DEPTH" in
  ''|*[!0-9]*|0[0-9]*) echo "::error::flows-max-depth '$FLOWS_MAX_DEPTH' must be a non-negative integer without leading zeros."; exit 1 ;;
esac
case "$JUNIT_REPORT" in
  true|false) ;;
  *) echo "::error::junit-report must be 'true' or 'false'; got '$JUNIT_REPORT'."; exit 1 ;;
esac
case "$PLATFORM:$APP_PATH" in
  android:*.apk)
    test -f "$APP_PATH" || { echo "::error::app-path '$APP_PATH' is not a file."; exit 1; } ;;
  ios:*.app)
    test -d "$APP_PATH" || { echo "::error::app-path '$APP_PATH' is not an .app directory."; exit 1; } ;;
  ios:*.zip|ios:*.tar.gz)
    test -f "$APP_PATH" || { echo "::error::app-path '$APP_PATH' is not a file."; exit 1; } ;;
  *)
    echo "::error::app-path '$APP_PATH' is not an app Device Cloud takes for $PLATFORM (.apk on android; .app, .zip or .tar.gz on ios)."
    exit 1
    ;;
esac
test -d "$FLOWS_DIR" || { echo "::error::flows-dir '$FLOWS_DIR' is not a directory."; exit 1; }

find_cmd=(find "$FLOWS_DIR")
if [ "$FLOWS_MAX_DEPTH" != '0' ]; then
  find_cmd+=(-maxdepth "$FLOWS_MAX_DEPTH")
fi
find_cmd+=(-type f)
IFS=' ' read -r -a name_patterns <<< "$FLOWS_NAME_PATTERN"
name_args=('(')
for i in "${!name_patterns[@]}"; do
  if [ "$i" -gt 0 ]; then
    name_args+=(-o)
  fi
  name_args+=(-name "${name_patterns[$i]}")
done
name_args+=(')')
find_cmd+=("${name_args[@]}")
while IFS= read -r exclude_glob; do
  exclude_glob="${exclude_glob#"${exclude_glob%%[![:space:]]*}"}"
  exclude_glob="${exclude_glob%"${exclude_glob##*[![:space:]]}"}"
  [ -z "$exclude_glob" ] || find_cmd+=(! -name "$exclude_glob")
done < <(printf '%s\n' "$FLOWS_EXCLUDE_PATTERN" | tr ',' '\n')
flows=()
while IFS= read -r flow; do
  flows+=("$flow")
done < <("${find_cmd[@]}" | sort)
if [ "${#flows[@]}" -eq 0 ]; then
  echo "::error::No flows matching '$FLOWS_NAME_PATTERN' found under flows-dir '$FLOWS_DIR' (flows-max-depth=$FLOWS_MAX_DEPTH)."
  exit 1
fi

work="$RUNNER_TEMP/device-cloud-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-$$"
mkdir -p "$work"
config="$work/config.yaml"
if [ -n "$MAESTRO_CONFIG" ]; then
  test -f "$MAESTRO_CONFIG" || { echo "::error::maestro-config '$MAESTRO_CONFIG' is not a file."; exit 1; }
  if grep -qE '^flows[[:space:]]*:' "$MAESTRO_CONFIG"; then
    echo "::error::maestro-config '$MAESTRO_CONFIG' sets its own top-level flows:, which would override the flows-dir/flows-name-pattern selection on Device Cloud only. Drop it from the config and select flows with the workflow's inputs."
    exit 1
  fi
  cat "$MAESTRO_CONFIG" > "$config"
  [ -z "$(tail -c 1 "$config")" ] || printf '\n' >> "$config"
else
  : > "$config"
fi
echo 'flows:' >> "$config"
for flow in "${flows[@]}"; do
  rel="${flow#"$FLOWS_DIR"}"
  rel="${rel#/}"
  case "$rel" in
    *[][*?{}\\\"]*)
      echo "::error::Flow '$rel' has a glob or quote character in its path; Device Cloud selects flows by glob, so it cannot be named exactly."
      exit 1
      ;;
  esac
  printf '  - "%s"\n' "$rel" >> "$config"
done
printf 'Device Cloud flow selection (%s):\n' "${#flows[@]}"
printf '  %s\n' "${flows[@]}"
{
  echo "work=$work"
  echo "config=$config"
  echo "count=${#flows[@]}"
} >> "$GITHUB_OUTPUT"
