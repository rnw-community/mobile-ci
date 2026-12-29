#!/usr/bin/env bash
# ios-e2e.yml with simulator-device needs one Mac and no simlock farm
# (rnw-community/mobile-ci#421). A call that would wait for a runner that never
# comes, or fail only after a native build, must stop in the detect job with the
# name of the input to change.
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/harness.sh"

WORKFLOW="$REPO_ROOT/.github/workflows/ios-e2e.yml"

# validate [VAR=value ...]: a complete one-Mac call, with the given changes.
validate() {
    dir="$(new_workflow_workspace "$WORKFLOW" detect 'Validate a call without a simlock farm')"
    # shellcheck disable=SC2016 # expanded when the stub runs.
    stub "$dir" gh 'case "$2" in "repos/o/app/contents/e2e/package.json?ref=abc" | "repos/o/app/contents//package.json?ref=abc") ;; *) echo "HTTP 404" >&2; exit 1 ;; esac'
    run_step "$dir" GH_TOKEN=t GITHUB_REPOSITORY=o/app GITHUB_SHA=abc E2E_DIR=e2e E2E_WORKERS=1 E2E_RETRIES=1 E2E_IN_PLAN_JOB=false SIMLOCK_URL= HAS_SIMLOCK_TOKEN=false \
        E2E_LABELS='["self-hosted","macos-maestro"]' BUILD_LABELS='["self-hosted","macos-builder"]' REPACK_LABELS='["ubuntu-latest"]' "$@"
}

case_start 'a complete call passes'
validate
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then pass_case; fi

case_start 'a Mac that carries the default macOS labels passes with the default build labels'
validate E2E_LABELS='["self-hosted","macOS","ARM64"]' BUILD_LABELS='["self-hosted","macOS","ARM64"]'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then pass_case; fi

case_start 'a Mac registered by hand passes with a label of its own, whatever that label says'
validate E2E_LABELS='["self-hosted","my-mac"]' BUILD_LABELS='["self-hosted","macOS","ARM64"]'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then
    validate E2E_LABELS='["self-hosted","linux-cross-build"]' BUILD_LABELS='["self-hosted","linux-cross-build"]'
    if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then pass_case; fi
fi

case_start 'labels are compared as GitHub does, and ./e2e/ is e2e'
validate E2E_LABELS='["ARM64", "macos"]' BUILD_LABELS='["self-hosted","macOS","ARM64"]' E2E_DIR=./e2e/
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then pass_case; fi

while IFS='|' read -r change needle; do
    case_start "$change stops the run and names the input"
    validate "$change"
    if assert_equals 1 "$STEP_STATUS" 'status' \
        && assert_equals 1 "$(grep -c '^::error::' "$dir/log")" "one error ($(cat "$dir/log"))" \
        && assert_contains "$(cat "$dir/log")" "$needle" 'error'; then
        pass_case
    fi
done <<'CASES'
E2E_LABELS=|e2e-runner-labels is empty
E2E_LABELS=["ubuntu-latest"]|which is not a Mac
E2E_LABELS=["self-hosted","Linux"]|which is not a Mac
E2E_LABELS=["self-hosted","trf-linux-amd64-2x4"]|which is not a Mac
E2E_LABELS= |e2e-runner-labels is not a JSON array
E2E_LABELS=["self-hosted"] ["macos-maestro"]|e2e-runner-labels is not a JSON array
E2E_LABELS=my-mac|e2e-runner-labels is not a JSON array
E2E_LABELS=[["self-hosted","macos-maestro"]]|e2e-runner-labels is not a JSON array
E2E_LABELS={"runner":"macos-maestro"}|e2e-runner-labels is not a JSON array
E2E_LABELS=["self-hosted"," "]|e2e-runner-labels is not a JSON array
E2E_LABELS=[]|e2e-runner-labels is empty
REPACK_LABELS=ubuntu-latest|repack-runner-labels is not a JSON array
BUILD_LABELS=["ubuntu-latest"]|build-runner-labels is ["ubuntu-latest"], which is not a Mac
BUILD_LABELS=["self-hosted","macOS","ARM64"]|build-runner-labels is still the default
REPACK_LABELS=["self-hosted", "trf-linux-amd64-2x4"]|repack-runner-labels is still the default
SIMLOCK_URL=https://farm.invalid|names a farm too
HAS_SIMLOCK_TOKEN=true|names a farm too
E2E_WORKERS=2|e2e-workers is '2'
E2E_RETRIES=oops|e2e-retries is 'oops'
E2E_IN_PLAN_JOB=true|e2e-in-plan-job runs it in the plan job
E2E_DIR=tests/e2e|'tests/e2e/package.json' could not be read
E2E_DIR=|'/package.json' could not be read
E2E_DIR=./|'/package.json' could not be read
CASES

case_start 'the default build labels are refused beside macos-maestro alone'
validate E2E_LABELS='["macos-maestro"]' BUILD_LABELS='["self-hosted","macOS","ARM64"]'
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'build-runner-labels is still the default' 'error'; then pass_case; fi

case_start 'every problem is named at once'
validate E2E_LABELS= REPACK_LABELS='["self-hosted","trf-linux-amd64-2x4"]' E2E_DIR=nope
if assert_equals 1 "$STEP_STATUS" 'status' && assert_equals 3 "$(grep -c '^::error::' "$dir/log")" 'errors'; then pass_case; fi

case_start 'the farm check and the one-Mac check exclude each other, and the simulator is deleted on every exit path'
if output="$(WORKFLOW="$WORKFLOW" python3 - <<'PYTHON' 2>&1
import os, sys, yaml
workflow = yaml.safe_load(open(os.environ['WORKFLOW'], encoding='utf-8'))
call = workflow[True]['workflow_call']
conditions = {step['name']: step.get('if') for job in ('detect', 'e2e') for step in workflow['jobs'][job]['steps'] if 'name' in step}
wanted = {
    'Validate the e2e call': "inputs.simulator-device == ''",
    'Validate a call without a simlock farm': "inputs.simulator-device != ''",
    'Select the Xcode the app was built with': "inputs.simulator-device != ''",
    'Start a simulator on this Mac': "inputs.simulator-device != ''",
    'Install the app on the simulator': "inputs.simulator-device != ''",
    'Delete the simulator': "${{ always() && inputs.simulator-device != '' && steps.simulator.outcome != 'skipped' }}",
}
names = [step.get('name') for step in workflow['jobs']['e2e']['steps']]
problems = [f'{name}: {conditions.get(name)!r}' for name, condition in wanted.items() if conditions.get(name) != condition]
if not names.index('Load the test data') < names.index('Start a simulator on this Mac') < names.index('Apply e2e-secrets-env') < names.index('Install the app on the simulator'):
    problems.append('the wait comes before the simulator, and the secrets after it and before E2E_DEVICE, which they must not replace')
if call['inputs']['simulator-device']['default'] != '':
    problems.append('simulator-device must default to the farm')
print('\n'.join(problems))
sys.exit(1 if problems else 0)
PYTHON
)"; then pass_case; else fail_case "$output"; fi

case_start 'the app is installed on the started simulator, and the suite learns which one it is'
dir="$(new_workflow_workspace "$WORKFLOW" e2e 'Install the app on the simulator')"
# shellcheck disable=SC2016 # expanded when the stub runs.
stub "$dir" xcrun 'echo "$*" > "$GITHUB_WORKSPACE/xcrun"'
run_step "$dir" UDID=U-1 APP_PATH=/w/Base.app
if assert_equals 0 "$STEP_STATUS" 'status' && assert_equals 'simctl install U-1 /w/Base.app' "$(cat "$dir/work/xcrun")" 'xcrun' \
    && assert_equals 'E2E_DEVICE=U-1' "$(cat "$dir/env")" 'env'; then pass_case; fi

case_start 'without a farm the suite starts at once with the workers it was given'
dir="$(new_workspace "$REPO_ROOT/actions/e2e-suite/action.yml" 'Run the e2e suite')"
# shellcheck disable=SC2016 # expanded when the stub runs.
stub "$dir" curl 'touch "$GITHUB_WORKSPACE/asked"; exit 7'
mkdir -p "$dir/work/Base.app"
# shellcheck disable=SC2016 # expanded by the suite command.
run_step "$dir" E2E_PLATFORM=ios E2E_APP_PATH="$dir/work/Base.app" E2E_APP_ID=a E2E_TARGET=app E2E_WORKERS=1 E2E_RETRIES=0 E2E_SESSION=s \
    E2E_CAPACITY_WAIT_MINUTES=10 E2E_FULL_CAPACITY_WAIT_MINUTES=5 E2E_JOB_TIMEOUT_MINUTES=0 E2E_JOB_STARTED_AT= SIMLOCK_URL= SIMLOCK_TOKEN= E2E_DEVICE=U-1 \
    E2E_COMMAND='echo "$E2E_DEVICE $E2E_WORKERS" > got; mkdir -p .e2e; echo "{\"run\":{\"status\":\"passed\",\"summary\":{\"executed\":1,\"failed\":0}}}" > .e2e/report.json'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" && assert_equals 'U-1 1' "$(cat "$dir/work/got")" 'suite environment' \
    && assert_equals no "$([ -e "$dir/work/asked" ] && echo yes || echo no)" 'farm asked' \
    && assert_not_contains "$(cat "$dir/log")" 'farm' 'log'; then pass_case; fi

finish_suite
