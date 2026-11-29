#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
if [ -n "$PARALLEL_TESTING_WORKER_COUNT" ] \
  && ! grep -qE '^[1-9][0-9]*$' <<EOF; then
$PARALLEL_TESTING_WORKER_COUNT
EOF
  echo "::error::parallel-testing-worker-count '$PARALLEL_TESTING_WORKER_COUNT' must be a positive integer."
  exit 1
fi
case "$PARALLEL_TESTING" in
  NO)
    if [ -n "$PARALLEL_TESTING_WORKER_COUNT" ]; then
      echo "::error::parallel-testing-worker-count '$PARALLEL_TESTING_WORKER_COUNT' is ignored by xcodebuild while -parallel-testing-enabled is 'NO'; set parallel-testing to 'YES' if you mean to buy that many simulator clones, or drop the worker count."
      exit 1
    fi
    ;;
  YES)
    if [ -z "$PARALLEL_TESTING_WORKER_COUNT" ]; then
      echo "::error::parallel-testing 'YES' without parallel-testing-worker-count makes Xcode boot 'Clone 1 of <destination>' and run every test on that clone, doubling simulator memory on a 7 GiB VM - the configuration measured at 2 shards x ~30 min with 4 timeouts against 71 tests in 20m18s on one simulator. 'YES' only makes sense with an explicit parallel-testing-worker-count on a 6x12 runner profile; leave it at 'NO' on a 4x7 one."
      exit 1
    fi
    ;;
  *)
    echo "::error::parallel-testing must be 'YES' or 'NO' (got '$PARALLEL_TESTING')."
    exit 1
    ;;
esac
args=()
while IFS= read -r argument; do
  [ -n "$argument" ] || continue
  args+=("$argument")
done <<< "$COMMON_ARGS"
while IFS= read -r identifier; do
  [ -n "$identifier" ] || continue
  args+=("-only-testing:$identifier")
done <<< "$SELECTED_TESTS"
PWD_PHYSICAL="$(pwd -P)"
nearest_existing_ancestor() {
  local probe="$1" parent
  while [ ! -e "$probe" ]; do
    parent="$(dirname "$probe")"
    [ "$parent" = "$probe" ] && break
    probe="$parent"
  done
  (cd "$probe" 2>/dev/null && pwd -P)
}
assert_removable_child() {
  local label="$1"
  local candidate="$2"
  case "$candidate" in
    ''|.|..) echo "::error::${label} '$candidate' must be a path inside working-directory, not the directory itself."; return 1 ;;
    /*) echo "::error::${label} '$candidate' is absolute; only a path inside working-directory may be removed by this action."; return 1 ;;
  esac
  case "/$candidate/" in
    */../*|*/./*) echo "::error::${label} '$candidate' must not contain '.' or '..' segments."; return 1 ;;
  esac
  local parent
  parent="$(dirname "$candidate")"
  local real_root ancestor
  real_root="$PWD_PHYSICAL"
  ancestor="$(nearest_existing_ancestor "$parent")"
  case "${ancestor:-/}/" in
    "$real_root"/) ;;
    "$real_root"/*) ;;
    *)
      echo "::error::The nearest existing ancestor of ${label} '$candidate' is '${ancestor:-<unresolvable>}', outside working-directory '$real_root' — a symlink is redirecting it. Refusing to create or remove anything there."
      return 1
      ;;
  esac
  mkdir -p "$parent"
  local real_parent
  real_parent="$(cd "$parent" && pwd -P)"
  if [ "$real_parent" != "$real_root" ]; then
    case "$real_parent/" in
      "$real_root"/*) : ;;
      *) echo "::error::${label} '$candidate' resolves to '$real_parent', outside working-directory '$real_root' — an intermediate symlink would make this action remove data it does not own."; return 1 ;;
    esac
  fi
  return 0
}
assert_removable_child 'result-bundle-path' "$RESULT_BUNDLE_PATH"
rm -rf "$RESULT_BUNDLE_PATH"
echo "result-bundle-path=$RESULT_BUNDLE_PATH" >> "$GITHUB_OUTPUT"
args+=(-parallel-testing-enabled "$PARALLEL_TESTING" -resultBundlePath "$RESULT_BUNDLE_PATH")
if [ -n "$PARALLEL_TESTING_WORKER_COUNT" ]; then
  args+=(-parallel-testing-worker-count "$PARALLEL_TESTING_WORKER_COUNT")
fi
printf 'xcodebuild'
printf ' %q' "${args[@]}" test-without-building
printf '\n'
xcodebuild "${args[@]}" test-without-building
