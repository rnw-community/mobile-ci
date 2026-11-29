#!/usr/bin/env bash
set -euo pipefail
work="$RUNNER_TEMP/expo-repack"
output="$work/out/$(basename "$SOURCE_APP")"

if [ "$PLATFORM" = ios ]; then
  config=$(find "$output" -path '*EXConstants.bundle/app.config' | LC_ALL=C sort | head -1)
else
  inspect="$work/inspect"
  rm -rf "$inspect"
  mkdir -p "$inspect"
  unzip -q -o "$output" 'assets/app.config' -d "$inspect" || true
  config="$inspect/assets/app.config"
fi
if [ ! -f "$config" ]; then
  echo "::error::The repacked $PLATFORM binary embeds no app.config, so what it was rewritten with cannot be checked. A repack that cannot be verified is not a repack."
  exit 1
fi

if [ "$PLATFORM" = ios ]; then
  id_path='ios.bundleIdentifier'
else
  id_path='android.package'
fi
assertions="$work/expect-config"
printf '%s=%s\n' "$id_path" "$APP_ID" > "$assertions"
printf '%s\n' "$EXPECT_CONFIG" >> "$assertions"

CONFIG_FILE="$config" ASSERTIONS_FILE="$assertions" node -e '
  const fs = require("fs");
  const config = JSON.parse(fs.readFileSync(process.env.CONFIG_FILE, "utf8"));
  const read = (path) => path.split(".").reduce((value, key) => (value === null || value === undefined ? value : value[key]), config);
  const problems = [];
  let checked = 0;
  for (const line of fs.readFileSync(process.env.ASSERTIONS_FILE, "utf8").split("\n")) {
    if (line.trim() === "") continue;
    const separator = line.indexOf("=");
    if (separator < 1) {
      problems.push(`expect-config line "${line}" is not <dotted.path>=<value>`);
      continue;
    }
    const path = line.slice(0, separator).trim();
    const expected = line.slice(separator + 1);
    const actual = read(path);
    if (actual === undefined || actual === null) {
      problems.push(`${path} is absent from the embedded app.config, expected "${expected}"`);
    } else if (String(actual) !== expected) {
      problems.push(`${path} is "${String(actual)}", expected "${expected}"`);
    } else {
      checked += 1;
    }
  }
  if (problems.length) {
    console.error("::error::The repacked binary does not carry this build\x27s config: " + problems.join("; "));
    process.exit(1);
  }
  console.log(`Embedded app.config satisfies ${checked} assertion(s).`);
'
