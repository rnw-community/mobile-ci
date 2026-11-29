#!/usr/bin/env bash
set -euo pipefail
case "$E2E_PLATFORM" in
  ios) [ -d "$E2E_APP_PATH" ] || { echo "::error::The iOS app is not at $E2E_APP_PATH (expected a .app directory)."; exit 1; } ;;
  android) [ -f "$E2E_APP_PATH" ] || { echo "::error::The Android app is not at $E2E_APP_PATH (expected an .apk file)."; exit 1; } ;;
  *) echo "::error::e2e-suite platform must be 'ios' or 'android'; got '$E2E_PLATFORM'."; exit 1 ;;
esac
E2E_WORKERS=$((10#$E2E_WORKERS))
export E2E_WORKERS
targets=$(jq -r 'length' <<< "${TEST_TARGETS:-[]}" 2>/dev/null || echo 1)
case "$targets" in '' | *[!0-9]* | 0) targets=1 ;; esac
rm -rf .e2e
case "$E2E_JOB_TIMEOUT_MINUTES" in
  '' | *[!0-9]*) echo "::error::job-timeout-minutes must be a whole number; got '$E2E_JOB_TIMEOUT_MINUTES'."; exit 1 ;;
esac
limit=0
if [ "$((10#$E2E_JOB_TIMEOUT_MINUTES))" -gt 0 ]; then
  limit=$((10#$E2E_JOB_TIMEOUT_MINUTES - 5))
  if [ "$limit" -lt 1 ]; then
    echo "::error::job-timeout-minutes must be 0 or more than 5, to leave the suite time to run and stop; got '$E2E_JOB_TIMEOUT_MINUTES'."
    exit 1
  fi
  if ! command -v timeout > /dev/null; then
    echo "::notice::This runner has no timeout command, so the suite runs without a time limit and the job's timeout-minutes cancels it."
    limit=0
  fi
fi
started_at=$(date +%s)
since='this step started'
case "$E2E_JOB_STARTED_AT" in
  '') ;;
  *[!0-9]*) echo "::error::job-started-at must be a Unix time in seconds; got '$E2E_JOB_STARTED_AT'."; exit 1 ;;
  *)
    if [ "$((10#$E2E_JOB_STARTED_AT))" -le "$started_at" ]; then
      started_at=$((10#$E2E_JOB_STARTED_AT))
      since='the job started'
    fi
    ;;
esac
deadline=$(( started_at + limit * 60 ))
case "$E2E_CAPACITY_WAIT_MINUTES" in
  '' | *[!0-9]*) echo "::error::capacity-wait-minutes must be a whole number; got '$E2E_CAPACITY_WAIT_MINUTES'."; exit 1 ;;
esac
case "$E2E_FULL_CAPACITY_WAIT_MINUTES" in
  '' | *[!0-9]*) echo "::error::full-capacity-wait-minutes must be a whole number; got '$E2E_FULL_CAPACITY_WAIT_MINUTES'."; exit 1 ;;
esac
polls=$((10#$E2E_CAPACITY_WAIT_MINUTES * 2))
full_polls=$((10#$E2E_FULL_CAPACITY_WAIT_MINUTES * 2))
waiting=''
full_waiting=''
full_ended=''
last_full=''
while :; do
  read -r free need < <(printf 'Authorization: Bearer %s\n' "$SIMLOCK_TOKEN" \
    | curl -fsS -m 15 -H @- "${SIMLOCK_URL%/}/v1/status" 2>/dev/null \
    | jq -r --arg platform "$E2E_PLATFORM" --argjson targets "$targets" --argjson workers "$E2E_WORKERS" '.capacity[$platform] | if .limit == null then empty else "\(([.limit - ((.used // 0) - (.warm // 0)), 0] | max) / $targets | floor) \([.limit / $targets | floor, $workers] | min)" end' 2>/dev/null || true) || true
  case "${free:-}${need:-x}" in
    *[!0-9]*)
      if [ -n "$last_full" ]; then
        read -r free need <<< "$last_full"
        full_ended="The farm stopped reporting its free $E2E_PLATFORM capacity while this run waited for all $need devices."
        full_polls=0
      elif [ -z "$waiting" ]; then
        echo "::notice::The farm did not report its free $E2E_PLATFORM capacity; running $E2E_WORKERS workers as asked."
        break
      else
        free=''
      fi
      ;;
  esac
  out_of_time=''
  if [ "$limit" -gt 0 ] && [ "$(( $(date +%s) + 30 ))" -ge "$deadline" ]; then out_of_time=1; fi
  if [ -n "$free" ]; then
    floor=$(( (need + 1) / 2 ))
    last_full=''
    if [ "$free" -ge "$floor" ]; then
      if [ "$free" -lt "$need" ] && [ "$full_polls" -gt 0 ] && [ -z "$out_of_time" ]; then
        if [ -z "$full_waiting" ]; then
          echo "::notice::The farm has $free free $E2E_PLATFORM devices; waiting up to $E2E_FULL_CAPACITY_WAIT_MINUTES minutes for all $need before running fewer workers."
          full_waiting=1
        fi
        last_full="$free $need"
        full_polls=$((full_polls - 1))
        sleep 30
        continue
      fi
      if [ "$free" -lt 1 ]; then free=1; fi
      if [ "$free" -lt "$E2E_WORKERS" ]; then
        if [ -n "$full_waiting" ] && [ "$free" -lt "$need" ]; then
          if [ -z "$full_ended" ] && [ -n "$out_of_time" ]; then
            full_ended="Stopped waiting for all $need free $E2E_PLATFORM devices: the job's $((10#$E2E_JOB_TIMEOUT_MINUTES))-minute timeout left no time to keep waiting."
          elif [ -z "$full_ended" ]; then
            full_ended="Waited $E2E_FULL_CAPACITY_WAIT_MINUTES minutes for all $need free $E2E_PLATFORM devices."
          fi
          echo "::notice::$full_ended"
        fi
        echo "::notice::The farm has $free free $E2E_PLATFORM devices; running $free workers instead of $E2E_WORKERS."
        E2E_WORKERS=$free
        export E2E_WORKERS
      fi
      break
    fi
  fi
  if [ "$polls" -eq 0 ] || [ -n "$out_of_time" ]; then
    if [ "$E2E_SHADOW" = true ]; then level=warning; else level=error; fi
    if [ -n "$out_of_time" ]; then
      echo "::$level::Infrastructure failure: the farm had ${free:-no reported} free $E2E_PLATFORM devices, fewer than the $floor this run needs, and the job's $((10#$E2E_JOB_TIMEOUT_MINUTES))-minute timeout left no time to keep waiting."
    elif [ -z "$free" ]; then
      echo "::$level::Infrastructure failure: the farm stopped reporting its free $E2E_PLATFORM capacity while this run waited for $floor devices."
    else
      echo "::$level::Infrastructure failure: the farm still had $free free $E2E_PLATFORM devices after $E2E_CAPACITY_WAIT_MINUTES minutes, fewer than the $floor this run needs to finish within the job limit."
    fi
    exit 1
  fi
  if [ -z "$waiting" ]; then
    echo "::notice::The farm has $free free $E2E_PLATFORM devices; waiting up to $E2E_CAPACITY_WAIT_MINUTES minutes for the $floor this run needs."
    waiting=1
  fi
  polls=$((polls - 1))
  sleep 30
done
started=$(date +%s)
status=0
output=$(mktemp)
: > "$output.open"
timed_out=''
if [ "$limit" -gt 0 ]; then
  remaining=$(( deadline - $(date +%s) ))
  if [ "$remaining" -lt 1 ]; then
    if [ "$E2E_SHADOW" = true ]; then level=warning; else level=error; fi
    echo "::$level::Infrastructure failure: the job had already run $limit minutes since $since, 5 minutes before its $((10#$E2E_JOB_TIMEOUT_MINUTES))-minute timeout, so the e2e suite was not started."
    exit 1
  fi
  timeout -s INT -k 120 "$remaining" bash -c "$E2E_COMMAND" > >(tee "$output"; rm -f "$output.open") 2>&1 || status=$?
  if [ "$(date +%s)" -ge "$deadline" ] && { [ "$status" = 124 ] || [ "$status" = 137 ]; }; then
    timed_out=1
  fi
else
  bash -c "$E2E_COMMAND" > >(tee "$output"; rm -f "$output.open") 2>&1 || status=$?
fi
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ -e "$output.open" ] || break
  sleep 0.5
done
run_said=$(sed -n "s/$(printf '\033')\[[0-9;]*m//g; /^ *ERROR /{N; s/$(printf '\033')\[[0-9;]*m//g; s/\n */: /; s/^ *ERROR *//; p; q;}" "$output")
setup=$(sed "s/$(printf '\033')\[[0-9;]*m//g" "$output" | awk 'found && /^[[:space:]]*$/ { exit } found { sub(/^[[:space:]]+/, ""); said = said " " $0; next } /simlockDevices: |RPC protocol is incompatible/ { sub(/.*could not lease a device: /, ""); sub(/.*simlockDevices: /, "simlockDevices: "); said = $0; found = 1 } END { print said }')
rm -f "$output" "$output.open"
echo "E2E suite exited $status after $(( $(date +%s) - started ))s with $E2E_WORKERS workers."
if [ -f .e2e/summary.md ]; then
  { echo "### E2E suite (${E2E_TARGET})"; cat .e2e/summary.md; } >> "$GITHUB_STEP_SUMMARY"
fi
infrastructure=''
if [ ! -f .e2e/report.json ] && [ -n "$setup" ]; then
  if [ "$status" = 0 ]; then status=1; fi
  if [ "$E2E_SHADOW" = true ]; then level=warning; else level=error; fi
  setup="the e2e project's setup, not the farm, stopped the run before any test: ${setup:0:700}"
  echo "::$level::Setup failure: $setup"
  printf '### E2E suite (%s)\n\n\n**Setup failure:**\n\n~~~text\n%s\n~~~\n' "$E2E_TARGET" "$setup" >> "$GITHUB_STEP_SUMMARY"
elif [ ! -f .e2e/report.json ]; then
  infrastructure="the e2e command exited $status but wrote no report (.e2e/report.json), so there is no evidence any test ran."
elif ! counts=$(jq -er '.run | select(.status != null) | [.summary.executed // 0, .summary.failed // 0, .summary.flaky // 0, (.errors // [] | if type == "array" then length else -1 end)] as $n | select(all($n[]; type == "number" and . == floor and . >= 0)) | "\(.status) \($n[0]) \($n[1]) \($n[2]) \($n[3])"' .e2e/report.json 2>/dev/null); then
  infrastructure="the e2e report (.e2e/report.json) has no run status and summary with whole-number counts."
else
  read -r run_status executed failed flaky run_errors <<< "$counts"
  echo "E2E report: $run_status, $executed executed, $failed failed, $flaky flaky." | tee -a "$GITHUB_STEP_SUMMARY"
  if [ "$executed" -lt 1 ]; then
    infrastructure="the e2e suite exited $status but executed no test."
  elif [ "$run_errors" -gt 0 ] || [ "$run_status" = error ] || [ "$run_status" = interrupted ]; then
    infrastructure="the e2e run ended with status $run_status, $run_errors run error(s) and $failed of $executed tests failed; read its report."
  elif [ "$status" = 0 ] && { [ "$run_status" != passed ] || [ "$failed" -gt 0 ]; }; then
    echo "::error::The e2e report did not pass ($run_status, $failed failed) although the command exited 0."
    status=1
  fi
fi
if [ -n "$timed_out" ]; then
  infrastructure="the e2e suite was interrupted $limit minutes after $since, 5 minutes before the job's $((10#$E2E_JOB_TIMEOUT_MINUTES))-minute timeout."
  if [ -f .e2e/report.json ]; then
    infrastructure="$infrastructure Its partial report is kept."
  else
    infrastructure="$infrastructure It had written no report."
  fi
fi
if [ -n "$infrastructure" ]; then
  if [ "$status" = 0 ]; then status=1; fi
  if [ "$E2E_SHADOW" = true ]; then level=warning; else level=error; fi
  infrastructure="$infrastructure${run_said:+ The run said: ${run_said:0:500}}"
  echo "::$level::Infrastructure failure: $infrastructure"
  { [ -f .e2e/summary.md ] || printf '### E2E suite (%s)\n' "$E2E_TARGET"; printf '\n\n**Infrastructure failure:**\n\n~~~text\n%s\n~~~\n' "$infrastructure"; } >> "$GITHUB_STEP_SUMMARY"
fi
if [ "$status" != 0 ] && [ "$E2E_SHADOW" = true ]; then
  echo "::warning::E2E shadow suite failed (exit $status); it does not gate this run (test-framework both, e2e-required false)."
elif [ "$status" != 0 ] && [ "${E2E_TOLERATED:-false}" = true ] && [ -z "$infrastructure" ] && [ -z "$setup" ]; then
  echo "::warning::E2E suite failed (exit $status) for a target with tolerateTestFailures; it does not gate this run."
  status=0
fi
exit "$status"
