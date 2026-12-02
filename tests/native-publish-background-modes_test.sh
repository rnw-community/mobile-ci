#!/usr/bin/env bash
# native-publish.yml's ios-publish fails a build whose Info.plist declares
# UIBackgroundModes beyond (or short of) ios-background-modes, before upload or
# submit. The step runs for real against a zip fixture shaped like an .ipa that
# holds a real XML or binary plist generated here.
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/harness.sh"

WORKFLOW_YML="$REPO_ROOT/.github/workflows/native-publish.yml"
STEP='Check iOS background modes'

# make_ipa <path> <python expression for the UIBackgroundModes value | ABSENT> [binary]
make_ipa() {
    python3 -I - "$1" "$2" "${3:-xml}" <<'PYTHON'
import plistlib
import sys
import zipfile

path, expression, form = sys.argv[1:4]
info = {'CFBundleIdentifier': 'com.example.app'}
if expression != 'ABSENT':
    info['UIBackgroundModes'] = eval(expression)
fmt = plistlib.FMT_BINARY if form == 'binary' else plistlib.FMT_XML
with zipfile.ZipFile(path, 'w') as archive:
    archive.writestr('Payload/Example.app/Info.plist', plistlib.dumps(info, fmt=fmt))
    archive.writestr('Payload/Example.app/Watch/Companion.app/Info.plist', plistlib.dumps({}, fmt=fmt))
PYTHON
}

# check <allowed> <modes expression | ABSENT> [binary]
check() {
    local dir
    dir="$(new_workflow_workspace "$WORKFLOW_YML" ios-publish "$STEP")"
    make_ipa "$dir/app.ipa" "$2" "${3:-xml}"
    run_step "$dir" ALLOWED_MODES="$1" ARTIFACT_PATH="$dir/app.ipa"
    DIR="$dir"
}

DIR=''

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

case_start 'the exact declared set passes from an XML plist'
check 'processing remote-notification' "['processing','remote-notification']"
assert_equals 0 "$STEP_STATUS" "exit status (log: $(cat "$DIR/log"))" && pass_case

case_start 'the exact declared set passes from a binary plist, ignoring order and separators'
check 'remote-notification, processing
fetch' "['processing','fetch','remote-notification']" binary
assert_equals 0 "$STEP_STATUS" "exit status (log: $(cat "$DIR/log"))" && pass_case

case_start 'an extra audio mode fails and is named with the guideline'
check 'processing remote-notification' "['processing','audio','remote-notification']"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'does not allow: audio.' 'extra named' \
    && assert_contains "$(cat "$DIR/log")" 'Guideline 2.5.4' 'guideline pointer' \
    && assert_not_contains "$(cat "$DIR/log")" 'lacks UIBackgroundModes' 'nothing missing' \
    && pass_case

case_start 'a declared mode the build lacks fails and is named'
check 'processing remote-notification' "['processing']"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'declares: remote-notification.' 'missing named' \
    && pass_case

case_start 'none passes when the key is absent'
check none ABSENT
assert_equals 0 "$STEP_STATUS" "exit status (log: $(cat "$DIR/log"))" \
    && assert_contains "$(cat "$DIR/log")" 'match the declared set: none.' 'message' \
    && pass_case

case_start 'none rejects a build that declares a mode'
check none "['audio']"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'does not allow: audio.' 'extra named' \
    && pass_case

case_start 'an absent key with a non-empty set reports every declared mode missing'
check 'processing remote-notification' ABSENT
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'declares: processing remote-notification.' 'missing named' \
    && pass_case

case_start 'a dict value fails closed'
check processing "{'audio': True}"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'must be an array' 'error' \
    && pass_case

case_start 'a string value fails closed'
check processing "'audio'"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'must be an array' 'error' \
    && pass_case

case_start 'an element containing a newline fails closed'
check processing "['processing\naudio']"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'invalid entry' 'error' \
    && pass_case

case_start 'a non-string element fails closed'
check processing "['processing', 3]"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'invalid entry 3' 'error' \
    && pass_case

case_start 'none combined with other modes is invalid input'
check 'none processing' "['processing']"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'cannot combine none with modes' 'error' \
    && pass_case

case_start 'an input of only separators is invalid rather than an empty set'
check ' , ' ABSENT
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$DIR/log")" 'must list the allowed modes' 'error' \
    && pass_case

case_start 'an unparsable Info.plist fails closed'
dir="$(new_workflow_workspace "$WORKFLOW_YML" ios-publish "$STEP")"
python3 -I - "$dir/app.ipa" <<'PYTHON'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], 'w') as archive:
    archive.writestr('Payload/Example.app/Info.plist', 'not a plist')
PYTHON
run_step "$dir" ALLOWED_MODES=processing ARTIFACT_PATH="$dir/app.ipa"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'Could not parse the built Info.plist' 'error' \
    && pass_case

case_start 'an ipa without an app Info.plist fails closed'
dir="$(new_workflow_workspace "$WORKFLOW_YML" ios-publish "$STEP")"
python3 -I - "$dir/empty.ipa" <<'PYTHON'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], 'w') as archive:
    archive.writestr('Payload/Example.app/Info.plist.bak', 'x')
PYTHON
run_step "$dir" ALLOWED_MODES=processing ARTIFACT_PATH="$dir/empty.ipa"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'Could not extract Payload' 'error' \
    && pass_case

case_start 'a missing python3 fails closed'
dir="$(new_workflow_workspace "$WORKFLOW_YML" ios-publish "$STEP")"
make_ipa "$dir/app.ipa" ABSENT
ln -s "$(command -v bash)" "$dir/stub-bin/bash"
run_step "$dir" PATH="$dir/stub-bin" ALLOWED_MODES=none ARTIFACT_PATH="$dir/app.ipa"
assert_equals 1 "$STEP_STATUS" 'exit status' \
    && assert_contains "$(cat "$dir/log")" 'python3 is required' 'error' \
    && pass_case

finish_suite
