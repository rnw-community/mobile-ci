#!/usr/bin/env bash
set -euo pipefail
case "$MODE" in
  fetch|publish) ;;
  *)
    echo "::error::mode must be 'fetch' or 'publish'; got '$MODE'."
    exit 1
    ;;
esac
case "$BACKEND" in
  ghcr|artifact) ;;
  *)
    echo "::error::backend must be 'ghcr' or 'artifact'; got '$BACKEND'."
    exit 1
    ;;
esac
case "$PLATFORM" in
  ios|android) ;;
  *)
    echo "::error::Unsupported platform '$PLATFORM'; expected 'ios' or 'android'."
    exit 1
    ;;
esac
if [ -z "$KEY" ]; then
  echo "::error::key is empty; a base binary is addressed by its native key and must never be stored or looked up without one."
  exit 1
fi
if [ -z "$FLAVOR" ]; then
  echo "::error::flavor is empty; it is part of the base's address."
  exit 1
fi
case "${PLATFORM}-${FLAVOR}-${KEY}" in
  *[!A-Za-z0-9._-]*)
    echo "::error::The address '${PLATFORM}-${FLAVOR}-${KEY}' contains a character an OCI tag and an artifact name cannot both carry; platform, flavor and key must match [A-Za-z0-9._-]."
    exit 1
    ;;
esac

tag="${PLATFORM}-${FLAVOR}-${KEY}"
artifact_name="e2e-base-${tag}"
repository_lower=$(printf '%s' "$REPOSITORY" | tr '[:upper:]' '[:lower:]')
image_lower=$(printf '%s' "$IMAGE_NAME" | tr '[:upper:]' '[:lower:]')
if [ "$BACKEND" = ghcr ]; then
  reference="${REGISTRY}/${repository_lower}/${image_lower}:${tag}"
else
  reference="$artifact_name"
fi
{
  echo "tag=$tag"
  echo "artifact-name=$artifact_name"
  echo "reference=$reference"
} >> "$GITHUB_OUTPUT"
echo "Base binary address ($BACKEND, $MODE): $reference"
