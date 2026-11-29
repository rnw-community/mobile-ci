#!/usr/bin/env bash
set -euo pipefail
source_dir=$(cd "$(dirname "$SOURCE_PATH")" && pwd)
source_file=$(basename "$SOURCE_PATH")
cd "$source_dir"
oras push "$REFERENCE" \
  --artifact-type application/vnd.rnw-community.mobile-ci.e2e-base.v1 \
  --annotation "org.opencontainers.image.source=https://github.com/${GITHUB_REPOSITORY}" \
  --annotation "org.opencontainers.image.revision=${GITHUB_SHA}" \
  --annotation "dev.rnw-community.mobile-ci.platform=${PLATFORM}" \
  --annotation "dev.rnw-community.mobile-ci.flavor=${FLAVOR}" \
  --annotation "dev.rnw-community.mobile-ci.native-key=${KEY}" \
  "${source_file}:application/octet-stream"
echo "Published $source_file as $REFERENCE."
