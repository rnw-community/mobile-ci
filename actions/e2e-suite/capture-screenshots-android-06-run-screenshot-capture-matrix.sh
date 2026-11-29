#!/usr/bin/env bash
set -euo pipefail
case "$STATUS_BAR_OVERRIDE" in
  true|false) ;;
  *) echo "::error::status-bar-override must be 'true' or 'false'."; exit 1 ;;
esac

maestro_config_args=()
if [ -n "$MAESTRO_CONFIG" ]; then
  test -f "$MAESTRO_CONFIG" || { echo "::error::maestro-config '$MAESTRO_CONFIG' is not a file."; exit 1; }
  case "$MAESTRO_CONFIG" in
    /*) ;;
    *) MAESTRO_CONFIG="$PWD/$MAESTRO_CONFIG" ;;
  esac
  maestro_config_args=(--config "$MAESTRO_CONFIG")
fi

maestro_env_args=()
if [ -n "$MAESTRO_ENV" ]; then
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    case "$line" in
      *=*) ;;
      *)
        echo "::error::maestro-env line '$line' is missing '='; expected KEY=VALUE."
        exit 1
        ;;
    esac
    name="${line%%=*}"
    case "$name" in
      ''|[!A-Za-z_]*)
        echo "::error::maestro-env variable name '$name' must match ^[A-Za-z_][A-Za-z0-9_]*\$."
        exit 1
        ;;
    esac
    case "$name" in
      *[!A-Za-z0-9_]*)
        echo "::error::maestro-env variable name '$name' must match ^[A-Za-z_][A-Za-z0-9_]*\$."
        exit 1
        ;;
    esac
    case "$name" in
      APP_ID|LOCALE|APPEARANCE)
        echo "::error::maestro-env cannot define '$name'; it is always passed by this action and an override would be order-dependent. Use locale-env for per-locale values instead."
        exit 1
        ;;
    esac
    maestro_env_args+=(-e "$line")
  done <<< "$MAESTRO_ENV"
fi

if [ -n "$LOCALE_ENV_JSON" ]; then
  jq empty <<< "$LOCALE_ENV_JSON" 2>/dev/null || { echo "::error::locale-env is not valid JSON."; exit 1; }
  if [ "$(jq 'type' <<< "$LOCALE_ENV_JSON")" != '"object"' ]; then
    echo "::error::locale-env must be a JSON object mapping locale identifiers to env objects."
    exit 1
  fi
  bad_locale_env=$(jq -r '
      [to_entries[]
       | .key as $l
       | select((.value | type) != "object")
       | $l]
      | join(", ")
  ' <<< "$LOCALE_ENV_JSON")
  if [ -n "$bad_locale_env" ]; then
    echo "::error::locale-env values must be objects of KEY=VALUE pairs; offending locales: $bad_locale_env"
    exit 1
  fi
  bad_locale_env=$(jq -r '
      [to_entries[]
       | .key as $l
       | .value
       | to_entries[]
       | select(
           ((.key | test("^[A-Za-z_][A-Za-z0-9_]*$")) | not) or
           (.key == "APP_ID" or .key == "LOCALE" or .key == "APPEARANCE") or
           ((.value | type) != "string") or
           ((.value | test("[\\n\\t\\r]")))
       )
       | "\($l).\(.key)"]
      | join(", ")
  ' <<< "$LOCALE_ENV_JSON")
  if [ -n "$bad_locale_env" ]; then
    echo "::error::locale-env entries must have names matching ^[A-Za-z_][A-Za-z0-9_]*\$, string values without newline/tab, and none of the reserved names APP_ID/LOCALE/APPEARANCE (always passed by this action); offending entries: $bad_locale_env"
    exit 1
  fi
fi

locales_list=$(printf '%s' "$CAPTURE_LOCALES" | tr ',\n\t' '   ')
appearances_list=$(printf '%s' "$CAPTURE_APPEARANCES" | tr ',\n\t' '   ')
IFS=' ' read -r -a locales_arr <<< "$locales_list"
IFS=' ' read -r -a appearances_arr <<< "$appearances_list"
if [ "${#locales_arr[@]}" -eq 0 ]; then
  echo "::error::locales resolved to an empty list."
  exit 1
fi
if [ "${#appearances_arr[@]}" -eq 0 ]; then
  echo "::error::appearances resolved to an empty list."
  exit 1
fi
# locale becomes a raw output path segment below - reject anything
# that could traverse out of that layout instead of writing
# wherever it resolves to.
for locale in "${locales_arr[@]}"; do
  case "$locale" in
    *[!A-Za-z0-9_-]*|'')
      echo "::error::locale '$locale' must be a non-empty path-safe segment matching ^[A-Za-z0-9_-]+\$."
      exit 1
      ;;
  esac
done

# Per-locale env contract: every flow-backed scene of this locale's
# cells gets the global maestro-env pairs followed by this locale's
# own pairs (Maestro's last -e wins), so a manifest can vary inputs
# like LOCALE_IDENTIFIER per locale inside one capture job.
locale_env_args_for() {
  if [ -n "$LOCALE_ENV_JSON" ]; then
    jq -r --arg l "$1" 'select(has($l)) | .[$l] | to_entries[] | "-e", "\(.key)=\(.value)"' <<< "$LOCALE_ENV_JSON"
  fi
}
build_cell_env_args() {
  cell_env_args=()
  if [ "${#maestro_env_args[@]}" -gt 0 ]; then
    cell_env_args+=("${maestro_env_args[@]}")
  fi
  local arg
  while IFS= read -r arg; do
    [ -z "$arg" ] && continue
    cell_env_args+=("$arg")
  done < <(locale_env_args_for "$1")
}
if [ -n "$LOCALE_ENV_JSON" ]; then
  while IFS= read -r env_locale; do
    [ -z "$env_locale" ] && continue
    found=''
    for locale in "${locales_arr[@]}"; do
      if [ "$env_locale" = "$locale" ]; then
        found=1
        break
      fi
    done
    if [ -z "$found" ]; then
      echo "::error::locale-env has key '$env_locale' that is not among locales ($locales_list)."
      exit 1
    fi
  done < <(jq -r 'keys[]' <<< "$LOCALE_ENV_JSON")
fi

scene_count_total=$(jq 'length' <<< "$SCENES_JSON")
sel_names=()
sel_deeplinks=()
sel_flows=()
sel_settles=()
sel_locale_filters=()
sel_appearance_filters=()
i=0
while [ "$i" -lt "$scene_count_total" ]; do
  scene=$(jq -c ".[$i]" <<< "$SCENES_JSON")
  if [ "$(jq -r 'if has("platforms") then ((.platforms | index("android")) != null) else true end' <<< "$scene")" = 'true' ]; then
    sel_names+=("$(jq -r '.name' <<< "$scene")")
    sel_deeplinks+=("$(jq -r '.deepLink // ""' <<< "$scene")")
    sel_flows+=("$(jq -r '.flow // ""' <<< "$scene")")
    sel_settles+=("$(jq -r 'if has("settleSeconds") then .settleSeconds else -1 end' <<< "$scene")")
    sel_locale_filters+=("$(jq -r '(.locales // []) | join(",")' <<< "$scene")")
    sel_appearance_filters+=("$(jq -r '(.appearances // []) | join(",")' <<< "$scene")")
  fi
  i=$((i + 1))
done
if [ "${#sel_names[@]}" -eq 0 ]; then
  echo "::error::no scene in scenes applies to platform 'android'."
  exit 1
fi
printf 'Selected android scene list (%s total): %s\n' "${#sel_names[@]}" "${sel_names[*]}"

in_filter() {
  case ",$2," in
    ,,) return 0 ;;
    *",$1,"*) return 0 ;;
    *) return 1 ;;
  esac
}

apply_status_bar() {
  [ "$STATUS_BAR_OVERRIDE" = true ] || return 0
  adb -s "$ANDROID_SERIAL" shell settings put global sysui_demo_allowed 1 || return 1
  adb -s "$ANDROID_SERIAL" shell settings put global sysui_tuner_demo_on 1 || return 1
  local state attempt=0
  while [ "$attempt" -lt 10 ]; do
    state=$(adb -s "$ANDROID_SERIAL" shell dumpsys activity service com.android.systemui/.SystemUIService DemoModeController) || return 1
    if grep -q 'isDemoModeAllowed=true' <<EOF && grep -q 'isInDemoMode=true' <<EOF; then
$state
EOF
$state
EOF
      demo -e command clock -e hhmm 0941 || return 1
      demo -e command network -e wifi show -e level 4 -e fully true || return 1
      demo -e command network -e mobile show -e datatype none -e level 4 || return 1
      demo -e command battery -e level 100 -e plugged false || return 1
      demo -e command notifications -e visible false || return 1
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 1
  done
  echo "::error::SystemUI did not enter demo mode within 10 seconds; refusing an unchecked status bar. Set status-bar-override: 'false' for devices without demo support."
  printf '%s\n' "$state"
  return 1
}
demo() {
  adb -s "$ANDROID_SERIAL" shell am broadcast -a com.android.systemui.demo "$@" >/dev/null
}

capture_deeplink_cell() {
  local deep_link="$1" settle="$2" final_path="$3" launch_output
  if ! launch_output=$(adb -s "$ANDROID_SERIAL" shell am start -W -a android.intent.action.VIEW -d "$deep_link" "$APP_ID" 2>&1); then
    printf '%s\n' "$launch_output"
    echo "'am start' failed for deep link '$deep_link'."
    return 1
  fi
  printf '%s\n' "$launch_output"
  if grep -qE '^(Error|Exception|java\.lang\.)' <<EOF; then
$launch_output
EOF
    echo "Deep-link launch for '$deep_link' reported an error."
    return 1
  fi
  sleep "$settle"
  if ! adb -s "$ANDROID_SERIAL" exec-out screencap -p > "$final_path"; then
    echo "'screencap' failed for '$final_path'."
    return 1
  fi
  if [ ! -s "$final_path" ]; then
    echo "'screencap' produced an empty file at '$final_path'."
    return 1
  fi
}

capture_flow_cell() {
  local flow_rel="$1" scene_name="$2" locale="$3" appearance="$4" final_path="$5"
  local scene_file="$SCREENSHOTS_DIR/$flow_rel"
  test -f "$scene_file" || { echo "::error::scene '$scene_name' flow '$flow_rel' does not exist under screenshots-dir '$SCREENSHOTS_DIR'."; exit 1; }
  case "$scene_file" in
    /*) ;;
    *) scene_file="$PWD/$scene_file" ;;
  esac
  local test_output_dir="$RUNNER_TEMP/screenshots-test-output/${locale}-${appearance}-${scene_name}"
  local shot_cwd="$test_output_dir/shot-cwd"
  rm -rf "$test_output_dir"
  mkdir -p "$shot_cwd"
  # Maestro resolves a relative takeScreenshot name against the
  # process CWD, not --test-output-dir (fleet-validated on 2.8.0),
  # so run it from a fresh per-cell scratch CWD and collect the PNG
  # from there. The flow path is passed absolute so it survives the
  # cd; flow-internal runFlow references are unaffected - Maestro
  # resolves those against the flow file, not the CWD.
  # The CLI nests one artifacts bundle per flow inside
  # --test-output-dir (TestDebugReporter.createFlowDir), so a
  # passing run's takeScreenshot output lands under
  # <test-output-dir>/<flow>/takeScreenshot/ (v2.8.0 source);
  # no-bundle mode writes relative to the maestro CWD. Both are
  # searched; the bundle's screenshots/ dir is NOT - it holds
  # Maestro's own step captures (final.png) even on a pass and
  # would double-count.
  (cd "$shot_cwd" && maestro test -e "APP_ID=$APP_ID" -e "LOCALE=$locale" -e "APPEARANCE=$appearance" ${cell_env_args[@]+"${cell_env_args[@]}"} ${maestro_config_args[@]+"${maestro_config_args[@]}"} --test-output-dir "$test_output_dir" "$scene_file") || return 1
  local shot_count=0 shot_file='' candidate
  while IFS= read -r -d '' candidate; do
    shot_count=$((shot_count + 1))
    shot_file="$candidate"
  done < <(find "$shot_cwd" -type f -name '*.png' -print0)
  while IFS= read -r -d '' candidate; do
    shot_count=$((shot_count + 1))
    shot_file="$candidate"
  done < <(find "$test_output_dir" -type f -path '*takeScreenshot/*.png' -not -path "$shot_cwd/*" -print0)
  if [ "$shot_count" -ne 1 ]; then
    echo "::error::scene-screenshot collection found $shot_count PNG(s) across the maestro CWD '$shot_cwd' and the '$test_output_dir' bundle takeScreenshot/ dirs; expected exactly 1 from a single takeScreenshot command."
    return 2
  fi
  mv "$shot_file" "$final_path"
}

summary_rows=()
overall_status=0
max_attempts=2

for locale in "${locales_arr[@]}"; do
  if ! adb -s "$ANDROID_SERIAL" shell cmd locale set-app-locales "$APP_ID" --user 0 --locales "$locale"; then
    echo "::error::'cmd locale set-app-locales' failed for app '$APP_ID', locale '$locale'."
    exit 1
  fi
  build_cell_env_args "$locale"
  for appearance in "${appearances_arr[@]}"; do
    case "$appearance" in
      light) night_mode=no ;;
      dark) night_mode=yes ;;
      *)
        echo "::error::appearance '$appearance' must be 'light' or 'dark'."
        exit 1
        ;;
    esac
    if ! adb -s "$ANDROID_SERIAL" shell cmd uimode night "$night_mode"; then
      echo "::error::'cmd uimode night $night_mode' failed."
      exit 1
    fi
    for idx in "${!sel_names[@]}"; do
      scene_name="${sel_names[$idx]}"
      deep_link="${sel_deeplinks[$idx]}"
      flow_rel="${sel_flows[$idx]}"
      scene_settle="${sel_settles[$idx]}"
      in_filter "$locale" "${sel_locale_filters[$idx]}" || continue
      in_filter "$appearance" "${sel_appearance_filters[$idx]}" || continue
      settle="$SETTLE_SECONDS"
      if [ "$scene_settle" -ge 0 ]; then
        settle="$scene_settle"
      fi
      final_path="$OUTPUT_DIR/raw/android/$DEVICE_SLUG/$locale/$appearance/${scene_name}.png"
      mkdir -p "$(dirname "$final_path")"
      start=$(date +%s)
      attempts=0
      status=failed
      adb -s "$ANDROID_SERIAL" shell am force-stop "$APP_ID"
      if [ -n "$SEED_COMMAND" ]; then
        if ! (
          export SCENE="$scene_name" LOCALE="$locale" APPEARANCE="$appearance" PLATFORM=android
          eval "$SEED_COMMAND"
        ); then
          echo "::error::seed-command failed for scene '$scene_name' (locale=$locale, appearance=$appearance); marking the cell failed without capture."
          status=seed-failed
        fi
      fi
      if [ "$status" != 'seed-failed' ]; then
        while [ "$attempts" -lt "$max_attempts" ]; do
          attempts=$((attempts + 1))
          if [ "$attempts" -gt 1 ]; then
            adb -s "$ANDROID_SERIAL" shell am force-stop "$APP_ID" || true
          fi
          if ! apply_status_bar; then
            echo "::error::Could not apply the demo status bar for '$scene_name' ($locale/$appearance)."
            exit 1
          fi
          if [ -n "$deep_link" ]; then
            capture_deeplink_cell "$deep_link" "$settle" "$final_path" && cell_rc=0 || cell_rc=$?
          else
            capture_flow_cell "$flow_rel" "$scene_name" "$locale" "$appearance" "$final_path" && cell_rc=0 || cell_rc=$?
          fi
          if [ "$cell_rc" -eq 0 ]; then
            status=passed
            break
          fi
          if [ "$cell_rc" -eq 2 ]; then
            break
          fi
        done
      fi
      end=$(date +%s)
      duration=$((end - start))
      if [ "$status" != 'passed' ]; then
        overall_status=1
      fi
      summary_rows+=("| $locale | $appearance | $scene_name | ${duration}s | $status | $attempts |")
    done
  done
done

{
  echo "### Screenshot capture timing (android/$DEVICE_SLUG)"
  echo "| Locale | Appearance | Scene | Duration | Status | Attempts |"
  echo "| --- | --- | --- | --- | --- | --- |"
  printf '%s\n' "${summary_rows[@]:-}"
} >> "$GITHUB_STEP_SUMMARY"

if [ "${#summary_rows[@]}" -eq 0 ]; then
  echo "::error::zero capture cells ran: the per-scene locales/appearances filters excluded every selected scene from the global locale/appearance matrix."
  exit 1
fi
exit "$overall_status"
