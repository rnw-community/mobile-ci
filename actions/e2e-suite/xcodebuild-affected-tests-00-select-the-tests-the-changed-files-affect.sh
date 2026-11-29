#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
case "$FALLBACK" in
  all|fail) ;;
  *) echo "::error::fallback must be 'all' or 'fail' (got '$FALLBACK')."; exit 1 ;;
esac
command -v python3 >/dev/null 2>&1 || { echo "::error::'python3' is required to read the affected-tests map but is not on PATH (see docs/self-hosted-runners.md)."; exit 1; }
test -n "$MAP_FILE" || { echo '::error::map-file is required; this action never guesses which tests cover a change.'; exit 1; }
if [ ! -f "$MAP_FILE" ]; then
  echo "::error::No affected-tests map at '$MAP_FILE' (resolved against working-directory '$WORKING_DIRECTORY')."
  exit 1
fi

base="$BASE_REF"
head="$HEAD_REF"
case "${GITHUB_EVENT_NAME:-}" in
  pull_request|pull_request_target) ;;
  *)
    echo "::notice::Event '${GITHUB_EVENT_NAME:-unknown}' is not a pull request, so the full suite runs; affected-test selection narrows a pull request, never a branch's own history - base-ref and head-ref do not change that."
    {
      printf 'mode=all\n'
      printf 'only-testing<<ONLY_TESTING_EOF\nONLY_TESTING_EOF\n'
    } >> "$GITHUB_OUTPUT"
    {
      echo '### Affected tests'
      echo
      echo "Event \`${GITHUB_EVENT_NAME:-unknown}\` runs the **full suite**."
    } >> "$GITHUB_STEP_SUMMARY"
    exit 0
    ;;
esac
if [ -z "$base" ] || [ -z "$head" ]; then
  if [ ! -f "${GITHUB_EVENT_PATH:-}" ]; then
    echo "::error::Event '${GITHUB_EVENT_NAME:-}' carries no readable event payload at '${GITHUB_EVENT_PATH:-}', so the pull request's base and head cannot be resolved; pass base-ref and head-ref explicitly."
    exit 1
  fi
  [ -n "$base" ] || base="$(python3 -c 'import json,os,sys; print(json.load(open(os.environ["GITHUB_EVENT_PATH"]))["pull_request"]["base"]["sha"])')"
  [ -n "$head" ] || head="$(python3 -c 'import json,os,sys; print(json.load(open(os.environ["GITHUB_EVENT_PATH"]))["pull_request"]["head"]["sha"])')"
fi

map_repo_path="$(git ls-files -z --full-name -- "$MAP_FILE" | python3 -c 'import sys; entries = [entry for entry in sys.stdin.buffer.read().split(b"\0") if entry]; sys.stdout.buffer.write(entries[0] if entries else b"")')"
if [ -z "$map_repo_path" ]; then
  echo "::error::'$MAP_FILE' is not tracked by git, so a change to the map itself could not be detected and a removed mapping would silently stop running its tests. Commit the map."
  exit 1
fi

for ref in "$base" "$head"; do
  case "$ref" in
    -*|*' '*|'')
      echo "::error::base-ref/head-ref must be a plain git revision; '$ref' would be read by git as an option."
      exit 1
      ;;
  esac
done

changed_files="${RUNNER_TEMP:-/tmp}/affected-tests-changed-$$.txt"
rm -f "$changed_files"
undetermined=''
if ! base_sha="$(git rev-parse --verify --quiet "${base}^{commit}")"; then
  undetermined="base-ref '${base}' is not a commit in this checkout; a shallow 'fetch-depth: 1' checkout has no base to diff against (use fetch-depth: 0)."
elif ! head_sha="$(git rev-parse --verify --quiet "${head}^{commit}")"; then
  undetermined="head-ref '${head}' is not a commit in this checkout."
else
  merge_base="$(git merge-base "$base_sha" "$head_sha" || true)"
  [ -n "$merge_base" ] || merge_base="$base_sha"
  if ! git -c core.quotePath=false diff --name-only -z --no-renames "$merge_base" "$head_sha" > "$changed_files"; then
    undetermined="'git diff --name-only ${merge_base} ${head_sha}' failed, so the changed files are unknown."
  fi
fi

if [ -n "$undetermined" ]; then
  rm -f "$changed_files"
  if [ "$FALLBACK" = 'fail' ]; then
    echo "::error::${undetermined} fallback is 'fail'."
    exit 1
  fi
  echo "::warning::${undetermined} Running the full suite (fallback 'all')."
  {
    printf 'mode=all\n'
    printf 'only-testing<<ONLY_TESTING_EOF\nONLY_TESTING_EOF\n'
  } >> "$GITHUB_OUTPUT"
  {
    echo '### Affected tests'
    echo
    echo "The changed files could not be determined, so the **full suite** runs: ${undetermined}"
  } >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi

CHANGED_FILES="$changed_files" MAP_REPO_PATH="$map_repo_path" python3 - <<'PYTHON'
import json
import os
import re
import secrets
import sys

map_file = os.environ['MAP_FILE']
# NUL-delimited, unstripped: a path may begin or end with a space, or hold
# a newline, and a path trimmed into a different path would be matched
# against a mapping that does not cover it. --no-renames keeps both sides
# of a rename, so moving a file from one entry's paths to another's runs
# both entries' tests rather than only the destination's.
changed = [
    path
    for path in open(os.environ['CHANGED_FILES'], encoding='utf-8').read().split('\0')
    if path
]
# A glob may contain a space ('My App.xcodeproj/**'), and a full-suite glob
# that is split in half stops matching - which silently narrows a run
# instead of widening it. So a multi-line value is one glob per line, and
# only a single-line value is split on whitespace.
raw_full_suite_paths = os.environ['FULL_SUITE_PATHS']
full_suite_globs = (
    raw_full_suite_paths.splitlines()
    if '\n' in raw_full_suite_paths
    else raw_full_suite_paths.split()
)
full_suite_globs = [glob.strip() for glob in full_suite_globs if glob.strip()]
# The map is read from the working tree, so a pull request that removes a
# mapping would be judged by the map that no longer covers the file it
# just orphaned. A change to the map is a full-suite change.
full_suite_globs.insert(0, os.environ['MAP_REPO_PATH'])

IDENTIFIER = re.compile(r'^[^\s/-][^\s/]*(/[^\s/]+){0,2}$')


def fail(message):
    print(f'::error::{message}')
    sys.exit(1)


def compile_glob(pattern):
    out = []
    index = 0
    while index < len(pattern):
        char = pattern[index]
        index += 1
        if char == '*':
            if index < len(pattern) and pattern[index] == '*':
                index += 1
                if index < len(pattern) and pattern[index] == '/':
                    index += 1
                    out.append('(?:.*/)?')
                else:
                    out.append('.*')
            else:
                out.append('[^/]*')
        elif char == '?':
            out.append('[^/]')
        else:
            out.append(re.escape(char))
    return re.compile('^' + ''.join(out) + '$')


try:
    entries = json.loads(open(map_file, encoding='utf-8').read())
except (OSError, ValueError) as error:
    fail(f"Affected-tests map '{map_file}' is not readable JSON: {error}")

if not isinstance(entries, list) or not entries:
    fail(f"Affected-tests map '{map_file}' must be a non-empty JSON array of "
         '{"paths": [...], "tests": [...]} entries.')

compiled = []
for position, entry in enumerate(entries):
    where = f"{map_file} entry {position}"
    if not isinstance(entry, dict):
        fail(f'{where} is not an object.')
    paths = entry.get('paths')
    tests = entry.get('tests')
    for key, value in (('paths', paths), ('tests', tests)):
        if not isinstance(value, list) or not value or not all(
            isinstance(item, str) and item.strip() for item in value
        ):
            fail(f"{where} needs a non-empty '{key}' array of non-empty strings. "
                 "An entry with no tests would skip a change silently; leave the path "
                 'unmapped to get the full suite instead.')
    for identifier in tests:
        if not IDENTIFIER.match(identifier):
            fail(f"{where} declares the test identifier '{identifier}', which is not a "
                 "'Target', 'Target/Class' or 'Target/Class/testMethod' name.")
    compiled.append(([(glob, compile_glob(glob)) for glob in paths], tests))

full_suite_matchers = [(glob, compile_glob(glob)) for glob in full_suite_globs]

rows = []
selected = []
unmapped = []
full_suite_reason = ''
for path in changed:
    triggered = [glob for glob, matcher in full_suite_matchers if matcher.match(path)]
    if triggered:
        rows.append((path, [f'full suite (`{triggered[0]}`)']))
        if not full_suite_reason:
            full_suite_reason = f"`{path}` matches the full-suite path `{triggered[0]}`"
        continue
    matched = []
    for matchers, tests in compiled:
        if any(matcher.match(path) for _, matcher in matchers):
            matched.extend(tests)
    if not matched:
        unmapped.append(path)
        rows.append((path, ['unmapped']))
        continue
    for identifier in matched:
        if identifier not in selected:
            selected.append(identifier)
    rows.append((path, matched))

if not changed:
    mode = 'all'
    reason = 'The diff is empty, so the full suite runs rather than nothing.'
elif full_suite_reason:
    mode = 'all'
    reason = f'{full_suite_reason}, so the full suite runs.'
elif unmapped:
    mode = 'all'
    listed = ', '.join(f'`{path}`' for path in unmapped[:10])
    more = '' if len(unmapped) <= 10 else f' (+{len(unmapped) - 10} more)'
    reason = (f"{len(unmapped)} changed file(s) no entry of `{map_file}` claims "
              f'({listed}{more}), so the full suite runs. Map them to keep the '
              'selection narrow — an unmapped file is never silently skipped.')
else:
    mode = 'affected'
    reason = (f'{len(selected)} test identifier(s) cover the {len(changed)} changed '
              f'file(s).')

only_testing = '' if mode == 'all' else '\n'.join(selected)

# A delimiter no selected value can collide with: an identifier literally
# named ONLY_TESTING_EOF would otherwise end the multiline output early
# and hand the caller a truncated selection.
delimiter = 'ONLY_TESTING_EOF_' + secrets.token_hex(16)
with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as handle:
    handle.write(f'mode={mode}\n')
    handle.write(f'only-testing<<{delimiter}\n')
    if only_testing:
        handle.write(only_testing + '\n')
    handle.write(f'{delimiter}\n')

with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as handle:
    handle.write('### Affected tests\n\n')
    handle.write(f'Mode: **{mode}**. {reason}\n\n')
    if rows:
        handle.write('| Changed file | Selects |\n| --- | --- |\n')
        for path, tests in rows:
            handle.write(f'| `{path}` | {", ".join(tests)} |\n')
        handle.write('\n')
    if mode == 'affected':
        handle.write('Running:\n\n')
        for identifier in selected:
            handle.write(f'- `{identifier}`\n')

print(f'{mode}: {reason}')
PYTHON
rm -f "$changed_files"
