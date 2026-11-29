#!/usr/bin/env bash
set -euo pipefail
case "$AFFECTED" in
  ''|true|false) ;;
  *)
    echo "::error::affected must be 'true', 'false' or empty; got '$AFFECTED'."
    exit 1
    ;;
esac
case "$CHECKOUT" in
  true|false) ;;
  *)
    echo "::error::checkout must be 'true' or 'false'; got '$CHECKOUT'."
    exit 1
    ;;
esac
if [ -n "$FORCE_LABEL" ]; then
  labelled=$(node -e '
    const { readFileSync } = require("node:fs");
    let event;
    try {
      event = JSON.parse(readFileSync(process.env.GITHUB_EVENT_PATH, "utf8"));
    } catch (error) {
      process.stderr.write(`::error::force-label is set but the event payload cannot be read: ${error.message}\n`);
      process.exit(1);
    }
    const labels = (event.pull_request?.labels ?? []).map(label => label?.name);
    process.stdout.write(String(labels.includes(process.env.FORCE_LABEL)));
  ')
  if [ "$labelled" = 'true' ]; then
    echo 'affected=true' >> "$GITHUB_OUTPUT"
    echo 'forced=true' >> "$GITHUB_OUTPUT"
    echo "::notice::The pull request carries the '${FORCE_LABEL}' label: reporting affected (forced) without detection."
    exit 0
  fi
fi
echo 'forced=false' >> "$GITHUB_OUTPUT"
if [ -n "$AFFECTED" ]; then
  echo "affected=$AFFECTED" >> "$GITHUB_OUTPUT"
  echo "The caller supplied affected=$AFFECTED: skipping detection."
  exit 0
fi
if [ "$ALWAYS_AFFECTED" = 'true' ]; then
  echo 'affected=true' >> "$GITHUB_OUTPUT"
  echo 'always-affected input set: skipping turbo detection.'
  exit 0
fi
echo 'pending=true' >> "$GITHUB_OUTPUT"
