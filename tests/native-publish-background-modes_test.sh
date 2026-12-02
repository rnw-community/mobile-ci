#!/usr/bin/env bash
# native-publish.yml's ios-publish fails a build whose Info.plist declares
# UIBackgroundModes beyond (or short of) ios-background-modes, before upload or
# submit. The step runs for real against a zip fixture shaped like an .ipa, with
# plutil (macOS only) stubbed to answer from $PLUTIL_MODES.
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/harness.sh"

WORKFLOW_YML="$REPO_ROOT/.github/workflows/native-publish.yml"
STEP='Check iOS background modes'

modes_workspace() {
    local dir
    dir="$(new_workflow_workspace "$WORKFLOW_YML" ios-publish "$STEP")"
    python3 - "$dir/app.ipa" <<'PYTHON'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], 'w') as archive:
    archive.writestr('Payload/Example.app/Info.plist', 'plist')
    archive.writestr('Payload/Example.app/Watch/Companion.app/Info.plist', 'plist')
PYTHON
    # shellcheck disable=SC2016 # the stub body is expanded when the stub runs.
    stub "$dir" plutil '
if [ "${PLUTIL_MODES:-}" = MISSING ]; then
    echo "Could not extract value, error: No value at that key path or invalid key path: UIBackgroundModes" >&2
    exit 1
fi
if [ "${PLUTIL_MODES:-}" = BROKEN ]; then
    echo "plutil: unreadable plist" >&2
    exit 1
fi
printf "%s\n" "$PLUTIL_MODES"'
    printf '%s\n' "$dir"
}

check() {
    local dir="$1" allowed="$2" modes="$3"
    run_step "$dir" ALLOWED_MODES="$allowed" ARTIFACT_PATH="$dir/app.ipa" PLUTIL_MODES="$modes"
}

case_start 'the step is gated on a non-empty ios-background-modes and sits between build and upload'
if WORKFLOW="$WORKFLOW_YML" python3 - <<'PYTHON'
import os
import sys

import yaml

workflow = yaml.safe_load(open(os.environ['WORKFLOW'], encoding='utf-8'))
inputs = workflow[True]['workflow_call']['inputs']
steps = workflow['jobs']['ios-publish']['steps']
names = [step.get('name') for step in steps]
gate = names.index('Check iOS background modes')
if not names.index('EAS build (iOS)') < gate < names.index('Upload iOS build artifact') < names.index('EAS submit (iOS)'):
    sys.exit('the check must run after EAS build and before the upload and EAS submit')
if steps[gate].get('if') != "inputs.ios-background-modes != ''":
    sys.exit('the check is not gated on a non-empty ios-background-modes')
if inputs['ios-background-modes'].get('default') != '':
    sys.exit('ios-background-modes must default to empty')
PYTHON
then pass_case; else fail_case 'step placement or gating'; fi

case_start 'the exact declared set passes'
dir="$(modes_workspace)"
check "$dir" 'processing remote-notification' '["processing","remote-notification"]'
assert_equals 0 "$STEP_STATUS" "exit status (log: $(cat "$dir/log"))" && pass_case

case_start 'order and separators do not matter'
dir="$(modes_workspace)"
check "$dir" 'remote-notification, processing
fetch' '["processing","fetch","remote-notification"]'
assert_equals 0 "$STEP_STATUS" "exit status (log: $(cat "$dir/log"))" && pass_case

case_start 'an extra audio mode fails and is named with the guideline'
dir="$(modes_workspace)"
check "$dir" 'processing remote-notification' '["processing","audio","remote-notification"]'
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'does not allow: audio.' 'extra named' \
    && assert_contains "$(cat "$dir/log")" 'Guideline 2.5.4' 'guideline pointer' \
    && assert_not_contains "$(cat "$dir/log")" 'lacks UIBackgroundModes' 'nothing missing' \
    && pass_case

case_start 'a declared mode the build lacks fails and is named'
dir="$(modes_workspace)"
check "$dir" 'processing remote-notification' '["processing"]'
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'lacks UIBackgroundModes that ios-background-modes declares: remote-notification.' 'missing named' \
    && pass_case

case_start 'extra and missing modes are both reported'
dir="$(modes_workspace)"
check "$dir" 'processing' '["audio"]'
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'does not allow: audio.' 'extra named' \
    && assert_contains "$(cat "$dir/log")" 'declares: processing.' 'missing named' \
    && pass_case

case_start 'no UIBackgroundModes key counts as the empty set: a declared mode is missing'
dir="$(modes_workspace)"
check "$dir" 'processing' MISSING
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'declares: processing.' 'missing named' \
    && pass_case

case_start 'no key and an input that parses to an empty set passes'
dir="$(modes_workspace)"
check "$dir" ' , ' MISSING
assert_equals 0 "$STEP_STATUS" "exit status (log: $(cat "$dir/log"))" \
    && assert_contains "$(cat "$dir/log")" 'match the declared set: none.' 'message' \
    && pass_case

case_start 'an input that parses to an empty set rejects any shipped mode'
dir="$(modes_workspace)"
check "$dir" ' , ' '["audio"]'
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'does not allow: audio.' 'extra named' \
    && pass_case

case_start 'a plutil failure other than a missing key fails closed'
dir="$(modes_workspace)"
check "$dir" 'processing' BROKEN
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'Could not read UIBackgroundModes' 'error' \
    && pass_case

case_start 'an ipa without an app Info.plist fails closed'
dir="$(modes_workspace)"
python3 - "$dir/empty.ipa" <<'PYTHON'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], 'w') as archive:
    archive.writestr('Payload/Example.app/Info.plist.bak', 'x')
PYTHON
run_step "$dir" ALLOWED_MODES=processing ARTIFACT_PATH="$dir/empty.ipa" PLUTIL_MODES='[]'
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'Could not extract Payload' 'error' \
    && pass_case

finish_suite
