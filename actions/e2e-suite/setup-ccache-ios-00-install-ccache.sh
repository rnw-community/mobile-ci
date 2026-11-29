#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$CCACHE_DIR_INPUT"
if [ -n "$DERIVED_DATA_DIR_INPUT" ]; then
  mkdir -p "$DERIVED_DATA_DIR_INPUT"
fi
if ! command -v ccache >/dev/null; then
  command -v brew >/dev/null || {
    echo '::error::ccache is not installed and Homebrew is unavailable.'
    exit 1
  }
  brew list ccache >/dev/null 2>&1 || brew install ccache
fi
ccache --version
if command -v brew >/dev/null; then
  echo "$(brew --prefix ccache)/libexec" >> "$GITHUB_PATH"
fi
echo "USE_CCACHE=1" >> "$GITHUB_ENV"
echo "CCACHE_COMPRESS=true" >> "$GITHUB_ENV"
echo "CCACHE_MAXSIZE=$MAX_SIZE" >> "$GITHUB_ENV"
echo "CCACHE_NOHASHDIR=true" >> "$GITHUB_ENV"
echo "CCACHE_DIR=$CCACHE_DIR_INPUT" >> "$GITHUB_ENV"
echo "CCACHE_BASEDIR=$GITHUB_WORKSPACE" >> "$GITHUB_ENV"
