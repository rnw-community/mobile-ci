#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
version="$(pnpm --version)"
version_at_least() { [ "$(printf '%s\n' "$1" "$version" | sort -V | head -n 1)" = "$1" ]; }
if ! version_at_least 10.14.0; then
  echo "::warning::pnpm $version cannot fetch for another architecture (needs 10.14); this store holds this runner's architecture only."
  exit 0
fi
scratch="$(mktemp -d "$RUNNER_TEMP/pnpm-store-seed.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
if version_at_least 12.0.0; then
  pnpm_config_supported_architectures='{"os":["linux"],"cpu":["x64","arm64"],"libc":["glibc"]}' \
    pnpm_config_virtual_store_dir="$scratch/virtual-store" pnpm fetch
  rm -f node_modules/.modules.yaml node_modules/.pnpm-workspace-state-v1.json
  rmdir node_modules 2>/dev/null || true
else
  pnpm fetch --os=linux --cpu=x64 --cpu=arm64 --libc=glibc \
    --modules-dir="$scratch/modules" --virtual-store-dir="$scratch/virtual-store"
fi
