#!/usr/bin/env bash
set -euo pipefail
case "$ORIENTATION" in
  portrait) ;;
  landscape)
    command -v sips >/dev/null 2>&1 || { echo "::error::'sips' is required to bake the 90-degree rotation for orientation=landscape but is not on PATH."; exit 1; }
    ;;
  *)
    echo "::error::orientation '$ORIENTATION' must be 'portrait' or 'landscape'."
    exit 1
    ;;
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
# locale becomes a raw output path segment below
# (raw/ios/<device-slug>/<locale>/<appearance>/<scene>.png) - reject
# anything that could traverse out of that layout (e.g. a locale
# containing '/' or '..') instead of writing wherever it resolves to.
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

set_app_locale_prefs() {
  # OS-level locale (best-effort, authoritative only for apps that
  # read the system locale, e.g. via NSLocale/react-native-localize
  # rather than an in-app language switcher): writes the app's own
  # AppleLanguages/AppleLocale preferences before it is next
  # launched by a scene below. An app with an in-app language
  # switcher still needs its flows to read ${LOCALE} directly (see
  # screenshots-dir's documented apply-language convention) - this
  # write is not reverted, since a fresh app-id-scoped preference
  # domain on a throwaway CI simulator does not need resetting.
  if ! xcrun simctl spawn "$SIMULATOR_UDID" defaults write "$APP_ID" AppleLanguages -array "$1" 2>/dev/null; then
    echo "::warning::Could not set the OS-level AppleLanguages preference for '$APP_ID' to '$1'; continuing with in-flow \${LOCALE} handling only."
  fi
  if ! xcrun simctl spawn "$SIMULATOR_UDID" defaults write "$APP_ID" AppleLocale -string "$1" 2>/dev/null; then
    echo "::warning::Could not set the OS-level AppleLocale preference for '$APP_ID' to '$1'; continuing with in-flow \${LOCALE} handling only."
  fi
}

apply_appearance() {
  case "$1" in
    light|dark) ;;
    *)
      echo "::error::appearance '$1' must be 'light' or 'dark' (the only two values 'xcrun simctl ui appearance' accepts)."
      exit 1
      ;;
  esac
  # OS-level appearance is authoritative for any app following
  # the system light/dark setting; -e APPEARANCE=<value> is still
  # passed to every flow-backed scene below for apps with an
  # in-app theme switch instead (see screenshots-dir's documented
  # apply-appearance convention).
  if ! xcrun simctl ui "$SIMULATOR_UDID" appearance "$1"; then
    echo "::error::'xcrun simctl ui $SIMULATOR_UDID appearance $1' failed."
    exit 1
  fi
}

summary_rows=()
overall_status=0
max_attempts=2

if [ -z "$SCENES_JSON" ]; then
  test -d "$SCREENSHOTS_DIR" || { echo "::error::screenshots-dir '$SCREENSHOTS_DIR' is not a directory."; exit 1; }
  # Scenes are top-level-only (no -maxdepth override, unlike
  # run-maestro-ios's configurable flows-max-depth): screenshot
  # scenes are always a flat, numbered convention, and subflows
  # (apply-language, apply-appearance, reset-app, ...) always live in
  # subdirectories that must never be swept into the capture matrix.
  find_cmd=(find "$SCREENSHOTS_DIR" -maxdepth 1 -type f)
  IFS=' ' read -r -a name_patterns <<< "$SCENES_NAME_PATTERN"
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
  done < <(printf '%s\n' "$SCENES_EXCLUDE_PATTERN" | tr ',' '\n')
  scenes=()
  while IFS= read -r scene_file; do
    scenes+=("$scene_file")
  done < <("${find_cmd[@]}" | sort)
  if [ "${#scenes[@]}" -eq 0 ]; then
    echo "::error::No scenes matching '$SCENES_NAME_PATTERN' found under screenshots-dir '$SCREENSHOTS_DIR'."
    exit 1
  fi
  printf 'Resolved scene list (%s total):\n%s\n' "${#scenes[@]}" "${scenes[*]}"

  scene_name_of() {
    local base name
    base=$(basename "$1")
    base=${base%.flow.yaml}
    name=$(printf '%s' "$base" | sed -E 's/^[0-9]+\.(.+)$/\1/')
    if [ "$name" = "$base" ]; then
      echo "::error::scene file '$1' does not match the '<number>.<name>.flow.yaml' convention; cannot derive a scene name." >&2
      return 1
    fi
    printf '%s' "$name"
  }

  # Two scene files that share a derived name after the numeric
  # prefix is stripped (e.g. 01.home.flow.yaml and 02.home.flow.yaml)
  # would otherwise silently overwrite each other's output at the
  # same final_path below - resolve every scene name up front and
  # fail closed on a collision instead of losing a screenshot.
  scene_names=()
  for scene_file in "${scenes[@]}"; do
    scene_names+=("$(scene_name_of "$scene_file")")
  done
  duplicate_scene_names=$(printf '%s\n' "${scene_names[@]}" | sort | uniq -d)
  if [ -n "$duplicate_scene_names" ]; then
    echo "::error::Multiple scene files derive the same scene name, which would overwrite each other's output: $(printf '%s' "$duplicate_scene_names" | tr '\n' ' ')"
    exit 1
  fi

  for locale in "${locales_arr[@]}"; do
    set_app_locale_prefs "$locale"
    build_cell_env_args "$locale"

    for appearance in "${appearances_arr[@]}"; do
      apply_appearance "$appearance"

      for scene_file in "${scenes[@]}"; do
        scene_name="$(scene_name_of "$scene_file")"
        case "$scene_file" in
          /*) scene_file_abs="$scene_file" ;;
          *) scene_file_abs="$PWD/$scene_file" ;;
        esac
        test_output_dir="$RUNNER_TEMP/screenshots-test-output/${locale}-${appearance}-${scene_name}"
        shot_cwd="$test_output_dir/shot-cwd"
        start=$(date +%s)
        attempts=0
        status=failed
        while [ "$attempts" -lt "$max_attempts" ]; do
          attempts=$((attempts + 1))
          rm -rf "$test_output_dir"
          mkdir -p "$shot_cwd"
          # Maestro resolves a relative takeScreenshot name against
          # the process CWD, not --test-output-dir (fleet-validated
          # on 2.8.0), so run it from a fresh per-cell scratch CWD
          # and collect the PNG from there. The flow path is passed
          # absolute so it survives the cd; flow-internal runFlow
          # references are unaffected - Maestro resolves those
          # against the flow file, not the CWD.
          # The CLI nests one artifacts bundle per flow inside
          # --test-output-dir (TestDebugReporter.createFlowDir), so a
          # passing run's takeScreenshot output lands under
          # <test-output-dir>/<flow>/takeScreenshot/ (v2.8.0 source);
          # no-bundle mode writes relative to the maestro CWD. Both
          # are searched; the bundle's screenshots/ dir is NOT - it
          # holds Maestro's own step captures (final.png) even on a
          # pass and would double-count.
          if (cd "$shot_cwd" && maestro --device "$SIMULATOR_UDID" test -e "APP_ID=$APP_ID" -e "LOCALE=$locale" -e "APPEARANCE=$appearance" ${cell_env_args[@]+"${cell_env_args[@]}"} ${maestro_config_args[@]+"${maestro_config_args[@]}"} --test-output-dir "$test_output_dir" "$scene_file_abs"); then
            status=passed
            break
          fi
        done
        end=$(date +%s)
        duration=$((end - start))

        if [ "$status" = "passed" ]; then
          shot_count=0 shot_file=''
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
            status=failed
          else
            final_path="$OUTPUT_DIR/raw/ios/$DEVICE_SLUG/$locale/$appearance/${scene_name}.png"
            mkdir -p "$(dirname "$final_path")"
            mv "$shot_file" "$final_path"
            if [ "$ORIENTATION" = "landscape" ]; then
              sips --rotate 90 "$final_path" >/dev/null
            fi
          fi
        fi

        if [ "$status" != "passed" ]; then
          overall_status=1
        fi
        summary_rows+=("| $locale | $appearance | $(basename "$scene_file") | ${duration}s | $status | $attempts |")
      done
    done
  done
else
  scene_count_total=$(jq 'length' <<< "$SCENES_JSON")
  sel_names=()
  sel_deeplinks=()
  sel_flows=()
  sel_settles=()
  sel_ready_selectors=()
  sel_locale_filters=()
  sel_appearance_filters=()
  i=0
  while [ "$i" -lt "$scene_count_total" ]; do
    scene=$(jq -c ".[$i]" <<< "$SCENES_JSON")
    if [ "$(jq -r 'if has("platforms") then ((.platforms | index("ios")) != null) else true end' <<< "$scene")" = 'true' ]; then
      sel_names+=("$(jq -r '.name' <<< "$scene")")
      sel_deeplinks+=("$(jq -r '.deepLink // ""' <<< "$scene")")
      sel_flows+=("$(jq -r '.flow // ""' <<< "$scene")")
      sel_settles+=("$(jq -r 'if has("settleSeconds") then .settleSeconds else -1 end' <<< "$scene")")
      sel_ready_selectors+=("$(jq -c '.readySelector // ""' <<< "$scene")")
      sel_locale_filters+=("$(jq -r '(.locales // []) | join(",")' <<< "$scene")")
      sel_appearance_filters+=("$(jq -r '(.appearances // []) | join(",")' <<< "$scene")")
    fi
    i=$((i + 1))
  done
  if [ "${#sel_names[@]}" -eq 0 ]; then
    echo "::error::no scene in scenes applies to platform 'ios'."
    exit 1
  fi
  printf 'Selected ios scene list (%s total): %s\n' "${#sel_names[@]}" "${sel_names[*]}"

  in_filter() {
    case ",$2," in
      ,,) return 0 ;;
      *",$1,"*) return 0 ;;
      *) return 1 ;;
    esac
  }

  # SpringBoard answers a `simctl openurl` deep link with an
  # "Open in <app>?" confirmation sheet on newer iOS runtimes, drawn
  # over the home screen with the target app deactivated behind it -
  # so a screencap taken while it is up is a picture of SpringBoard,
  # not of the app, and nothing in `simctl` reports which bundle is
  # frontmost. Maestro (already this action's e2e driver) taps the
  # sheet away; approving it is a persistent per-simulator choice,
  # so after the first cell that tap is a no-op.
  #
  # Dismissing the sheet is necessary but not sufficient: the sheet
  # being absent is also true of a bare home screen, so
  # assertNotVisible alone passes on a cell where the app never came
  # forward at all and a SpringBoard PNG ships as a store
  # screenshot. Each deep-link scene therefore names a readySelector
  # that must become visible before the screencap, which is the only
  # positive evidence available that the app, and the right scene
  # inside it, owns the screen.
  yaml_single_quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"
  }

  if [ "$HAS_DEEPLINK" = 'true' ]; then
    test -n "$DEEPLINK_CONFIRM_TITLE" || { echo "::error::deeplink-confirm-title is empty; deep-link scenes need a pattern matching the iOS open-confirmation sheet title to dismiss and assert against."; exit 1; }
    test -n "$DEEPLINK_CONFIRM_BUTTON" || { echo "::error::deeplink-confirm-button is empty; deep-link scenes need the confirm button label of the iOS open-confirmation sheet."; exit 1; }
    command -v maestro >/dev/null 2>&1 || { echo "::error::'maestro' is required to dismiss and assert the iOS open-confirmation sheet for deep-link scenes but is not on PATH."; exit 1; }
    device_language=$(xcrun simctl spawn "$SIMULATOR_UDID" defaults read -g AppleLanguages 2>/dev/null | tr -d '[:space:]"()' | cut -d, -f1 || true)
    case "${device_language:-en}" in
      en|en-*|en_*) ;;
      *)
        if [ "$DEEPLINK_CONFIRM_TITLE" = 'Open in .*\?' ] || [ "$DEEPLINK_CONFIRM_BUTTON" = 'Open' ]; then
          echo "::error::simulator '$SIMULATOR_UDID' runs in language '$device_language', but deeplink-confirm-title and/or deeplink-confirm-button are still their English defaults. SpringBoard localises the deep-link open-confirmation sheet to the simulator's own language, so an English default would neither dismiss nor detect it and a deep-link capture could silently be a screenshot of that sheet. A simulator that already carries a persisted approval would not exercise the button at all, so both are rejected up front rather than on first use. Set both inputs to the '$device_language' strings, or provision this simulator in English."
          exit 1
        fi
        ;;
    esac
  fi

  write_deeplink_ready_flow() {
    local ready_json="$1" timeout_ms="$2" out_file="$3"
    mkdir -p "$(dirname "$out_file")"
    {
      printf 'appId: %s\n' "$(yaml_single_quote "$APP_ID")"
      printf -- '---\n'
      printf -- '- runFlow:\n'
      printf '    when:\n'
      printf '      visible: %s\n' "$(yaml_single_quote "$DEEPLINK_CONFIRM_TITLE")"
      printf '    commands:\n'
      printf -- '      - tapOn: %s\n' "$(yaml_single_quote "$DEEPLINK_CONFIRM_BUTTON")"
      printf -- '      - waitForAnimationToEnd\n'
      printf -- '- assertNotVisible: %s\n' "$(yaml_single_quote "$DEEPLINK_CONFIRM_TITLE")"
      printf -- '- extendedWaitUntil:\n'
      if [ "$(jq -r 'type' <<< "$ready_json")" = 'object' ]; then
        printf '    visible:\n'
        printf '      id: %s\n' "$(yaml_single_quote "$(jq -r '.id' <<< "$ready_json")")"
      else
        printf '    visible: %s\n' "$(yaml_single_quote "$(jq -r '.' <<< "$ready_json")")"
      fi
      printf '    timeout: %s\n' "$timeout_ms"
    } > "$out_file"
  }

  assert_app_foreground_ready() {
    local scene_name="$1" locale="$2" appearance="$3" ready_json="$4" timeout_ms="$5"
    local probe_dir="$RUNNER_TEMP/screenshots-deeplink-confirm/${locale}-${appearance}-${scene_name}"
    local ready_flow="$probe_dir/confirm.flow.yaml"
    rm -rf "$probe_dir"
    mkdir -p "$probe_dir/cwd"
    write_deeplink_ready_flow "$ready_json" "$timeout_ms" "$ready_flow"
    printf 'Generated iOS foreground-readiness flow for scene %s (locale=%s, appearance=%s):\n' "$scene_name" "$locale" "$appearance"
    cat "$ready_flow"
    if (cd "$probe_dir/cwd" && maestro --device "$SIMULATOR_UDID" test --test-output-dir "$probe_dir/output" "$ready_flow"); then
      return 0
    fi
    echo "Scene '$scene_name' (locale=$locale, appearance=$appearance) was not ready to capture after the deep link settled: either the iOS open-confirmation sheet matching '$DEEPLINK_CONFIRM_TITLE' was still up, or the scene's readySelector never became visible within ${timeout_ms}ms - the app was not foreground or the scene did not render. No screenshot was taken."
    return 1
  }

  capture_deeplink_cell() {
    local deep_link="$1" settle="$2" locale="$3" appearance="$4" scene_name="$5" final_path="$6" ready_json="$7"
    if ! xcrun simctl launch "$SIMULATOR_UDID" "$APP_ID" -AppleLanguages "(\"$locale\")" -AppleLocale "$locale"; then
      echo "'simctl launch' failed for '$APP_ID' (locale=$locale)."
      return 1
    fi
    sleep "$((10#$LAUNCH_SETTLE_SECONDS))"
    if ! xcrun simctl openurl "$SIMULATOR_UDID" "$deep_link"; then
      echo "'simctl openurl' failed for deep link '$deep_link'."
      return 1
    fi
    sleep "$settle"
    local ready_timeout_ms=$((10#$settle * 1000))
    if [ "$ready_timeout_ms" -lt 5000 ]; then
      ready_timeout_ms=5000
    fi
    assert_app_foreground_ready "$scene_name" "$locale" "$appearance" "$ready_json" "$ready_timeout_ms" || return 1
    if ! xcrun simctl io "$SIMULATOR_UDID" screenshot "$final_path"; then
      echo "'simctl io screenshot' failed for '$final_path'."
      return 1
    fi
    if [ "$ORIENTATION" = "landscape" ]; then
      sips --rotate 90 "$final_path" >/dev/null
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
    # Same scratch-CWD / single-takeScreenshot contract as the
    # flow-discovery loop above: Maestro writes a relative
    # takeScreenshot name into the process CWD, not
    # --test-output-dir, so run from a fresh per-cell scratch CWD
    # (absolute flow path; runFlow references resolve against the
    # flow file, not the CWD) and collect from the union of the
    # scratch CWD and the forward-compat takeScreenshot/ layout.
    (cd "$shot_cwd" && maestro --device "$SIMULATOR_UDID" test -e "APP_ID=$APP_ID" -e "LOCALE=$locale" -e "APPEARANCE=$appearance" ${cell_env_args[@]+"${cell_env_args[@]}"} ${maestro_config_args[@]+"${maestro_config_args[@]}"} --test-output-dir "$test_output_dir" "$scene_file") || return 1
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
    if [ "$ORIENTATION" = "landscape" ]; then
      sips --rotate 90 "$final_path" >/dev/null
    fi
  }

  for locale in "${locales_arr[@]}"; do
    set_app_locale_prefs "$locale"
    build_cell_env_args "$locale"

    for appearance in "${appearances_arr[@]}"; do
      apply_appearance "$appearance"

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
        final_path="$OUTPUT_DIR/raw/ios/$DEVICE_SLUG/$locale/$appearance/${scene_name}.png"
        mkdir -p "$(dirname "$final_path")"
        start=$(date +%s)
        attempts=0
        status=failed
        xcrun simctl terminate "$SIMULATOR_UDID" "$APP_ID" 2>/dev/null || true
        if [ -n "$SEED_COMMAND" ]; then
          if ! (
            export SCENE="$scene_name" LOCALE="$locale" APPEARANCE="$appearance" PLATFORM=ios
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
              xcrun simctl terminate "$SIMULATOR_UDID" "$APP_ID" 2>/dev/null || true
            fi
            if [ -n "$deep_link" ]; then
              capture_deeplink_cell "$deep_link" "$settle" "$locale" "$appearance" "$scene_name" "$final_path" "${sel_ready_selectors[$idx]}" && cell_rc=0 || cell_rc=$?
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
          echo "::error::capture cell failed (status '$status') for scene '$scene_name' (locale=$locale, appearance=$appearance) after $attempts attempt(s); see the failing command's output above. No screenshot was written to '$final_path'."
          overall_status=1
        fi
        summary_rows+=("| $locale | $appearance | $scene_name | ${duration}s | $status | $attempts |")
      done
    done
  done
fi

{
  echo "### Screenshot capture timing ($DEVICE_SLUG)"
  echo "| Locale | Appearance | Scene | Duration | Status | Attempts |"
  echo "| --- | --- | --- | --- | --- | --- |"
  printf '%s\n' "${summary_rows[@]:-}"
} >> "$GITHUB_STEP_SUMMARY"

if [ "${#summary_rows[@]}" -eq 0 ]; then
  echo "::error::zero capture cells ran: the per-scene locales/appearances filters excluded every selected scene from the global locale/appearance matrix."
  exit 1
fi
exit "$overall_status"
