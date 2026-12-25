#!/usr/bin/env bash
# actions/e2e-suite is the e2e job of ios-e2e.yml and android-e2e.yml. It
# validates the call, decides a run passed on the suite's report and not on its
# exit code alone (a command that exits 0 without running a test, or a stale
# report, fails closed), splits the farm's free devices of the run's platform
# across its targets, and releases the leases a killed run left behind. Every
# case runs for both platforms against the one action.
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/harness.sh"

ACTION="$REPO_ROOT/actions/e2e-suite/action.yml"
FARM='{"capacity":{"ios":{"limit":12,"used":3,"warm":1},"android":{"limit":2,"used":1,"warm":0}}}'
WAIT="$(action_input_default "$ACTION" capacity-wait-minutes)"
FULL_WAIT="$(action_input_default "$ACTION" full-capacity-wait-minutes)"
JOB_TIMEOUT="$(action_input_default "$ACTION" job-timeout-minutes)"
FENCE='~~~'

report() {
    local status="$1" executed="$2" failed="$3"
    printf '{"schemaVersion":"report-1","run":{"status":"%s","exitCode":0,"summary":{"discovered":%s,"selected":%s,"executed":%s,"passed":%s,"failed":%s,"flaky":0,"skipped":0}}}' \
        "$status" "$executed" "$executed" "$executed" "$((executed - failed))" "$failed"
}

writes() {
    printf "mkdir -p .e2e && printf '%%s' '%s' > .e2e/report.json" "$1"
}

# app <platform> <dir>: the platform's app under test, a .app directory or an .apk file.
app() {
    if [ "$1" = ios ]; then
        mkdir -p "$2/work/Base.app" && printf '%s' "$2/work/Base.app"
    else
        : > "$2/work/app-release.apk" && printf '%s' "$2/work/app-release.apk"
    fi
}

# run_suite <platform> <command> [VAR=value ...]: the run step, with a farm that does not answer.
run_suite() {
    local platform="$1" command="$2"
    shift 2
    dir="$(new_workspace "$ACTION" 'Run the e2e suite')"
    stub "$dir" curl 'exit 7'
    run_step "$dir" E2E_PLATFORM="$platform" E2E_COMMAND="$command" E2E_APP_PATH="$(app "$platform" "$dir")" \
        E2E_APP_ID=com.example.app E2E_TARGET=app E2E_WORKERS=2 E2E_RETRIES=0 E2E_SESSION=s \
        E2E_CAPACITY_WAIT_MINUTES="$WAIT" E2E_FULL_CAPACITY_WAIT_MINUTES="$FULL_WAIT" E2E_JOB_TIMEOUT_MINUTES="$JOB_TIMEOUT" E2E_JOB_STARTED_AT= SIMLOCK_URL=https://farm.invalid SIMLOCK_TOKEN=t "$@"
}

# log_count <pattern>: matching lines of the last run's log; none is a count, not a failure.
log_count() {
    grep -c "$1" "$dir/log" || true
}

for platform in ios android; do
    case_start "$platform: a passing report with executed tests passes, and the suite gets E2E_PLATFORM"
    run_suite "$platform" "printf '%s' \"\$E2E_PLATFORM\" > platform; $(writes "$(report passed 3 0)")"
    if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
        && assert_equals "$platform" "$(cat "$dir/work/platform")" 'E2E_PLATFORM' \
        && assert_contains "$(cat "$dir/summary")" 'E2E report: passed, 3 executed, 0 failed, 0 flaky.' 'summary'; then
        pass_case
    fi

    case_start "$platform: exit 0 with no report fails closed"
    run_suite "$platform" 'true'
    if assert_equals 1 "$STEP_STATUS" 'status' \
        && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the e2e command exited 0 but wrote no report (.e2e/report.json), so there is no evidence any test ran.' 'error'; then
        pass_case
    fi

    case_start "$platform: exit 0 with a report that executed nothing fails closed"
    run_suite "$platform" "$(writes "$(report passed 0 0)")"
    if assert_equals 1 "$STEP_STATUS" 'status' \
        && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the e2e suite exited 0 but executed no test.' 'error'; then
        pass_case
    fi

    case_start "$platform: exit 0 with a failing report fails closed"
    run_suite "$platform" "$(writes "$(report failed 3 1)")"
    if assert_equals 1 "$STEP_STATUS" 'status' \
        && assert_contains "$(cat "$dir/log")" '::error::The e2e report did not pass (failed, 1 failed) although the command exited 0.' 'error'; then
        pass_case
    fi

    case_start "$platform: a report whose counts are not whole numbers fails closed"
    for summary in '"executed":3,"failed":0.5' '"executed":"x","failed":0' '"executed":3,"failed":"1"' '"executed":-1,"failed":0'; do
        run_suite "$platform" "$(writes "{\"run\":{\"status\":\"passed\",\"summary\":{${summary}}}}")"
        assert_equals 1 "$STEP_STATUS" "status for ${summary} ($(cat "$dir/log"))" || break
    done
    if [ "$STEP_STATUS" = 1 ] && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the e2e report (.e2e/report.json) has no run status and summary with whole-number counts.' 'error'; then
        pass_case
    fi

    case_start "$platform: a stale report from an earlier run does not count"
    dir="$(new_workspace "$ACTION" 'Run the e2e suite')"
    stub "$dir" curl 'exit 7'
    mkdir -p "$dir/work/.e2e"
    report passed 5 0 > "$dir/work/.e2e/report.json"
    run_step "$dir" E2E_PLATFORM="$platform" E2E_COMMAND='true' E2E_APP_PATH="$(app "$platform" "$dir")" E2E_APP_ID=a \
        E2E_TARGET=app E2E_WORKERS=1 E2E_RETRIES=0 E2E_SESSION=s E2E_CAPACITY_WAIT_MINUTES="$WAIT" E2E_FULL_CAPACITY_WAIT_MINUTES="$FULL_WAIT" E2E_JOB_TIMEOUT_MINUTES="$JOB_TIMEOUT" E2E_JOB_STARTED_AT= SIMLOCK_URL=https://farm.invalid SIMLOCK_TOKEN=t
    if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" 'wrote no report' 'error'; then
        pass_case
    fi

    FAILED_TESTS="$(writes "$(report failed 3 1)"); exit 1"

    case_start "$platform: failing tests keep the command's exit status and are no infrastructure failure"
    run_suite "$platform" "$FAILED_TESTS"
    if assert_equals 1 "$STEP_STATUS" 'status' && assert_not_contains "$(cat "$dir/log")" '::error::Infrastructure failure' 'annotation'; then
        pass_case
    fi

    case_start "$platform: a tolerated target with failing tests warns and passes"
    run_suite "$platform" "$FAILED_TESTS" E2E_TOLERATED=true
    if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
        && assert_contains "$(cat "$dir/log")" '::warning::E2E suite failed (exit 1) for a target with tolerateTestFailures; it does not gate this run.' 'warning'; then
        pass_case
    fi

    # rnw-community/rnw-community#743: a lease that failed, no report, and a green check.
    case_start "$platform: a tolerated target that tested nothing fails as infrastructure"
    tested_nothing_held=true
    for tested_nothing in 'exit 3' 'true' "$(writes '{}'); exit 1" "$(writes 'not json'); exit 1" "$(writes "$(report failed 0 0)"); exit 3"; do
        run_suite "$platform" "$tested_nothing" E2E_TOLERATED=true
        log="$(cat "$dir/log")"
        if [ "$STEP_STATUS" = 0 ]; then
            fail_case "${tested_nothing} passed: $log"
            tested_nothing_held=false
            break
        fi
        assert_contains "$log" '::error::Infrastructure failure: ' "annotation for ${tested_nothing}" || { tested_nothing_held=false; break; }
        assert_not_contains "$log" 'tolerateTestFailures' "warning for ${tested_nothing}" || { tested_nothing_held=false; break; }
    done
    if [ "$tested_nothing_held" = true ]; then pass_case; fi

    case_start "$platform: a report with a run error or an error status fails as infrastructure, tolerated or not"
    ENGINE_FAILURE='{"run":{"status":"error","errors":[{"category":"infrastructure","code":"ENGINE_FAILURE","message":"lost"}],"summary":{"executed":3,"failed":1}}}'
    run_suite "$platform" "$(writes "$ENGINE_FAILURE"); exit 3"
    plain="$STEP_STATUS $(log_count '::error::Infrastructure failure: the e2e run ended with status error, 1 run error(s) and 1 of 3 tests failed; read its report.')"
    run_suite "$platform" "$(writes "$ENGINE_FAILURE"); exit 3" E2E_TOLERATED=true
    tolerated="$STEP_STATUS $(log_count '::error::Infrastructure failure: ')"
    run_suite "$platform" "$(writes '{"run":{"status":"error","summary":{"executed":3,"failed":1}}}'); exit 3" E2E_TOLERATED=true
    status_only="$STEP_STATUS $(log_count '::error::Infrastructure failure: ')"
    run_suite "$platform" "$(writes '{"run":{"status":"interrupted","summary":{"executed":3,"failed":1}}}'); exit 130" E2E_TOLERATED=true
    if assert_equals '3 1|3 1|3 1|130' "$plain|$tolerated|$status_only|$STEP_STATUS" 'status and annotation'; then
        pass_case
    fi

    case_start "$platform: a report whose run errors are not a list fails closed"
    run_suite "$platform" "$(writes '{"run":{"status":"failed","errors":"lost","summary":{"executed":3,"failed":1}}}'); exit 1" E2E_TOLERATED=true
    if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the e2e report' 'annotation'; then
        pass_case
    fi
done

# budgie runs of 22-25 December 2026: 16 of 40 failed suites had lost their tests to engine errors alone, which
# the runner never retries (it retries failed assertions and timeouts), so each one re-ran a whole suite.
lost() {
    printf '{"run":{"status":"%s","errors":%s,"results":[{"status":"passed","attempts":[{"status":"passed"}]},{"status":"skipped","attempts":[]},%s],"summary":{"executed":3,"failed":%s,"flaky":0}}}' "$@"
}
ENGINE_LOST='{"status":"failed","attempts":[{"status":"failed","error":{"category":"infrastructure","code":"ENGINE_FAILURE"}}]}'
ASSERTION_LOST='{"status":"failed","attempts":[{"status":"failed","error":{"category":"test","code":"ASSERTION_FAILED"}}]}'

RETRY_LOST='{"status":"failed","attempts":[{"status":"failed","error":{"category":"test"}},{"status":"failed","error":{"category":"infrastructure"}}]}'
NEVER_STARTED='{"status":"interrupted","attempts":[]}'
FLAKY='{"status":"flaky","attempts":[{"status":"failed","error":{"category":"test"}},{"status":"passed"}]}'
# e2e keeps an engine error as the attempt's error and files a failed soft assertion or afterEach beside it.
SOFT_LOST='{"status":"failed","attempts":[{"status":"failed","error":{"category":"infrastructure"},"secondaryErrors":[{"category":"test"}]}]}'
SKIPPED_LOST='{"status":"skipped","skip":{"cause":"explicit"},"attempts":[{"status":"failed","error":{"category":"test"}},{"status":"skipped"}]}'
# A serial group keeps its members' errors to itself: their own results have no attempts.
SERIAL_LOST='[{"attempts":[{"members":[{"error":{"category":"test"},"secondaryErrors":[]}]},{"members":[{"status":"skipped"}]}]}]'
CLEANUP_LOST='{"status":"passed","attempts":[{"status":"passed","cleanup":"failed","secondaryErrors":[{"category":"infrastructure"}]}]}'

# suite_then <first report> <exit> <second report> <exit>: a suite whose second run, the retry, reports differently.
# It records each run's flags, workers and session, and that the first report is still in place for --last-failed.
suite_then() {
    cat > "$SUITES/suite.sh" <<SUITE
printf '%s|%s|%s|%s\n' "\$*" "\$E2E_WORKERS" "\$E2E_SESSION" "\$([ -f .e2e/report.json ] && echo report || echo none)" >> runs
mkdir -p .e2e
case "\$*" in
    *--last-failed*) printf '%s' '$3' > .e2e/report.json; exit $4 ;;
    *) printf '%s' '$1' > .e2e/report.json; printf first > .e2e/summary.md; exit $2 ;;
esac
SUITE
}
SUITES="$(mktemp -d)"
SUITE="bash $SUITES/suite.sh --target ios"

case_start 'tests lost to engine errors alone run once more, alone, and a pass passes the run'
suite_then "$(lost error '[]' "$ENGINE_LOST" 1)" 3 "$(report passed 1 0)" 0
run_suite ios "$SUITE"$'\n' E2E_RETRY_ENGINE_FAILURES=true E2E_WORKERS=6
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals "$(printf '%s\n%s' '--target ios|6|s|none' '--target ios --last-failed|6|s-retry|report')" "$(cat "$dir/work/runs")" 'runs' \
    && assert_contains "$(cat "$dir/log")" '::warning::1 test(s) failed on engine errors alone; running them once more.' 'warning' \
    && assert_equals error "$(jq -r .run.status "$dir/work/.e2e/report-before-retry.json")" 'first report kept' \
    && assert_contains "$(cat "$dir/summary")" 'E2E report: passed, 1 executed, 0 failed, 0 flaky.' 'summary'; then
    pass_case
fi

case_start 'a retry that fails again fails the run, and nothing runs a third time'
suite_then "$(lost error '[]' "$ENGINE_LOST" 1)" 3 "$(lost error '[]' "$ENGINE_LOST" 1 | jq -c '.run.id = "second"')" 3
run_suite ios "$SUITE" E2E_RETRY_ENGINE_FAILURES=true
if assert_equals '3 2' "$STEP_STATUS $(wc -l < "$dir/work/runs" | tr -d ' ')" 'status and runs' \
    && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the e2e run ended with status error' 'error'; then
    pass_case
fi

case_start 'a flaky test, whose assertion failed before it passed, does not keep an engine failure from its retry'
suite_then "$(lost error '[]' "$ENGINE_LOST,$FLAKY" 1)" 3 "$(report passed 1 0)" 0
run_suite ios "$SUITE" E2E_RETRY_ENGINE_FAILURES=true
if assert_equals '0 2' "$STEP_STATUS $(wc -l < "$dir/work/runs" | tr -d ' ')" 'status and runs'; then
    pass_case
fi

case_start 'a retry that leaves a lost test out, as a sharded command can, fails the run'
suite_then "$(lost error '[]' "$ENGINE_LOST" 1)" 3 '{"run":{"status":"passed","errors":[],"carried":{"results":[{"status":"failed"}],"errors":[]},"summary":{"executed":1,"failed":0,"flaky":0}}}' 0
run_suite ios "$SUITE" E2E_RETRY_ENGINE_FAILURES=true
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: 1 failure(s) of the first run did not run again.' 'error'; then
    pass_case
fi

case_start 'a retry stopped before its first test is reported as such, not with the report of the first run'
suite_then "$(lost error '[]' "$ENGINE_LOST" 1)" 3 '' 3
sed -i.bak "s/printf '%s' '' > .e2e.report.json; //" "$SUITES/suite.sh"
run_suite ios "$SUITE" E2E_RETRY_ENGINE_FAILURES=true
if assert_equals 3 "$STEP_STATUS" 'status' \
    && assert_contains "$(cat "$dir/log")" 'the e2e command exited 3 but wrote no report' 'error' \
    && assert_equals 1 "$(grep -c '^first' "$dir/summary")" 'first summary shown once' \
    && assert_equals error "$(jq -r .run.status "$dir/work/.e2e/report-before-retry.json")" 'first report kept'; then
    pass_case
fi

case_start 'an empty report starts no retry and prints no shell error'
suite_then '' 3 "$(report passed 1 0)" 0
run_suite ios "$SUITE" E2E_RETRY_ENGINE_FAILURES=true
if assert_equals '3 1 0' "$STEP_STATUS $(wc -l < "$dir/work/runs" | tr -d ' ') $(log_count 'integer')" 'status, runs and shell errors'; then
    pass_case
fi

case_start 'a failed assertion, a run error, an interrupted run or the default never start the retry'
never=''
for refused in \
    "$(lost error '[]' "$ENGINE_LOST,$ASSERTION_LOST" 2)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[]' "$RETRY_LOST" 1)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[]' "$NEVER_STARTED" 1)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[]' "$SOFT_LOST" 1)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[]' "$ENGINE_LOST,$SKIPPED_LOST" 1)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[]' "$ENGINE_LOST" 1 | jq -c --argjson groups "$SERIAL_LOST" '.run.serialGroups = $groups')#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[]' "$ENGINE_LOST,$CLEANUP_LOST" 1)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost failed '[]' "$ASSERTION_LOST" 1)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[{"category":"infrastructure"}]' "$ENGINE_LOST" 1)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost interrupted '[]' "$ENGINE_LOST" 1)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[]' "$ENGINE_LOST" 2)#E2E_RETRY_ENGINE_FAILURES=true" \
    "$(lost error '[]' "$ENGINE_LOST" 1)#E2E_RETRY_ENGINE_FAILURES=false"; do
    IFS='#' read -r first enabled <<< "$refused"
    suite_then "$first" 3 "$(report passed 1 0)" 0
    run_suite ios "$SUITE" "$enabled"
    if [ "$STEP_STATUS" != 3 ] || [ "$(wc -l < "$dir/work/runs" | tr -d ' ')" != 1 ]; then never="$refused"; break; fi
done
if assert_equals '' "$never" 'retried'; then pass_case; fi
rm -rf "$SUITES"

# suuudokuuu job 126511875088, as the suite printed it: the error sat only in the step log.
RUN_ERROR="printf '\\033[1m\\033[41m ERROR \\033[49m\\033[22m infrastructure error \\033[2mENGINE_FAILURE\\033[22m\\033[2m (launch)\\033[22m\\n\\033[31mdevice provider \"simlock\" could not lease a device: No Android device with serial emulator-5588\\033[39m\\n\\n      Tests  no tests executed\\n'; exit 3"

case_start 'an infrastructure failure names the error the run printed in the annotation and the step summary, and the step log keeps its output'
run_suite android "$RUN_ERROR"
if assert_equals 3 "$STEP_STATUS" 'status' \
    && assert_contains "$(cat "$dir/summary")" "$(printf '### E2E suite (app)\n\n\n**Infrastructure failure:**\n\n%stext' "$FENCE")" 'summary heading' \
    && assert_contains "$(cat "$dir/summary")" 'the e2e command exited 3 but wrote no report (.e2e/report.json), so there is no evidence any test ran. The run said: infrastructure error ENGINE_FAILURE (launch): device provider "simlock" could not lease a device: No Android device with serial emulator-5588' 'summary' \
    && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the e2e command exited 3 but wrote no report (.e2e/report.json), so there is no evidence any test ran. The run said: infrastructure error ENGINE_FAILURE (launch): device provider "simlock" could not lease a device: No Android device with serial emulator-5588' 'annotation' \
    && assert_contains "$(cat "$dir/log")" 'no tests executed' 'output'; then
    pass_case
fi

# suuudokuuu job 141268751073, as the suite printed it: the project's agent-device was older than the farm accepts.
SETUP_ERROR="printf '\\033[1m\\033[41m ERROR \\033[49m\\033[22m infrastructure error \\033[2mENGINE_FAILURE\\033[22m\\033[2m (launch)\\033[22m\\n\\033[31mdevice provider \"simlock\" could not lease a device: simlockDevices: the farm at https://farm.test speaks agent-device RPC protocol 3 (agent-device 0.21.41), which refuses agent-device clients older than 0.21.40.\\n  @e2e-dev/mobile loads agent-device 0.21.35.\\nPin agent-device to 0.21.41 in the e2e project.\\033[39m\\n\\n      Tests  no tests executed\\n'; exit 3"

case_start "a simlockDevices error is a setup failure, never an infrastructure one, so no automatic re-run retries it"
run_suite ios "$SETUP_ERROR" E2E_TOLERATED=true
if assert_equals 3 "$STEP_STATUS" 'status' \
    && assert_equals 0 "$(log_count 'Infrastructure failure')" 'no infrastructure annotation' \
    && assert_contains "$(cat "$dir/log")" "::error::Setup failure: the e2e project's setup, not the farm, stopped the run before any test: simlockDevices: the farm at https://farm.test speaks agent-device RPC protocol 3 (agent-device 0.21.41), which refuses agent-device clients older than 0.21.40. @e2e-dev/mobile loads agent-device 0.21.35. Pin agent-device to 0.21.41 in the e2e project." 'annotation' \
    && assert_contains "$(cat "$dir/summary")" "$(printf '**Setup failure:**\n\n%stext\n' "$FENCE")" 'summary'; then
    pass_case
fi

case_start 'a setup error followed by a long log still gets its verdict: the capture reads the log without a pipe that can break'
run_suite ios "${SETUP_ERROR%; exit 3}; seq 1 200000; exit 3"
if assert_equals 3 "$STEP_STATUS" 'status' \
    && assert_contains "$(cat "$dir/log")" "::error::Setup failure: the e2e project's setup, not the farm, stopped the run before any test: simlockDevices: the farm at https://farm.test" 'annotation'; then
    pass_case
fi

case_start 'a run with a report ignores setup wording in its log: a tolerated target with failing tests still passes'
run_suite android "printf 'a test printed: Remote daemon RPC protocol is incompatible\n\n'; $(writes "$(report failed 3 1)"); exit 1" E2E_TOLERATED=true
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 0 "$(log_count 'Setup failure')" 'no setup annotation'; then
    pass_case
fi

case_start "a setup failure keeps a suite summary's heading instead of adding a second one"
run_suite ios "mkdir -p .e2e && printf '| a | b |\n' > .e2e/summary.md; $SETUP_ERROR"
if assert_equals 1 "$(grep -c '^### E2E suite' "$dir/summary")" 'one heading'; then
    pass_case
fi

# rnw-community job 140979968392: agent-device's own refusal of a farm on another RPC protocol.
case_start "agent-device's own RPC protocol refusal is a setup failure too"
run_suite ios "printf '\\033[1m\\033[41m ERROR \\033[49m\\033[22m infrastructure error \\033[2mENGINE_FAILURE\\033[22m\\033[2m (launch)\\033[22m\\n\\033[31mdevice provider \"simlock\" could not lease a device: Remote daemon RPC protocol is incompatible while preparing engine mobile for target \"ios\"\\033[39m\\n\\n'; exit 3"
if assert_equals 3 "$STEP_STATUS" 'status' \
    && assert_equals 0 "$(log_count 'Infrastructure failure')" 'no infrastructure annotation' \
    && assert_contains "$(cat "$dir/log")" "::error::Setup failure: this runner's agent-device and the farm's do not speak the same RPC protocol, so no test could start; a retry cannot change that: Remote daemon RPC protocol is incompatible while preparing engine mobile for target \"ios\"" 'annotation'; then
    pass_case
fi

case_start 'the summary keeps the failure apart from a suite summary without a final newline, and quotes the error verbatim'
run_suite ios "mkdir -p .e2e && printf '| a | b |' > .e2e/summary.md && printf ' ERROR x\\n <device> lost\\n'; exit 3"
if assert_contains "$(cat "$dir/summary")" "$(printf '| a | b |\n\n**Infrastructure failure:**\n\n%stext\nthe e2e command exited 3 but wrote no report (.e2e/report.json), so there is no evidence any test ran. The run said: x: <device> lost\n%s' "$FENCE" "$FENCE")" 'summary'; then
    pass_case
fi

case_start 'the annotation quotes at most 500 characters of that error'
run_suite android "printf ' ERROR x\\n%0600d\\n' 0; exit 3"
annotation="$(grep '^::error::' "$dir/log")"
if assert_contains "$annotation" 'The run said: x: 000' 'quote' && assert_equals 'short' "$([ "${#annotation}" -lt 700 ] && echo short || echo "${#annotation}")" 'length'; then
    pass_case
fi

case_start 'a process the command left running does not hold the step open'
started="$SECONDS"
run_suite android 'sleep 15 & exit 3'
if assert_equals 3 "$STEP_STATUS" 'status' && assert_equals 'prompt' "$([ $((SECONDS - started)) -lt 12 ] && echo prompt || echo "$((SECONDS - started))s")" 'wait'; then
    pass_case
fi

case_start 'ios: a missing .app fails closed, and so does an .apk where a .app belongs'
run_suite ios 'touch ran' E2E_APP_PATH=/nonexistent/Base.app
missing="$STEP_STATUS $(cat "$dir/log")"
dir="$(new_workspace "$ACTION" 'Run the e2e suite')"
: > "$dir/work/file.app"
run_step "$dir" E2E_PLATFORM=ios E2E_COMMAND='touch ran' E2E_APP_PATH="$dir/work/file.app" E2E_WORKERS=1 E2E_RETRIES=0 SIMLOCK_URL=https://farm.invalid SIMLOCK_TOKEN=t
if assert_contains "$missing" '1 ::error::The iOS app is not at /nonexistent/Base.app (expected a .app directory).' 'missing' \
    && assert_equals 1 "$STEP_STATUS" 'file status' \
    && assert_equals no "$([ -e "$dir/work/ran" ] && echo yes || echo no)" 'suite ran'; then
    pass_case
fi

case_start 'android: a missing .apk fails closed before the suite runs'
run_suite android 'touch ran' E2E_APP_PATH=/nonexistent/app-release.apk
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_contains "$(cat "$dir/log")" '::error::The Android app is not at /nonexistent/app-release.apk (expected an .apk file).' 'error' \
    && assert_equals no "$([ -e "$dir/work/ran" ] && echo yes || echo no)" 'suite ran'; then
    pass_case
fi

case_start 'an unknown platform fails closed'
run_suite tvos 'touch ran' E2E_APP_PATH=/tmp
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" "::error::e2e-suite platform must be 'ios' or 'android'; got 'tvos'." 'error'; then
    pass_case
fi

# capacity <platform> <workers> <targets>: runs the suite against a farm that reports $FARM,
# with no wait for full capacity.
capacity() {
    dir="$(new_workspace "$ACTION" 'Run the e2e suite')"
    # shellcheck disable=SC2016 # expanded when the stub runs.
    stub "$dir" curl 'printf "%s\n" "$*" > "$(dirname "$0")/../curl-args"; cat > "$(dirname "$0")/../curl-stdin"; printf "%s" "$FARM"'
    run_step "$dir" FARM="$FARM" E2E_PLATFORM="$1" E2E_COMMAND="printf '%s' \"\$E2E_WORKERS\" > workers; $(writes "$(report passed 1 0)")" \
        E2E_APP_PATH="$(app "$1" "$dir")" E2E_APP_ID=a E2E_TARGET=app E2E_WORKERS="$2" E2E_RETRIES=0 E2E_SESSION=s \
        E2E_CAPACITY_WAIT_MINUTES="$WAIT" E2E_FULL_CAPACITY_WAIT_MINUTES=0 E2E_JOB_TIMEOUT_MINUTES="$JOB_TIMEOUT" E2E_JOB_STARTED_AT= TEST_TARGETS="$3" SIMLOCK_URL=https://farm.invalid/ SIMLOCK_TOKEN=secret-token
}

case_start "ios: the farm's free simulators are split across the targets, and the token never reaches argv"
capacity ios 08 '[{"name":"a"},{"name":"b"}]'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm has 5 free ios devices; running 5 workers instead of 8.' 'notice' \
    && assert_equals 5 "$(cat "$dir/work/workers")" 'E2E_WORKERS' \
    && assert_contains "$(cat "$dir/curl-args")" 'https://farm.invalid/v1/status' 'url' \
    && assert_not_contains "$(cat "$dir/curl-args")" 'secret-token' 'curl argv' \
    && assert_equals 'Authorization: Bearer secret-token' "$(cat "$dir/curl-stdin")" 'header on stdin'; then
    pass_case
fi

case_start "android: the farm's Android capacity, not iOS's, bounds the workers"
capacity android 2 '[{"name":"a"}]'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm has 1 free android devices; running 1 workers instead of 2.' 'notice' \
    && assert_equals 1 "$(cat "$dir/work/workers")" 'E2E_WORKERS'; then
    pass_case
fi

case_start "the farm-wide device cap bounds the workers below the platform's free devices"
FARM='{"capacity":{"ios":{"limit":10,"used":9,"warm":1},"android":{"limit":5,"used":2},"global":{"maxRunning":12,"running":9,"reserved":2,"warm":1}}}' capacity android 4 '[]'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm has 2 free android devices; running 2 workers instead of 4.' 'notice' \
    && assert_equals 2 "$(cat "$dir/work/workers")" 'E2E_WORKERS'; then
    pass_case
fi

case_start 'workers within capacity are kept'
capacity ios 2 '[]'
if assert_equals 2 "$(cat "$dir/work/workers")" 'workers'; then pass_case; fi

# busy <workers> <wait minutes> <farm>...: a farm that reports each <farm> in turn, then the last one again;
# BUSY_FULL_WAIT sets the wait for full capacity, none by default.
busy() {
    local workers="$1" wait="$2"
    shift 2
    dir="$(new_workspace "$ACTION" 'Run the e2e suite')"
    printf '%s\n' "$@" > "$dir/farms"
    # shellcheck disable=SC2016 # expanded when the stub runs.
    stub "$dir" curl 'cat > /dev/null; d="$(dirname "$0")/.."; n=$(($(cat "$d/polls" 2>/dev/null || echo 0) + 1)); echo "$n" > "$d/polls"; t=$(wc -l < "$d/farms"); sed -n "$((n < t ? n : t))p" "$d/farms"'
    # shellcheck disable=SC2016 # expanded when the stub runs.
    stub "$dir" sleep 'echo "$1" >> "$(dirname "$0")/../sleeps"'
    mkdir -p "$dir/work/.e2e" && report passed 9 0 > "$dir/work/.e2e/report.json"
    run_step "$dir" E2E_PLATFORM=ios E2E_COMMAND="printf '%s' \"\$E2E_WORKERS\" > workers; $(writes "$(report passed 1 0)")" \
        E2E_APP_PATH="$(app ios "$dir")" E2E_APP_ID=a E2E_TARGET=app E2E_WORKERS="$workers" E2E_RETRIES=0 E2E_SESSION=s \
        E2E_CAPACITY_WAIT_MINUTES="$wait" E2E_FULL_CAPACITY_WAIT_MINUTES="${BUSY_FULL_WAIT:-0}" E2E_JOB_TIMEOUT_MINUTES="${BUSY_JOB_TIMEOUT:-$JOB_TIMEOUT}" E2E_JOB_STARTED_AT="${BUSY_JOB_STARTED_AT:-}" TEST_TARGETS="${BUSY_TARGETS:-[]}" SIMLOCK_URL=https://farm.invalid SIMLOCK_TOKEN=t
}

# capacity_polls: the 30-second capacity polls the last busy run slept; the step's
# 0.5-second waits for its output also reach the sleep stub, and are not counted.
capacity_polls() {
    { grep -x 30 "$dir/sleeps" 2> /dev/null || true; } | wc -l | tr -d ' '
}

case_start 'a busy farm waits until half the devices an idle farm would give are free'
busy 10 10 '{"capacity":{"ios":{"limit":4,"used":3}}}' '{"capacity":{"ios":{"limit":4,"used":4}}}' '{"capacity":{"ios":{"limit":4,"used":1}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 3 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals '30 30' "$(head -2 "$dir/sleeps" | tr '\n' ' ' | sed 's/ $//')" 'polls' \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm has 1 free ios devices; waiting up to 10 minutes for the 2 this run needs.' 'waiting' \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm has 3 free ios devices; running 3 workers instead of 10.' 'notice'; then
    pass_case
fi

case_start 'a farm that stops answering during the wait keeps the run waiting'
busy 10 10 '{"capacity":{"ios":{"limit":4,"used":4}}}' 'not json' '{"capacity":{"ios":{"limit":4,"used":2}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 2 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals 3 "$(cat "$dir/polls")" 'polls'; then
    pass_case
fi

case_start 'a farm that stops answering until the wait ends fails as infrastructure'
busy 3 1 '{"capacity":{"ios":{"limit":2,"used":2}}}' 'not json'
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_equals no "$([ -e "$dir/work/workers" ] && echo yes || echo no)" 'suite ran' \
    && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the farm stopped reporting its free ios capacity while this run waited for 1 devices.' 'error'; then
    pass_case
fi

case_start 'more targets than the farm has devices still run one worker each, without waiting'
BUSY_TARGETS='[{"name":"a"},{"name":"b"},{"name":"c"}]' busy 3 10 '{"capacity":{"ios":{"limit":2,"used":0}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 1 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals 0 "$(capacity_polls)" 'capacity polls'; then
    pass_case
fi

SIX_TARGETS='[{"name":"a"},{"name":"b"},{"name":"c"},{"name":"d"},{"name":"e"},{"name":"f"}]'
case_start 'fewer free devices than targets start one worker each instead of counting as none (#398)'
BUSY_TARGETS="$SIX_TARGETS" busy 1 10 '{"capacity":{"ios":{"limit":8,"used":7,"warm":4}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 1 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals 0 "$(capacity_polls)" 'capacity polls'; then
    pass_case
fi

case_start 'no free device still waits and then fails as infrastructure, however many targets split the farm (#398)'
BUSY_TARGETS="$SIX_TARGETS" busy 1 1 '{"capacity":{"ios":{"limit":8,"used":8}}}'
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_equals no "$([ -e "$dir/work/workers" ] && echo yes || echo no)" 'suite ran' \
    && assert_equals 2 "$(capacity_polls)" 'capacity polls' \
    && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the farm still had 0 free ios devices after 1 minutes, fewer than the 1 this run needs' 'error'; then
    pass_case
fi

case_start 'a full farm with fewer devices than targets waits too, instead of starting every target (#398)'
BUSY_TARGETS="$SIX_TARGETS" busy 1 1 '{"capacity":{"ios":{"limit":2,"used":2}}}'
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_equals no "$([ -e "$dir/work/workers" ] && echo yes || echo no)" 'suite ran' \
    && assert_equals 2 "$(capacity_polls)" 'capacity polls'; then
    pass_case
fi

case_start 'two targets still get four workers each from eight free devices (#398)'
BUSY_TARGETS='[{"name":"a"},{"name":"b"}]' busy 4 10 '{"capacity":{"ios":{"limit":8,"used":0}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 4 "$(cat "$dir/work/workers")" 'workers'; then
    pass_case
fi

case_start 'a farm that stays busy fails as infrastructure without starting the suite, and clears a stale report'
busy 3 1 '{"capacity":{"ios":{"limit":2,"used":2}}}'
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_equals 3 "$(cat "$dir/polls")" 'polls' \
    && assert_equals no "$([ -e "$dir/work/workers" ] && echo yes || echo no)" 'suite ran' \
    && assert_equals no "$([ -e "$dir/work/.e2e" ] && echo yes || echo no)" 'stale report' \
    && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the farm still had 0 free ios devices after 1 minutes, fewer than the 1 this run needs to finish within the job limit.' 'error'; then
    pass_case
fi

case_start 'a farm with every device free keeps the workers and does not wait'
BUSY_FULL_WAIT="$FULL_WAIT" busy 2 10 '{"capacity":{"ios":{"limit":2,"used":0}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 2 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals 0 "$(capacity_polls)" 'polls' \
    && assert_equals 0 "$(log_count '^::notice::')" 'notices'; then
    pass_case
fi

case_start 'a farm with half its devices free waits for all of them, and keeps the workers once they are free'
BUSY_FULL_WAIT="$FULL_WAIT" busy 2 10 '{"capacity":{"ios":{"limit":2,"used":1}}}' '{"capacity":{"ios":{"limit":2,"used":1}}}' '{"capacity":{"ios":{"limit":2,"used":0}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 2 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals 2 "$(capacity_polls)" 'polls' \
    && assert_contains "$(cat "$dir/log")" "::notice::The farm has 1 free ios devices; waiting up to $FULL_WAIT minutes for all 2 before running fewer workers." 'waiting' \
    && assert_equals 0 "$(log_count 'workers instead of')" 'downscale'; then
    pass_case
fi

case_start "an idle farm with fewer farm-wide slots than the platform's limit runs on them at once"
BUSY_FULL_WAIT="$FULL_WAIT" busy 10 10 '{"capacity":{"ios":{"limit":12,"used":0},"global":{"maxRunning":8,"running":0,"reserved":0,"warm":0}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 0 "$(capacity_polls)" 'polls' \
    && assert_equals 8 "$(cat "$dir/work/workers")" 'workers'; then
    pass_case
fi

case_start 'a farm that never frees every device runs fewer workers once the full-capacity wait ends'
BUSY_FULL_WAIT="$FULL_WAIT" busy 2 10 '{"capacity":{"ios":{"limit":2,"used":1}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 1 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals "$((FULL_WAIT * 2))" "$(capacity_polls)" 'polls' \
    && assert_contains "$(cat "$dir/log")" "::notice::Waited $FULL_WAIT minutes for all 2 free ios devices." 'waited' \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm has 1 free ios devices; running 1 workers instead of 2.' 'notice'; then
    pass_case
fi

case_start 'a full-capacity wait of 0 runs fewer workers at once'
BUSY_FULL_WAIT=0 busy 2 10 '{"capacity":{"ios":{"limit":2,"used":1}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 1 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals 0 "$(capacity_polls)" 'polls' \
    && assert_equals 0 "$(log_count 'waiting up to\|Waited')" 'wait notices' \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm has 1 free ios devices; running 1 workers instead of 2.' 'notice'; then
    pass_case
fi

case_start 'a farm that stops answering during the full-capacity wait runs the devices it last reported'
BUSY_FULL_WAIT="$FULL_WAIT" busy 2 10 '{"capacity":{"ios":{"limit":2,"used":1}}}' 'not json'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 1 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals 2 "$(cat "$dir/polls")" 'polls' \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm stopped reporting its free ios capacity while this run waited for all 2 devices.' 'stopped'; then
    pass_case
fi

case_start 'a run near the job time limit does not wait for full capacity'
BUSY_FULL_WAIT="$FULL_WAIT" BUSY_JOB_TIMEOUT=60 BUSY_JOB_STARTED_AT="$(( $(date +%s) - 3280 ))" busy 2 10 '{"capacity":{"ios":{"limit":2,"used":1}}}'
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 1 "$(cat "$dir/work/workers")" 'workers' \
    && assert_equals 0 "$(capacity_polls)" 'polls'; then
    pass_case
fi

case_start 'a malformed full-capacity wait fails before polling the farm'
BUSY_FULL_WAIT=5m busy 2 10 '{"capacity":{"ios":{"limit":2,"used":1}}}'
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_equals no "$([ -e "$dir/polls" ] && echo yes || echo no)" 'polled' \
    && assert_contains "$(cat "$dir/log")" "::error::full-capacity-wait-minutes must be a whole number; got '5m'." 'error'; then
    pass_case
fi

case_start 'a farm that does not report capacity leaves the workers as asked'
run_suite android "printf '%s' \"\$E2E_WORKERS\" > workers; $(writes "$(report passed 1 0)")" E2E_WORKERS=03
if assert_equals 0 "$STEP_STATUS" 'status' \
    && assert_equals 3 "$(cat "$dir/work/workers")" 'workers' \
    && assert_contains "$(cat "$dir/log")" '::notice::The farm did not report its free android capacity; running 3 workers as asked.' 'notice'; then
    pass_case
fi

VALIDATE='Validate the e2e call'
case_start 'a busy farm stops the wait when the job time limit is nearly used up, and fails as infrastructure'
BUSY_JOB_TIMEOUT=60 BUSY_JOB_STARTED_AT="$(( $(date +%s) - 3280 ))" busy 10 10 '{"capacity":{"ios":{"limit":4,"used":4}}}'
if assert_equals 1 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals no "$([ -e "$dir/sleeps" ] && echo yes || echo no)" 'no 30 s poll past the limit' \
    && assert_contains "$(cat "$dir/log")" "::error::Infrastructure failure: the farm had 0 free ios devices, fewer than the 2 this run needs, and the job's 60-minute timeout left no time to keep waiting." 'error' \
    && assert_equals no "$([ -e "$dir/work/workers" ] && echo yes || echo no)" 'suite not started'; then
    pass_case
fi

# timed <job-timeout> <timeout-stub-body> <command> [VAR=value ...]: a run whose
# timeout command is stubbed; the stub records its arguments in timeout-args.
# EXPIRE in the body moves the step's clock an hour on, as a real expiry would.
REAL_DATE="$(command -v date)"
# shellcheck disable=SC2016 # expanded when the stub runs.
EXPIRE='echo 3600 > "$(dirname "$0")/../skew"'
timed() {
    local minutes="$1" body="$2" command="$3"
    shift 3
    dir="$(new_workspace "$ACTION" 'Run the e2e suite')"
    stub "$dir" curl 'exit 7'
    stub "$dir" date "if [ \"\$*\" = +%s ]; then echo \$(( \$($REAL_DATE +%s) + \$(cat \"$dir/skew\" 2>/dev/null || echo 0) )); else exec $REAL_DATE \"\$@\"; fi"
    stub "$dir" timeout "printf '%s\n' \"\$*\" > \"$dir/timeout-args\"; shift 5; $body"
    run_step "$dir" E2E_PLATFORM=android E2E_COMMAND="$command" E2E_APP_PATH="$(app android "$dir")" \
        E2E_APP_ID=com.example.app E2E_TARGET=app E2E_WORKERS=2 E2E_RETRIES=0 E2E_SESSION=s \
        E2E_CAPACITY_WAIT_MINUTES="$WAIT" E2E_FULL_CAPACITY_WAIT_MINUTES="$FULL_WAIT" E2E_JOB_TIMEOUT_MINUTES="$minutes" E2E_JOB_STARTED_AT= SIMLOCK_URL=https://farm.invalid SIMLOCK_TOKEN=t "$@"
}

case_start 'a suite still running 5 minutes before the job timeout is interrupted, keeps its report and fails as infrastructure'
timed 60 "\"\$@\"; $EXPIRE; exit 124" "$(writes "$(report interrupted 3 0)")" E2E_TOLERATED=true
read -r flag signal kill grace limit _ < "$dir/timeout-args" || true
if assert_equals 124 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals '-s INT -k 120' "$flag $signal $kill $grace" 'signal and grace' \
    && assert_equals 1 "$([ "$limit" -gt 3240 ] && [ "$limit" -le 3300 ] && echo 1)" "limit $limit s within 55 minutes" \
    && assert_contains "$(cat "$dir/log")" "::error::Infrastructure failure: the e2e suite was interrupted 55 minutes after this step started, 5 minutes before the job's 60-minute timeout. Its partial report is kept." 'error' \
    && assert_contains "$(cat "$dir/summary")" 'E2E report: interrupted, 3 executed, 0 failed, 0 flaky.' 'summary' \
    && assert_contains "$(cat "$dir/work/.e2e/report.json")" '"interrupted"' 'partial report kept'; then
    pass_case
fi

case_start 'a suite interrupted before it wrote a report says so'
timed 60 "\"\$@\"; $EXPIRE; exit 124" 'true'
if assert_equals 124 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_contains "$(cat "$dir/log")" "5 minutes before the job's 60-minute timeout. It had written no report." 'error'; then
    pass_case
fi

case_start 'a retry with under 30 seconds left before the deadline never starts, and the first report stands'
# shellcheck disable=SC2016 # expanded when the stub runs.
timed 60 '"$@"; code=$?; echo 3280 > "$(dirname "$0")/../skew"; exit "$code"' "echo run >> runs; $(writes "$(lost error '[]' "$ENGINE_LOST" 1)"); exit 3" E2E_RETRY_ENGINE_FAILURES=true
if assert_equals '3 1' "$STEP_STATUS $(wc -l < "$dir/work/runs" | tr -d ' ')" 'status and runs' \
    && assert_contains "$(cat "$dir/log")" '::error::Infrastructure failure: the e2e run ended with status error' 'error'; then
    pass_case
fi

case_start 'a job that used up its time before the suite could start fails as infrastructure without starting it'
timed 60 'exit 99' 'touch ran' E2E_JOB_STARTED_AT="$(( $(date +%s) - 3400 ))"
if assert_equals 1 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_contains "$(cat "$dir/log")" "::error::Infrastructure failure: the job had already run 55 minutes since the job started, 5 minutes before its 60-minute timeout, so the e2e suite was not started." 'error' \
    && assert_equals no "$([ -e "$dir/work/ran" ] || [ -e "$dir/timeout-args" ] && echo yes || echo no)" 'suite not started'; then
    pass_case
fi

case_start 'a suite that finishes inside the time limit passes as before'
timed 45 'exec "$@"' "$(writes "$(report passed 3 0)")"
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_contains "$(cat "$dir/timeout-args")" '-s INT -k 120 ' 'ran under timeout'; then
    pass_case
fi

for code in 124 137; do
    case_start "a suite that exits $code before its time limit is not reported as timed out"
    timed 45 "\"\$@\"; exit $code" "$(writes "$(report failed 3 1)")"
    if assert_equals "$code" "$STEP_STATUS" 'status' \
        && assert_equals 0 "$(log_count 'was interrupted')" 'no timeout message'; then
        pass_case
    fi
done

case_start 'job-timeout-minutes 0 runs the suite without a time limit'
timed 0 'exit 99' "$(writes "$(report passed 3 0)")"
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals no "$([ -e "$dir/timeout-args" ] && echo yes || echo no)" 'timeout not used'; then
    pass_case
fi

case_start 'the time limit counts from job-started-at, so setup before the step uses up the budget'
timed 60 "\"\$@\"; $EXPIRE; exit 124" "$(writes "$(report interrupted 3 0)")" E2E_JOB_STARTED_AT="$(( $(date +%s) - 600 ))"
read -r _ _ _ _ limit _ < "$dir/timeout-args" || true
if assert_equals 124 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_equals 1 "$([ "$limit" -gt 2640 ] && [ "$limit" -le 2700 ] && echo 1)" "limit $limit s within 45 minutes" \
    && assert_contains "$(cat "$dir/log")" "interrupted 55 minutes after the job started, 5 minutes before the job's 60-minute timeout" 'error'; then
    pass_case
fi

case_start 'job-started-at that is not a Unix time fails before the suite starts'
timed 60 'exit 99' 'touch ran' E2E_JOB_STARTED_AT=yesterday
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_contains "$(cat "$dir/log")" "::error::job-started-at must be a Unix time in seconds; got 'yesterday'." 'error' \
    && assert_equals no "$([ -e "$dir/work/ran" ] && echo yes || echo no)" 'suite not started'; then
    pass_case
fi

for bad in 5 abc; do
    case_start "job-timeout-minutes '$bad' fails before the suite starts"
    timed "$bad" 'exit 99' 'touch ran'
    if assert_equals 1 "$STEP_STATUS" 'status' \
        && assert_contains "$(cat "$dir/log")" '::error::job-timeout-minutes must be' 'error' \
        && assert_equals no "$([ -e "$dir/work/ran" ] && echo yes || echo no)" 'suite not started'; then
        pass_case
    fi
done

validate() {
    dir="$(new_workspace "$ACTION" "$VALIDATE")"
    run_step "$dir" PLATFORM=ios ABIS= E2E_DIR=e2e E2E_WORKERS=2 E2E_RETRIES=1 \
        SIMLOCK_URL=https://farm.invalid HAS_SIMLOCK_TOKEN=true "$@"
}

case_start 'validate accepts a complete e2e call on either platform'
validate
ios_status="$STEP_STATUS"
validate PLATFORM=android ABIS=x86_64,arm64-v8a
android_status="$STEP_STATUS"
if assert_equals '0 0' "$ios_status $android_status" "status ($(cat "$dir/log"))"; then pass_case; fi

case_start 'validate names every missing or malformed e2e input at once'
validate E2E_DIR='' SIMLOCK_URL=farm.invalid HAS_SIMLOCK_TOKEN=false E2E_WORKERS=00 E2E_RETRIES=x
log="$(cat "$dir/log")"
if assert_equals 1 "$STEP_STATUS" 'status' \
    && assert_contains "$log" "::error::An e2e call needs e2e-dir: the directory of the e2e project." 'e2e-dir' \
    && assert_contains "$log" "::error::An e2e call needs simlock-url, an http(s) URL of the simlock gateway or worker; got 'farm.invalid'." 'url' \
    && assert_contains "$log" "::error::An e2e call needs the simlock-token secret: pass it by name from the calling workflow." 'token' \
    && assert_contains "$log" "::error::e2e-workers must be at least 1; got '00'." 'workers' \
    && assert_contains "$log" "::error::e2e-retries must be a whole number; got 'x'." 'retries'; then
    pass_case
fi

case_start "validate rejects an Android app the farm's arm64 emulators cannot run"
validate PLATFORM=android ABIS=x86_64
if assert_equals 1 "$STEP_STATUS" 'android status' \
    && assert_contains "$(cat "$dir/log")" "::error::An e2e call runs the app on the farm's arm64-v8a emulators; android-abis 'x86_64' builds no arm64-v8a." 'android'; then
    pass_case
fi

case_start 'validate accepts an empty ABI list (every ABI the project declares)'
validate PLATFORM=android ABIS=''
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))"; then pass_case; fi

case_start 'validate rejects an unknown platform'
validate PLATFORM=tvos
if assert_equals 1 "$STEP_STATUS" 'platform status' \
    && assert_contains "$(cat "$dir/log")" "::error::e2e-suite platform must be 'ios' or 'android'; got 'tvos'." 'platform'; then
    pass_case
fi

case_start 'an unknown mode fails closed'
dir="$(new_workspace "$ACTION" 'Reject an unknown mode')"
run_step "$dir" MODE=start
if assert_equals 1 "$STEP_STATUS" 'status' && assert_contains "$(cat "$dir/log")" "::error::e2e-suite mode must be 'validate', 'run' or 'release'; got 'start'." 'error'; then
    pass_case
fi

case_start "the run step hands the suite its whole environment contract, each from the action's input"
contract="$(ACTION="$ACTION" python3 -c '
import os, yaml
steps = yaml.safe_load(open(os.environ["ACTION"]))["runs"]["steps"]
env = next(s for s in steps if s["name"] == "Run the e2e suite")["env"]
print(" ".join(f"{k}={v}" for k, v in sorted(env.items())))')"
# shellcheck disable=SC2016 # the literal expressions the action must carry.
if assert_equals 'E2E_APP_ID=${{ inputs.app-id }} E2E_APP_PATH=${{ inputs.app-path }} E2E_CAPACITY_WAIT_MINUTES=${{ inputs.capacity-wait-minutes }} E2E_COMMAND=${{ inputs.command }} E2E_FULL_CAPACITY_WAIT_MINUTES=${{ inputs.full-capacity-wait-minutes }} E2E_JOB_STARTED_AT=${{ inputs.job-started-at }} E2E_JOB_TIMEOUT_MINUTES=${{ inputs.job-timeout-minutes }} E2E_PLATFORM=${{ inputs.platform }} E2E_RETRIES=${{ inputs.retries }} E2E_RETRY_ENGINE_FAILURES=${{ inputs.retry-engine-failures }} E2E_SESSION=${{ inputs.session }} E2E_TARGET=${{ inputs.target }} E2E_TELEMETRY_DISABLED=1 E2E_TOLERATED=${{ inputs.tolerated }} E2E_WORKERS=${{ inputs.workers }} SIMLOCK_TOKEN=${{ inputs.simlock-token }} SIMLOCK_URL=${{ inputs.simlock-url }} TEST_TARGETS=${{ inputs.targets }}' "$contract" 'env'; then
    pass_case
fi

case_start 'each mode runs only its own steps'
modes="$(ACTION="$ACTION" python3 -c '
import os, yaml
for step in yaml.safe_load(open(os.environ["ACTION"]))["runs"]["steps"]:
    print(step["name"], "|", step["if"])')"
if assert_equals "Validate the e2e call | inputs.mode == 'validate'
Install the e2e project | inputs.mode == 'run'
Install @mobile-ci/e2e-simlock | inputs.mode == 'run'
Run the e2e suite | inputs.mode == 'run'
Release the devices the suite left leased | inputs.mode == 'release'
Reject an unknown mode | inputs.mode != 'validate' && inputs.mode != 'run' && inputs.mode != 'release'" "$modes" 'step conditions'; then
    pass_case
fi

RELEASE='Release the devices the suite left leased'
release() {
    dir="$(new_workspace "$ACTION" "$RELEASE")"
    mkdir -p "$dir/work/.e2e"
    # shellcheck disable=SC2016 # expanded when the stub runs.
    stub "$dir" curl 'printf "%s\n" "$*" >> "$(dirname "$0")/../curl-args"; cat > /dev/null; printf "${CODE:-204}"'
    : > "$dir/curl-args"
}

case_start 'release with no lease list releases nothing'
release
run_step "$dir" SIMLOCK_URL=https://farm.invalid SIMLOCK_TOKEN=secret-token
if assert_equals 0 "$STEP_STATUS" 'status' && assert_equals '' "$(cat "$dir/curl-args")" 'curl calls'; then pass_case; fi

case_start 'release deletes every listed lease, with the token off argv, and skips a hostile id'
release
printf '%s' '["abc123",{"id":"def456"},"../x",42]' > "$dir/work/.e2e/simlock-leases.json"
run_step "$dir" SIMLOCK_URL=https://farm.invalid/ SIMLOCK_TOKEN=secret-token
if assert_equals 0 "$STEP_STATUS" "status ($(cat "$dir/log"))" \
    && assert_contains "$(cat "$dir/curl-args")" '-X DELETE -H @- https://farm.invalid/v1/leases/abc123' 'first lease' \
    && assert_contains "$(cat "$dir/curl-args")" 'https://farm.invalid/v1/leases/def456' 'second lease' \
    && assert_equals 2 "$(wc -l < "$dir/curl-args" | tr -d ' ')" 'only the two valid ids' \
    && assert_not_contains "$(cat "$dir/curl-args")" 'secret-token' 'curl argv' \
    && assert_contains "$(cat "$dir/log")" 'Released lease abc123.' 'log'; then
    pass_case
fi

case_start 'release reports an already released lease and warns on any other failure, without failing'
release
printf '%s' '["gone","stuck"]' > "$dir/work/.e2e/simlock-leases.json"
# shellcheck disable=SC2016 # expanded when the stub runs.
stub "$dir" curl 'cat > /dev/null; case "$*" in *gone*) printf 404 ;; *) printf 500 ;; esac'
run_step "$dir" SIMLOCK_URL=https://farm.invalid SIMLOCK_TOKEN=t
if assert_equals 0 "$STEP_STATUS" 'status' \
    && assert_contains "$(cat "$dir/log")" 'Lease gone was already released.' '404' \
    && assert_contains "$(cat "$dir/log")" '::warning::Could not release lease stuck (HTTP 500); it expires at its TTL.' '500'; then
    pass_case
fi

case_start 'release warns on a malformed lease list and does not fail the job'
release
printf '%s' 'not json' > "$dir/work/.e2e/simlock-leases.json"
run_step "$dir" SIMLOCK_URL=https://farm.invalid SIMLOCK_TOKEN=t
if assert_equals 0 "$STEP_STATUS" 'status' \
    && assert_contains "$(cat "$dir/log")" '::warning::.e2e/simlock-leases.json is not a JSON array of lease ids; nothing released.' 'warning'; then
    pass_case
fi

finish_suite
