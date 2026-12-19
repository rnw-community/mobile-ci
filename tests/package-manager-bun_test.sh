#!/usr/bin/env bash
# Every reusable workflow that installs JS dependencies resolves the package
# manager in a copy of one "Resolve package manager" step. These cases run each
# copy against bun repositories, and assert from the parsed YAML that every job
# that sets up pnpm also sets up bun the same way, before Node.
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/harness.sh"

STEP='Resolve package manager'

resolve_jobs() {
    python3 - <<'PYTHON'
import glob
import os

import yaml

for path in sorted(glob.glob(os.path.join(os.environ['REPO_ROOT'], '.github/workflows/*.yml'))):
    workflow = yaml.safe_load(open(path, encoding='utf-8'))
    for job_id, job in (workflow.get('jobs') or {}).items():
        for step in job.get('steps') or []:
            if step.get('name') == 'Resolve package manager':
                print(f"{path}\t{job_id}\t{step['env'].get('LOCKFILE_REQUIRED', '')}")
PYTHON
}

resolve() {
    local dir="$1" required="$2"
    shift 2
    run_step "$dir" LOCKFILE_REQUIRED="$required" "$@"
}

jobs="$(resolve_jobs)"
if [ -z "$jobs" ]; then
    echo "::error::no workflow job has a '$STEP' step"
    exit 1
fi

while IFS=$'\t' read -r workflow job required; do
    label="$(basename "$workflow") $job"

    case_start "$label: a root bun.lock resolves bun"
    dir="$(new_workflow_workspace "$workflow" "$job" "$STEP")"
    echo '{}' > "$dir/work/bun.lock"
    resolve "$dir" "$required" PACKAGE_MANAGER=
    assert_equals 0 "$STEP_STATUS" 'exit status' \
        && assert_equals bun "$(step_output "$dir" pm)" 'pm' && pass_case

    case_start "$label: the binary bun.lockb resolves bun"
    dir="$(new_workflow_workspace "$workflow" "$job" "$STEP")"
    echo x > "$dir/work/bun.lockb"
    resolve "$dir" "$required" PACKAGE_MANAGER=
    assert_equals 0 "$STEP_STATUS" 'exit status' \
        && assert_equals bun "$(step_output "$dir" pm)" 'pm' && pass_case

    case_start "$label: packageManager bun@ in package.json resolves bun"
    dir="$(new_workflow_workspace "$workflow" "$job" "$STEP")"
    echo '{"packageManager": "bun@1.5.0"}' > "$dir/work/package.json"
    echo '{}' > "$dir/work/bun.lock"
    resolve "$dir" "$required" PACKAGE_MANAGER=
    assert_equals 0 "$STEP_STATUS" 'exit status' \
        && assert_equals bun "$(step_output "$dir" pm)" 'pm' && pass_case

    case_start "$label: the bun input is accepted"
    dir="$(new_workflow_workspace "$workflow" "$job" "$STEP")"
    echo '{}' > "$dir/work/bun.lock"
    resolve "$dir" "$required" PACKAGE_MANAGER=bun
    assert_equals 0 "$STEP_STATUS" 'exit status' \
        && assert_equals bun "$(step_output "$dir" pm)" 'pm' && pass_case

    case_start "$label: bun.lock beside pnpm-lock.yaml is ambiguous"
    dir="$(new_workflow_workspace "$workflow" "$job" "$STEP")"
    echo '{}' > "$dir/work/bun.lock"
    echo 'lockfileVersion: 9' > "$dir/work/pnpm-lock.yaml"
    resolve "$dir" "$required" PACKAGE_MANAGER=
    if [ "$STEP_STATUS" -eq 0 ]; then
        fail_case 'resolved a package manager from two lockfiles'
    else
        assert_contains "$(cat "$dir/log")" 'multiple root lockfiles found (pnpm-lock.yaml bun.lock)' 'error' && pass_case
    fi

    if [ -n "$required" ]; then
        case_start "$label: bun without a bun lockfile fails closed"
        dir="$(new_workflow_workspace "$workflow" "$job" "$STEP")"
        resolve "$dir" "$required" PACKAGE_MANAGER=bun
        if [ "$STEP_STATUS" -eq 0 ]; then
            fail_case 'accepted bun with no lockfile'
        else
            assert_contains "$(cat "$dir/log")" 'none of: bun.lock bun.lockb' 'error' && pass_case
        fi
    fi
done <<< "$jobs"

case_start 'every job that sets up pnpm sets up bun from package.json before Node, and skips corepack for bun'
problems="$(python3 - <<'PYTHON'
import glob
import os

import yaml

problems = []
for path in sorted(glob.glob(os.path.join(os.environ['REPO_ROOT'], '.github/workflows/*.yml'))):
    workflow = yaml.safe_load(open(path, encoding='utf-8'))
    for job_id, job in (workflow.get('jobs') or {}).items():
        steps = job.get('steps') or []
        names = [step.get('name') for step in steps]
        if 'Setup pnpm' not in names:
            continue
        where = f"{os.path.basename(path)} {job_id}"
        pnpm = steps[names.index('Setup pnpm')]
        if 'Setup Bun' not in names:
            problems.append(f"{where}: no Setup Bun step")
            continue
        bun = steps[names.index('Setup Bun')]
        if bun.get('if') != pnpm['if'].replace("pm == 'pnpm'", "pm == 'bun'"):
            problems.append(f"{where}: Setup Bun runs on {bun.get('if')!r}")
        if not bun.get('uses', '').startswith('oven-sh/setup-bun@'):
            problems.append(f"{where}: Setup Bun uses {bun.get('uses')!r}")
        if (bun.get('with') or {}).get('bun-version-file') != 'package.json':
            problems.append(f"{where}: Setup Bun does not read the version from package.json")
        if 'Setup Node' in names and names.index('Setup Bun') > names.index('Setup Node'):
            problems.append(f"{where}: Setup Bun runs after Setup Node")
        if 'Enable corepack' in names and "pm != 'bun'" not in steps[names.index('Enable corepack')].get('if', ''):
            problems.append(f"{where}: corepack is enabled for bun")
print('\n'.join(problems))
PYTHON
)"
if [ -n "$problems" ]; then
    fail_case "$problems"
else
    pass_case
fi

finish_suite
