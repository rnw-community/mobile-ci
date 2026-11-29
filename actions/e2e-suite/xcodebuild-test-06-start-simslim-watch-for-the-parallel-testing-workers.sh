#!/usr/bin/env bash
set -euo pipefail
not_started() {
  echo 'started=false' >> "$GITHUB_OUTPUT"
  if [ "$SLIM_WORKERS" = 'true' ]; then
    echo "::error::$1 slim-workers is 'true', so a run on stock worker clones is refused."
    exit 1
  fi
  echo "::warning::$1 The parallel-testing worker clones run stock: the tests are unaffected, but every clone costs a full stock simulator's memory. Set slim-workers to 'true' to make this fail the job."
  exit 0
}
state_dir="$(mktemp -d "${RUNNER_TEMP}/xcodebuild-test-simslim-watch-XXXXXX")"
log="$state_dir/watch.log"
echo "state-dir=$state_dir" >> "$GITHUB_OUTPUT"
if ! command -v simslim >/dev/null 2>&1; then
  not_started "'simslim' is not on PATH after the install step, so no watch could start."
fi
nohup simslim watch --profile "$SLIM_PROFILE" > "$log" 2>&1 < /dev/null &
pid=$!
echo "$pid" > "$state_dir/watch.pid"
ready=''
for _ in $(seq 1 20); do
  if grep -q 'Watching device sets' "$log" 2>/dev/null; then
    ready=1
    break
  fi
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.5
done
if ! kill -0 "$pid" 2>/dev/null; then
  watch_status=0
  wait "$pid" || watch_status=$?
  not_started "'simslim watch --profile $SLIM_PROFILE' exited with status $watch_status before the test run started: $(tail -n 5 "$log" | tr '\n' ' ')"
fi
if [ -z "$ready" ]; then
  echo "::notice::simslim watch (pid $pid) is running but has not printed its banner yet; the stop step reports what it slimmed."
fi
echo 'started=true' >> "$GITHUB_OUTPUT"
echo "simslim watch (pid $pid) slims every simulator that boots in the default and testing (~/Library/Developer/XCTestDevices) device sets with '$SLIM_PROFILE'; log at $log."
