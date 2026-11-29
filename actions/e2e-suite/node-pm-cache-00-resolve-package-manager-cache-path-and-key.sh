#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
case "$PACKAGE_MANAGER" in
  pnpm)
    lockfile=pnpm-lock.yaml
    store="$(pnpm store path --silent)"
    ;;
  yarn)
    lockfile=yarn.lock
    major="$(yarn --version | cut -d. -f1)"
    case "$major" in
      ''|*[!0-9]*)
        echo "::error::Cannot read the yarn major version from 'yarn --version'."
        exit 1
        ;;
    esac
    if [ "$major" -ge 2 ]; then
      store="$(yarn config get cacheFolder)"
    else
      store="$(yarn cache dir)"
    fi
    ;;
  npm)
    lockfile=package-lock.json
    if [ ! -f "$lockfile" ] && [ -f npm-shrinkwrap.json ]; then lockfile=npm-shrinkwrap.json; fi
    store="$(npm config get cache)"
    ;;
  *)
    echo "::error::Unsupported package-manager '$PACKAGE_MANAGER'; expected npm, yarn or pnpm."
    exit 1
    ;;
esac
if [ -z "$store" ]; then
  echo "::error::$PACKAGE_MANAGER reported an empty cache path."
  exit 1
fi
if [ ! -f "$lockfile" ]; then
  echo "::error::No $lockfile in '$WORKING_DIRECTORY'; the cache key is derived from it."
  exit 1
fi
if command -v sha256sum >/dev/null 2>&1; then
  hash="$(sha256sum "$lockfile" | cut -d' ' -f1)"
else
  hash="$(shasum -a 256 "$lockfile" | cut -d' ' -f1)"
fi
prefix="node-pm-v1-${RUNNER_OS_NAME}-${RUNNER_ARCH_NAME}-${PACKAGE_MANAGER}-"
cache_path="$store"
if [ "$PACKAGE_MANAGER" = pnpm ] && [ "$RUNNER_OS_NAME" = Linux ]; then
  prefix='node-pm-v2-Linux-pnpm-'
  case "$store" in
    "$HOME"/*) cache_path='~'"${store#"$HOME"}" ;;
  esac
fi
echo "path=$cache_path" >> "$GITHUB_OUTPUT"
echo "key=${prefix}${hash}" >> "$GITHUB_OUTPUT"
echo "restore-prefix=$prefix" >> "$GITHUB_OUTPUT"
