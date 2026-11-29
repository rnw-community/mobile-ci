#!/usr/bin/env bash
set -euo pipefail
if [ "$UPLOAD" = 'true' ]; then
  destination='App Store Connect'
else
  destination='local export only'
fi
{
  echo "### xcodebuild archive — \`${SCHEME}\` build ${BUILD_NUMBER}"
  echo
  echo "- Archive: \`${ARCHIVE_PATH}\`"
  echo "- Destination: ${destination}"
} >> "$GITHUB_STEP_SUMMARY"
