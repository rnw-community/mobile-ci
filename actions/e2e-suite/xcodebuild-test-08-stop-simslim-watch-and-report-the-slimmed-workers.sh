#!/usr/bin/env bash
set -euo pipefail
log="$STATE_DIR/watch.log"
pid="$(cat "$STATE_DIR/watch.pid" 2>/dev/null || true)"
is_our_watch() {
  case "$(ps -o command= -p "$1" 2>/dev/null || true)" in
    *simslim*watch*) return 0 ;;
  esac
  return 1
}
exited_early=''
if grep -qE '^[1-9][0-9]*$' <<EOF && is_our_watch "$pid"; then
$pid
EOF
  kill -INT "$pid" 2>/dev/null || true
  for _ in $(seq 1 60); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.5
  done
  if kill -0 "$pid" 2>/dev/null && is_our_watch "$pid"; then
    echo "::warning::simslim watch (pid $pid) was still running 30s after SIGINT; killing it."
    kill -KILL "$pid" 2>/dev/null || true
  fi
else
  exited_early=1
fi
if [ "$STARTED" != 'true' ]; then
  echo 'simslim watch never started; the start step already reported why.'
  exit 0
fi

echo '::group::simslim watch log'
cat "$log" 2>/dev/null || true
echo '::endgroup::'
lease="$(printf '%s' "$DESTINATION_ID" | tr '[:lower:]' '[:upper:]')"
udids_after() {
  { grep -E "^watch: $1 [0-9A-Fa-f-]{36}( |\$)" "$log" 2>/dev/null || true; } \
    | awk '{print toupper($3)}' | { grep -vxF "${lease:-none}" || true; } | LC_ALL=C sort -u
}
slimmed="$(udids_after slimmed)"
attempted="$(udids_after slimming)"
never_slimmed="$(LC_ALL=C comm -23 <(printf '%s\n' "$attempted" | sed '/^$/d') <(printf '%s\n' "$slimmed" | sed '/^$/d'))"
slimmed_count="$(printf '%s\n' "$slimmed" | sed '/^$/d' | wc -l | tr -d ' ')"
never_count="$(printf '%s\n' "$never_slimmed" | sed '/^$/d' | wc -l | tr -d ' ')"
clone_list="$(printf '%s\n' "$slimmed" | sed '/^$/d; s/.*/`&`/' | paste -s -d ' ' -)"
echo "slimmed-workers=$slimmed_count" >> "$GITHUB_OUTPUT"
{
  echo '### simslim watch — parallel-testing workers'
  echo
  echo "Worker clones slimmed: ${slimmed_count}${clone_list:+ (${clone_list})}"
  echo
  echo "Worker clones seen booting but never slimmed (ran stock): $never_count"
  echo
  echo '<details><summary>simslim watch log (last 100 lines)</summary>'
  echo
  echo '```text'
  tail -n 100 "$log" 2>/dev/null || true
  echo '```'
  echo
  echo '</details>'
} >> "$GITHUB_STEP_SUMMARY"

failed=''
report() {
  if [ "$SLIM_WORKERS" = 'true' ]; then
    echo "::error::$1"
    failed=1
  else
    echo "::warning::$1 The tests are unaffected; set slim-workers to 'true' to make this fail the job."
  fi
}
if [ -n "$exited_early" ]; then
  report "simslim watch (pid ${pid:-unknown}) exited before the test run ended, so any worker clone that booted after that ran stock."
fi
if [ "$slimmed_count" -eq 0 ]; then
  if [ "$TEST_OUTCOME" = 'success' ]; then
    report 'simslim watch slimmed no worker clone during a green parallel-testing run, so every worker ran stock.'
  else
    echo "::warning::simslim watch slimmed no worker clone during this ${TEST_OUTCOME:-unknown} test run, so every worker ran stock; check whether that caused the failures."
  fi
fi
if [ "$never_count" -gt 0 ]; then
  echo "::warning::${never_count} worker clone(s) booted but simslim watch never finished slimming them: $(printf '%s\n' "$never_slimmed" | paste -s -d ' ' -)"
fi
[ -z "$failed" ] || exit 1
echo "simslim watch slimmed ${slimmed_count} worker clone(s)."
