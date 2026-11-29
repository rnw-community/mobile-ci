#!/usr/bin/env bash
set -uo pipefail
shopt -s nullglob
echo "::warning::The install cache restore failed; removing anything it extracted so the install downloads afresh."
while IFS= read -r pattern; do
  pattern="${pattern#"${pattern%%[![:space:]]*}"}"
  pattern="${pattern%"${pattern##*[![:space:]]}"}"
  case "$pattern" in
    '' | /* | *..*) continue ;;
  esac
  for match in $pattern; do
    rm -rf -- "$match"
  done
done <<< "$CACHE_PATHS"
