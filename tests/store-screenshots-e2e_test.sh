#!/usr/bin/env bash
# shellcheck disable=SC2016 # the expected values are literal ${{ }} expressions.
# store-screenshots' simlock capture: a consumer's tester-army e2e project captures
# the iOS or Android cells from a Linux runner against simlock. The manifest validation
# must refuse what the capture would silently drop (flow scenes, a seed hook,
# Android in the same call, landscape), the plan must hold exactly the cells, at
# raw/<platform>/<slug>/<locale>/<appearance>/<scene>.png paths, and neither an exit
# code nor a report may stand in for a PNG that was never written.
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/harness.sh"

WORKFLOW="$REPO_ROOT/.github/workflows/store-screenshots.yml"
VALIDATE_STEP='Validate structure, cross-checks, and matrix limits'

IOS_MANIFEST='[{"platform":"ios","device":"iPhone 17 Pro Max","locales":["en","de"],"appearances":["light","dark"]}]'
E2E_SCENES='[{"name":"01-home","deepLink":"app://","readySelector":{"id":"Home"}},{"name":"03-analytics","test":"03-analytics"}]'

# validate [VAR=value ...] - the manifest validation with a valid iOS call, overridable.
validate() {
    dir="$(new_workflow_workspace "$WORKFLOW" validate-manifest "$VALIDATE_STEP")"
    run_step "$dir" CAPTURE_MANIFEST="$IOS_MANIFEST" CAPTURE_SCENES="$E2E_SCENES" \
        SEED_COMMAND= SETTLE_SECONDS=3 \
        IOS_TARGET='{"name":"app","appDir":"apps/mobile","workspace":"App.xcworkspace","scheme":"App","appId":"com.example.app"}' \
        ANDROID_TARGET= ANDROID_DRIVER=avd E2E_DIR=e2e SIMLOCK_URL=http://farm.invalid HAS_SIMLOCK_TOKEN=true "$@"
}

case_start 'a valid e2e call passes validation'
validate
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then
    pass_case
fi

case_start 'an iOS capture without e2e-dir, simlock-url or the token fails closed'
ok=true
for pair in 'E2E_DIR=|needs e2e-dir' 'SIMLOCK_URL=|needs simlock-url' 'HAS_SIMLOCK_TOKEN=false|needs the simlock-token secret'; do
    validate "${pair%%|*}"
    if ! assert_equals 1 "$STEP_STATUS" "status with ${pair%%|*}" || ! assert_contains "$(cat "$dir/log")" "${pair#*|}" 'error'; then
        ok=false
    fi
done
if [ "$ok" = true ]; then
    pass_case
fi

case_start 'e2e refuses a seed-command it has no host to run on'
validate SEED_COMMAND='bash seed.sh'
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'seed-command is set but the capture uses simlock' 'error'; then
    pass_case
fi

case_start 'a flow scene is refused'
validate CAPTURE_SCENES='[{"name":"03-analytics","flow":"flows/03.flow.yaml"}]'
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'capture-scenes has invalid entries' 'error'; then
    pass_case
fi

case_start 'capture-scenes is required'
validate CAPTURE_SCENES=
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'capture-scenes is required' 'error'; then
    pass_case
fi

case_start 'Direct Android capture needs no e2e project, and refuses a test scene it would never capture'
PIXEL='[{"platform":"android","device":"Pixel","locales":["en"],"appearances":["light"],"width":1080,"height":2400,"density":420}]'
ANDROID='{"name":"app","appDir":"apps/mobile","appId":"com.example.app"}'
validate CAPTURE_MANIFEST="$PIXEL" ANDROID_TARGET="$ANDROID" IOS_TARGET= E2E_DIR= SIMLOCK_URL= HAS_SIMLOCK_TOKEN=false SEED_COMMAND='bash seed.sh' \
    CAPTURE_SCENES='[{"name":"home","deepLink":"app://"}]'
android_alone="$STEP_STATUS"
android_alone_log="$(cat "$dir/log")"
validate CAPTURE_MANIFEST="$PIXEL" ANDROID_TARGET="$ANDROID" IOS_TARGET=
if assert_equals 0 "$android_alone" "android alone ($android_alone_log)" \
    && assert_equals 1 "$STEP_STATUS" 'test scene status' \
    && assert_contains "$(cat "$dir/log")" "declare an e2e 'test'" 'error'; then
    pass_case
fi

case_start 'an unknown android-driver fails closed before any build'
validate CAPTURE_MANIFEST="$PIXEL" ANDROID_TARGET="$ANDROID" IOS_TARGET= ANDROID_DRIVER=e2e CAPTURE_SCENES='[{"name":"home","deepLink":"app://"}]'
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" "Unsupported android-driver 'e2e'" 'error'; then
    pass_case
fi

case_start 'Android on simlock accepts test scenes and requires the farm inputs'
validate CAPTURE_MANIFEST="$PIXEL" ANDROID_TARGET="$ANDROID" IOS_TARGET= ANDROID_DRIVER=simlock
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals true "$(step_output "$dir" has-android)" 'has-android'; then
    pass_case
fi

for pair in 'E2E_DIR=|needs e2e-dir' 'SIMLOCK_URL=|needs simlock-url' 'HAS_SIMLOCK_TOKEN=false|needs the simlock-token secret' 'SEED_COMMAND=seed|seed-command is set'; do
    case_start "Android on simlock rejects ${pair%%|*}"
    validate CAPTURE_MANIFEST="$PIXEL" ANDROID_TARGET="$ANDROID" IOS_TARGET= ANDROID_DRIVER=simlock "${pair%%|*}"
    if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" "${pair#*|}" 'error'; then
        pass_case
    fi
done

case_start 'a scene with both a test and a deep link is invalid'
validate CAPTURE_SCENES='[{"name":"x","test":"x","deepLink":"app://"}]'
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'capture-scenes has invalid entries' 'error'; then
    pass_case
fi

case_start 'iOS and Android in one call, and landscape, are refused'
validate CAPTURE_MANIFEST='[{"platform":"ios","device":"iPhone 17 Pro Max","locales":["en"],"appearances":["light"]},{"platform":"android","device":"Pixel","locales":["en"],"appearances":["light"],"width":1080,"height":2400,"density":420}]' \
    ANDROID_TARGET='{"name":"app","appDir":"apps/mobile","appId":"com.example.app"}'
android_status="$STEP_STATUS"
android_log="$(cat "$dir/log")"
validate CAPTURE_MANIFEST='[{"platform":"ios","device":"iPad Pro 13-inch (M5)","locales":["en"],"appearances":["light"],"orientation":"landscape"}]'
if assert_equals 1 "$android_status" 'android status' \
    && assert_contains "$android_log" 'separate call' 'android error' \
    && assert_equals 1 "$STEP_STATUS" 'landscape status' \
    && assert_contains "$(cat "$dir/log")" 'ask for landscape' 'landscape error'; then
    pass_case
fi

# plan [VAR=value ...] - the plan step for one iPhone entry.
plan() {
    dir="$(new_workflow_workspace "$WORKFLOW" capture-ios 'Plan the e2e capture cells')"
    mkdir -p "$dir/runner-temp"
    run_step "$dir" PLATFORM=ios CAPTURE_SCENES="$E2E_SCENES" DEVICE='iPhone 17 Pro Max' LOCALES='["en","de"]' \
        APPEARANCES='["light","dark"]' SETTLE_SECONDS=4 OUTPUT_DIR="$dir/work/out" "$@"
}

case_start 'a repeated or path-like locale fails on both platforms'
result=ok
for locales in '["en","en"]' '["../en"]'; do
    for manifest in "$IOS_MANIFEST" "$PIXEL"; do
        validate CAPTURE_MANIFEST="$(jq -c --argjson l "$locales" '.[0].locales = $l' <<< "$manifest")"
        assert_equals 1 "$STEP_STATUS" "exit status for $locales" \
            && assert_contains "$(cat "$dir/log")" "'locales'" 'error' || result=failed
    done
done
[ "$result" = ok ] && pass_case

case_start 'the plan holds every locale x appearance x scene cell at the raw layout path'
plan
plan_file="$(step_output "$dir" plan)"
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 'iphone-17-pro-max' "$(step_output "$dir" device-slug)" 'slug' \
    && assert_equals 8 "$(jq 'length' "$plan_file")" 'cells' \
    && assert_equals "$dir/work/out/raw/ios/iphone-17-pro-max/de/dark/03-analytics.png" \
        "$(jq -r '.[] | select(.scene == "03-analytics" and .locale == "de" and .appearance == "dark") | .path' "$plan_file")" 'path' \
    && assert_equals '{"appearance":"light","deepLink":"app://","locale":"en","readySelector":{"id":"Home"},"settleSeconds":4}' \
        "$(jq -cS '.[0] | del(.path, .scene)' "$plan_file")" 'deep-link cell' \
    && assert_equals '03-analytics' "$(jq -r '.[1].test' "$plan_file")" 'test cell'; then
    pass_case
fi

case_start 'per-scene platforms, locales, appearances and settleSeconds apply'
plan CAPTURE_SCENES='[{"name":"a","test":"a","locales":["de"],"appearances":["dark"],"settleSeconds":9},{"name":"b","test":"b","platforms":["android"]}]'
plan_file="$(step_output "$dir" plan)"
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals '[{"appearance":"dark","locale":"de","scene":"a","settleSeconds":9,"test":"a"}]' \
        "$(jq -cS 'map(del(.path))' "$plan_file")" 'cells'; then
    pass_case
fi

case_start 'the Android plan keeps the android scenes at the raw/android layout the direct capture writes'
dir="$(new_workflow_workspace "$WORKFLOW" capture-android-e2e 'Plan the e2e capture cells')"
run_step "$dir" PLATFORM=android \
    CAPTURE_SCENES='[{"name":"a","test":"a"},{"name":"b","test":"b","platforms":["ios"]},{"name":"c","deepLink":"app://c","readySelector":{"id":"C"},"platforms":["android"]}]' \
    DEVICE='Tablet 10' LOCALES='["en","uk"]' APPEARANCES='["dark"]' SETTLE_SECONDS=4 OUTPUT_DIR="$dir/work/out"
plan_file="$(step_output "$dir" plan)"
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 'tablet-10' "$(step_output "$dir" device-slug)" 'slug' \
    && assert_equals 'a c a c' "$(jq -r 'map(.scene) | join(" ")' "$plan_file")" 'scenes' \
    && assert_equals "$dir/work/out/raw/android/tablet-10/uk/dark/c.png" "$(jq -r '.[3].path' "$plan_file")" 'path'; then
    pass_case
fi

case_start 'a plan the filters left empty fails closed'
plan CAPTURE_SCENES='[{"name":"a","test":"a","locales":["fr"]}]'
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'No capture cell' 'error'; then
    pass_case
fi

case_start 'stale captures from an earlier run are cleared'
dir="$(new_workflow_workspace "$WORKFLOW" capture-ios 'Plan the e2e capture cells')"
mkdir -p "$dir/runner-temp" "$dir/work/out/raw/ios/iphone-17-pro-max/en/light"
printf 'old' > "$dir/work/out/raw/ios/iphone-17-pro-max/en/light/old.png"
run_step "$dir" PLATFORM=ios CAPTURE_SCENES="$E2E_SCENES" DEVICE='iPhone 17 Pro Max' LOCALES='["en"]' \
    APPEARANCES='["light"]' SETTLE_SECONDS=4 OUTPUT_DIR="$dir/work/out"
if assert_equals 0 "$STEP_STATUS" 'status' \
    && assert_equals no "$([ -e "$dir/work/out/raw/ios/iphone-17-pro-max/en/light/old.png" ] && echo yes || echo no)" 'stale capture'; then
    pass_case
fi

report() {
    printf '{"run":{"status":"%s","summary":{"executed":%s,"failed":%s}}}' "$1" "$2" "$3"
}

# capture <command> - the run step with an unreachable farm.
capture() {
    dir="$(new_workflow_workspace "$WORKFLOW" capture-ios 'Run the e2e capture')"
    mkdir -p "$dir/work/Base.app"
    stub "$dir" curl 'exit 7'
    run_step "$dir" E2E_COMMAND="$1" E2E_PLATFORM=ios E2E_APP_PATH="$dir/work/Base.app" E2E_APP_ID=com.example.app E2E_TARGET=app \
        E2E_WORKERS=2 E2E_RETRIES=0 E2E_SESSION=s SCREENSHOT_PLAN=plan.json SCREENSHOT_DEVICE=d \
        SCREENSHOT_DEVICE_SLUG=d SCREENSHOT_STATUS_BAR=override SIMLOCK_URL=http://farm.invalid SIMLOCK_TOKEN=t
}

case_start 'a passing report passes and the suite sees the plan'
capture "test \"\$SCREENSHOT_PLAN\" = plan.json && mkdir -p .e2e && printf '%s' '$(report passed 2 0)' > .e2e/report.json"
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then
    pass_case
fi

case_start 'exit 0 without a report, or with one that ran nothing, fails closed'
capture 'true'
no_report="$STEP_STATUS"
capture "mkdir -p .e2e && printf '%s' '$(report passed 0 0)' > .e2e/report.json"
if assert_equals 1 "$no_report" 'no report' && assert_equals 1 "$STEP_STATUS" 'nothing executed' \
    && assert_contains "$(cat "$dir/log")" 'executed no test' 'error'; then
    pass_case
fi

case_start 'a report with a fractional failed count fails closed'
capture "mkdir -p .e2e && printf '%s' '{\"run\":{\"status\":\"passed\",\"summary\":{\"executed\":2,\"failed\":0.5}}}' > .e2e/report.json"
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'whole-number counts' 'error'; then
    pass_case
fi

case_start 'a failing command keeps its exit status'
capture 'exit 3'
if assert_equals 3 "$STEP_STATUS" 'status'; then
    pass_case
fi

# capture_android <app file> [farm status] - the Android run step against a farm reporting, by default, 1 free emulator
# and 3 free simulators.
capture_android() {
    dir="$(new_workflow_workspace "$WORKFLOW" capture-android-e2e 'Run the e2e capture')"
    printf 'apk' > "$dir/work/app-release.apk"
    farm='{"capacity":{"ios":{"limit":3,"used":0},"android":{"limit":2,"used":1}}}'
    printf '%s' "${2:-$farm}" > "$dir/farm.json"
    # shellcheck disable=SC2016 # expanded when the stub runs.
    stub "$dir" curl 'cat "$(dirname "$0")/../farm.json"'
    run_step "$dir" E2E_COMMAND="printf '%s %s' \"\$E2E_PLATFORM\" \"\$E2E_WORKERS\" > seen && mkdir -p .e2e && printf '%s' '$(report passed 2 0)' > .e2e/report.json" \
        E2E_PLATFORM=android E2E_APP_PATH="$dir/work/$1" E2E_APP_ID=com.example.app E2E_TARGET=app \
        E2E_WORKERS=4 E2E_RETRIES=0 E2E_SESSION=s SCREENSHOT_PLAN=plan.json SCREENSHOT_DEVICE=Phone \
        SCREENSHOT_DEVICE_SLUG=phone SCREENSHOT_STATUS_BAR=override SCREENSHOT_WIDTH=1080 SCREENSHOT_HEIGHT=2100 \
        SCREENSHOT_DENSITY=420 SIMLOCK_URL=http://farm.invalid SIMLOCK_TOKEN=t
}

case_start 'the Android capture runs the .apk on the farm'"'"'s free Android capacity'
capture_android app-release.apk
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 'android 1' "$(cat "$dir/work/seen")" 'platform and workers' \
    && assert_contains "$(cat "$dir/log")" '1 free android devices' 'notice'; then
    pass_case
fi

case_start 'the farm-wide device cap bounds the Android capture below its free Android slots'
capture_android app-release.apk '{"capacity":{"ios":{"limit":3,"used":3,"warm":1},"android":{"limit":4,"used":0},"global":{"maxRunning":3,"running":2,"reserved":1,"warm":1}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 'android 1' "$(cat "$dir/work/seen")" 'platform and workers'; then
    pass_case
fi

case_start 'the Android capture fails closed without the .apk'
capture_android missing.apk
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'The capture app is not at' 'error'; then
    pass_case
fi

# check <cells written...> - the post-capture check over a two-cell plan.
check() {
    dir="$(new_workflow_workspace "$WORKFLOW" capture-ios 'Check every planned capture was written')"
    printf '[{"path":"%s"},{"path":"%s"}]' "$dir/work/a.png" "$dir/work/b.png" > "$dir/work/plan.json"
    for name in "$@"; do
        printf '\211PNG\r\n\032\nrest' > "$dir/work/$name"
    done
    run_step "$dir" SCREENSHOT_PLAN="$dir/work/plan.json"
}

case_start 'every planned PNG written passes'
check a.png b.png
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then
    pass_case
fi

case_start 'a missing or non-PNG capture fails closed'
check a.png
missing_status="$STEP_STATUS"
missing_log="$(cat "$dir/log")"
check a.png
printf 'not a png' > "$dir/work/b.png"
run_step "$dir" SCREENSHOT_PLAN="$dir/work/plan.json"
if assert_equals 1 "$missing_status" 'missing status' \
    && assert_contains "$missing_log" '1 of 2 planned captures are missing' 'missing error' \
    && assert_equals 1 "$STEP_STATUS" 'non-PNG status'; then
    pass_case
fi

# query <python expression over `jobs`>
query() {
    WORKFLOW_YML="$WORKFLOW" EXPRESSION="$1" python3 -c '
import json, os, yaml
jobs = yaml.safe_load(open(os.environ["WORKFLOW_YML"], encoding="utf-8"))["jobs"]
result = eval(os.environ["EXPRESSION"])
print(result if isinstance(result, str) else json.dumps(result, sort_keys=True), end="")
' 2>&1 || true
}

case_start 'upload and status read the one iOS capture job'
if assert_contains "$(query 'jobs["upload"]["if"]')" "needs.capture-ios.result" 'upload gate' \
    && assert_equals '${{ needs.capture-ios.result }}' "$(query '[s for s in jobs["status"]["steps"] if s.get("id") == "report"][0]["env"]["CAPTURE_IOS_RESULT"]')" 'status' \
    && assert_contains "$(query 'jobs["status"]["needs"]')" 'capture-ios' 'status needs'; then

    pass_case
fi

case_start 'only the selected Android capture gates upload and status'
result="inputs.android-driver == 'simlock' && needs.capture-android-e2e.result || needs.capture-android.result"
if assert_contains "$(query 'jobs["capture-android"]["if"]')" "inputs.android-driver != 'simlock'" 'direct gate' \
    && assert_contains "$(query 'jobs["capture-android-e2e"]["if"]')" "inputs.android-driver == 'simlock'" 'farm gate' \
    && assert_contains "$(query 'jobs["upload"]["if"]')" "$result" 'upload gate' \
    && assert_contains "$(query 'jobs["upload"]["needs"]')" '"capture-android-e2e"' 'upload needs' \
    && assert_contains "$(query '[s for s in jobs["upload"]["steps"] if s.get("name") == "Validate required inputs and capture results"][0]["env"]["CAPTURE_ANDROID_RESULT"]')" "$result" 'upload result' \
    && assert_contains "$(query '[s for s in jobs["status"]["steps"] if s.get("id") == "report"][0]["env"]["CAPTURE_ANDROID_RESULT"]')" "$result" 'status' \
    && assert_contains "$(query 'jobs["status"]["needs"]')" '"capture-android-e2e"' 'status needs'; then
    pass_case
fi

case_start 'the Android e2e capture shares apk and artifact names with direct capture and uses e2e-android-command'
# shellcheck disable=SC2016
if assert_equals '[]' "$(query '[p for p in [
        [s for s in jobs["capture-android-e2e"]["steps"] if "download-artifact" in s.get("uses", "")][0]["with"] != [s for s in jobs["capture-android"]["steps"] if "download-artifact" in s.get("uses", "")][0]["with"] and "download",
        [s for s in jobs["capture-android-e2e"]["steps"] if s.get("name") == "Run the e2e capture"][0]["env"]["E2E_COMMAND"] != "${{ inputs.e2e-android-command }}" and "command",
        not [s for s in jobs["capture-android-e2e"]["steps"] if s.get("name") == "Run the e2e capture"][0]["env"]["E2E_APP_PATH"].endswith("/app-release.apk") and "apk",
        [s["with"]["name"] for s in jobs["capture-android-e2e"]["steps"] if s.get("name", "").startswith("Upload raw screenshots")] != [s["with"]["name"].replace("steps.capture.", "steps.plan.") for s in jobs["capture-android"]["steps"] if s.get("name", "").startswith("Upload raw screenshots")] and "raw artifact",
        jobs["capture-android-e2e"]["strategy"]["matrix"]["entry"] != "${{ fromJSON(needs.validate-manifest.outputs.android-entries) }}" and "matrix",
    ] if p]')" 'mismatches'; then
    pass_case
fi

case_start 'the iOS and Android e2e capture jobs share one plan, run and check body'
# shellcheck disable=SC2016
if assert_equals '[]' "$(query '[n for n in ["Plan the e2e capture cells", "Run the e2e capture", "Check every planned capture was written"]
        if [s["run"] for s in jobs["capture-ios"]["steps"] if s.get("name") == n] != [s["run"] for s in jobs["capture-android-e2e"]["steps"] if s.get("name") == n]
        or not [s for s in jobs["capture-ios"]["steps"] if s.get("name") == n]]')" 'diverged steps'; then
    pass_case
fi

finish_suite
