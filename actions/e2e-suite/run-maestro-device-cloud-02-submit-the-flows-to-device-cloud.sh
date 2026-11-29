#!/usr/bin/env bash
set -euo pipefail
export DCD_CONFIG_DIR="$WORK/dcd-config"
mkdir -p "$DCD_CONFIG_DIR"
args=(cloud --app-file "$APP_PATH" --flows "$FLOWS_DIR" --config "$CONFIG" --json
      --download-artifacts ALL --artifacts-path "$WORK/artifacts.zip")
if [ -n "$RUN_NAME" ]; then
  args+=(--name "$RUN_NAME")
fi
if [ "$PLATFORM" = android ]; then
  [ -z "$ANDROID_API_LEVEL" ] || args+=(--android-api-level "$ANDROID_API_LEVEL")
  [ -z "$ANDROID_DEVICE" ] || args+=(--android-device "$ANDROID_DEVICE")
else
  [ -z "$IOS_DEVICE" ] || args+=(--ios-device "$IOS_DEVICE")
  [ -z "$IOS_VERSION" ] || args+=(--ios-version "$IOS_VERSION")
fi
[ -z "$MAESTRO_VERSION" ] || args+=(--maestro-version "$MAESTRO_VERSION")
[ -z "$INCLUDE_TAGS" ] || args+=(--include-tags "$INCLUDE_TAGS")
[ -z "$EXCLUDE_TAGS" ] || args+=(--exclude-tags "$EXCLUDE_TAGS")
[ "$RETRIES" = 0 ] || args+=(--retry "$RETRIES")
if [ "$JUNIT_REPORT" = true ]; then
  args+=(--report junit --junit-path "$WORK/report.xml")
fi
while IFS= read -r line; do
  [ -z "$line" ] && continue
  case "$line" in
    *=*) ;;
    *)
      echo "::error::maestro-env line '$line' is missing '='; expected KEY=VALUE."
      exit 1
      ;;
  esac
  name="${line%%=*}"
  case "$name" in
    ''|[!A-Za-z_]*|*[!A-Za-z0-9_]*)
      echo "::error::maestro-env variable name '$name' must match ^[A-Za-z_][A-Za-z0-9_]*\$."
      exit 1
      ;;
  esac
  args+=(-e "$line")
done <<< "$MAESTRO_ENV"

result_file="$WORK/result.json"
cli_status=0
npx --yes "@devicecloud.dev/dcd@${CLI_VERSION}" "${args[@]}" > "$WORK/stdout.log" 2> "$WORK/stderr.log" || cli_status=$?
if [ -s "$WORK/stderr.log" ]; then
  echo "::group::Device Cloud CLI output"
  cat "$WORK/stderr.log"
  echo "::endgroup::"
fi

if ! node -e '
  const fs = require("fs");
  const text = fs.readFileSync(process.argv[1], "utf8");
  const start = text.search(/^\{/m);
  if (start < 0) process.exit(1);
  const parsed = JSON.parse(text.slice(start));
  fs.writeFileSync(process.argv[2], JSON.stringify(parsed, null, 2) + "\n");
' "$WORK/stdout.log" "$result_file" 2>/dev/null; then
  echo "::error::Device Cloud CLI exited ${cli_status} without a JSON result, so whether any flow ran is unknown; failing closed. Its output:"
  tail -n 40 "$WORK/stdout.log" || true
  echo "result=REJECTED" >> "$GITHUB_OUTPUT"
  exit 1
fi

node -e '
  const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
  const clean = (v) => String(v ?? "").replace(/[\t\r\n\u001f]+/g, " ");
  console.log(["status", clean(r.status)].join("\u001f"));
  console.log(["error", clean(r.error)].join("\u001f"));
  console.log(["upload-id", clean(r.uploadId)].join("\u001f"));
  console.log(["console-url", clean(r.consoleUrl)].join("\u001f"));
  for (const t of Array.isArray(r.tests) ? r.tests : []) {
    console.log(["test", clean(t.status), clean(t.name || t.fileName), clean(t.device), clean(t.failReason)].join("\u001f"));
  }
' "$result_file" > "$WORK/result.tsv"

run_status=''
run_error=''
upload_id=''
console_url=''
passed=0
failed=0
rows=''
while IFS=$'\x1f' read -r kind a b c d; do
  case "$kind" in
    status) run_status="$a" ;;
    error) run_error="$a" ;;
    upload-id) upload_id="$a" ;;
    console-url) console_url="$a" ;;
    test)
      if [ "$a" = PASSED ]; then
        passed=$((passed + 1))
      else
        failed=$((failed + 1))
        echo "::error title=Device Cloud flow ${b}::${a} on ${c:-device}${d:+: $d}"
      fi
      rows="${rows}| \`${b}\` | ${c} | ${a} |"$'\n'
      ;;
  esac
done < "$WORK/result.tsv"
{
  echo "upload-id=$upload_id"
  echo "console-url=$console_url"
} >> "$GITHUB_OUTPUT"

{
  echo "### Device Cloud ($PLATFORM): ${run_status:-no result}"
  [ -z "$console_url" ] || echo "Run: $console_url"
  if [ -n "$rows" ]; then
    echo
    echo '| Flow | Device | Result |'
    echo '| ---- | ------ | ------ |'
    printf '%s' "$rows"
  fi
} >> "$GITHUB_STEP_SUMMARY"

if [ "$cli_status" -eq 0 ] && [ "$run_status" = PASSED ] && [ "$failed" -eq 0 ] && [ "$passed" -gt 0 ]; then
  echo "result=PASSED" >> "$GITHUB_OUTPUT"
  echo "Device Cloud run passed: ${passed} flow(s)."
  exit 0
fi
if [ "$cli_status" -eq 2 ] || { [ "$run_status" = FAILED ] && [ -n "$upload_id" ] && [ -z "$run_error" ]; }; then
  echo "result=FAILED" >> "$GITHUB_OUTPUT"
  echo "::error::Device Cloud run failed: ${failed} of $((passed + failed)) flow(s) did not pass.${console_url:+ $console_url}"
  exit 1
fi
echo "result=REJECTED" >> "$GITHUB_OUTPUT"
if [ -n "$run_error" ]; then
  echo "::error::Device Cloud rejected the submission: ${run_error}"
else
  echo "::error::Device Cloud returned '${run_status:-nothing}' (CLI exit ${cli_status}) with ${passed} passed flow(s); only an explicit pass of at least one flow is a pass."
fi
exit 1
