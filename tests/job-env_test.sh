#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=tests/lib/harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/harness.sh"

action="$REPO_ROOT/actions/job-env/action.yml"
for scenario in success failure skipped api-error delayed second-page timeout; do
    case_start "job-env waits for the exact job: $scenario"
    dir="$(new_workspace "$action" 'Wait for the job')"
    # shellcheck disable=SC2016
    stub "$dir" curl '
        echo call >> calls
        [[ "$*" == *"--retry-max-time 120 --retry-all-errors"*"-H @-"* && "$*" != *token* ]] || exit 2
        [ "$(cat)" = "Authorization: Bearer token" ] || exit 2
        url="${*: -1}"
        while [ "$1" != -o ]; do shift; done
        exec > "$2"
        case "$url" in
            "https://api.example.org/repos/org/app/actions/runs/42/jobs?filter=latest&per_page=100&page="[12]) ;;
            *) exit 2 ;;
        esac
        case "$SCENARIO" in
            api-error) exit 22 ;;
            timeout) echo "{\"jobs\":[{\"name\":\"Seed\",\"status\":\"in_progress\"}]}"; exit 0 ;;
            delayed) [ -f slept ] || { echo "{\"jobs\":[]}"; exit 0; }; conclusion=success ;;
            second-page)
                case "$url" in *page=1) jq -n "{jobs: [range(100) | {name: \"Other\", status: \"completed\", conclusion: \"failure\"}]}"; exit 0 ;; esac
                conclusion=success ;;
            *) conclusion=$SCENARIO ;;
        esac
        echo "{\"jobs\":[{\"name\":\"Seed other\",\"status\":\"completed\",\"conclusion\":\"failure\"},{\"name\":\"Seed\",\"status\":\"completed\",\"conclusion\":\"$conclusion\",\"html_url\":\"https://example.org/job\"}]}"'
    stub "$dir" sleep "[ \"\$1\" = 30 ] && [ ! -f slept ] && touch slept"
    minutes=1
    if [ "$scenario" = timeout ]; then minutes=0; fi
    run_step "$dir" JOB_NAME=Seed TIMEOUT_MINUTES="$minutes" GH_TOKEN=token GITHUB_API_URL=https://api.example.org GITHUB_REPOSITORY=org/app GITHUB_RUN_ID=42 SCENARIO="$scenario"
    case "$scenario" in
        success|delayed|second-page)
            if [ "$STEP_STATUS" = 0 ] &&
                [ -d "$(step_output "$dir" directory)" ] &&
                { [ "$scenario" != delayed ] || [ -f "$dir/work/slept" ]; }; then
                pass_case
            else
                fail_case 'missing directory or poll'
            fi ;;
        failure|skipped)
            assert_equals 1 "$STEP_STATUS" 'wait' &&
                assert_contains "$(cat "$dir/log")" "::error::Required jobs did not succeed: job Seed finished with $scenario https://example.org/job" 'diagnostic' && pass_case ;;
        api-error)
            assert_equals 1 "$STEP_STATUS" 'wait' &&
                assert_contains "$(cat "$dir/log")" 'Infrastructure failure: could not list the jobs of this run' 'diagnostic' &&
                assert_equals call "$(cat "$dir/work/calls")" 'one call' && pass_case ;;
        timeout)
            assert_equals 1 "$STEP_STATUS" 'wait' &&
                assert_contains "$(cat "$dir/log")" 'Timed out after 0 minutes waiting for job Seed' 'timeout' && pass_case ;;
    esac
done

for scenario in valid malformed two empty missing; do
    case_start "job-env validates the entire artifact before exporting: $scenario"
    dir="$(new_workspace "$action" 'Export the test data')"
    file="$dir/work/data"
    case "$scenario" in
        valid) printf 'ID=42\n_URL=a=b c' > "$file" ;;
        malformed) printf 'ID=42\n1BAD=private' > "$file" ;;
        two) echo ID=42 > "$file"; echo OTHER=1 > "$dir/work/other" ;;
        empty) touch "$file" ;;
        missing) ;;
    esac
    run_step "$dir" DIRECTORY="$dir/work"
    if [ "$scenario" = valid ]; then
        assert_equals 0 "$STEP_STATUS" 'export' &&
            assert_equals "$(cat "$file")" "$(cat "$dir/env")" 'values' && pass_case
    else
        assert_equals 1 "$STEP_STATUS" 'export' &&
            assert_equals '' "$(cat "$dir/env")" 'no partial writes' &&
            assert_not_contains "$(cat "$dir/log")" private 'no data in log' && pass_case
    fi
done
finish_suite
