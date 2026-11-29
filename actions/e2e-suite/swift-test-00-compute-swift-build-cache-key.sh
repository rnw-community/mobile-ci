#!/usr/bin/env bash
set -euo pipefail
case "$BACKEND" in
  github) ;;
  local)
    if [ -z "$LOCAL_DIR" ]; then
      echo "::error::backend 'local' requires local-dir."
      exit 1
    fi
    ;;
  *) echo "::error::backend must be 'github' or 'local' (got '$BACKEND')."; exit 1 ;;
esac
cd "$PACKAGE_PATH"
test -f Package.swift || { echo "::error::No Package.swift under '$PACKAGE_PATH'."; exit 1; }
package_physical="$(pwd -P)"
mkdir -p .build
build_physical="$(cd .build && pwd -P)"
case "$build_physical/" in
  "$package_physical"/*) ;;
  *)
    echo "::error::'.build' under '$PACKAGE_PATH' resolves to '$build_physical', outside the package directory '$package_physical' — a symlink is redirecting it. Saving would copy whatever it points at into the cache, and restoring would 'rsync --delete' into it."
    exit 1
    ;;
esac
excluded() {
  case "$1" in
    ./.git/*|./.build/*) return 0 ;;
  esac
  return 1
}
matched="${RUNNER_TEMP}/swift-test-fingerprint-$$.list"
: > "$matched"
while IFS= read -r pattern; do
  case "$pattern" in
    '') continue ;;
    *'**'*)
      prefix="${pattern%%'**'*}"
      name="${pattern#*'**'}"
      name="${name#/}"
      case "$name" in
        ''|*/*) echo "::error::fingerprint-paths pattern '$pattern' must end in a bare filename glob after '**/', e.g. 'Sources/**/*.swift'."; exit 1 ;;
      esac
      find . -type f -path "./${prefix}*" -name "$name" -print0 \
        | while IFS= read -r -d '' found; do
            excluded "$found" && continue
            printf '%s\0' "$found"
          done >> "$matched"
      ;;
    *'*'*|*'?'*|*'['*)
      # shellcheck disable=SC2086
      for candidate in $pattern; do
        [ -f "$candidate" ] || continue
        excluded "./${candidate#./}" && continue
        printf '%s\0' "$candidate" >> "$matched"
      done
      ;;
    *)
      [ -f "$pattern" ] || continue
      excluded "./${pattern#./}" && continue
      printf '%s\0' "$pattern" >> "$matched"
      ;;
  esac
done < <(printf '%s\n' "$FINGERPRINT_PATHS" | tr '[:blank:]' '\n')
if [ ! -s "$matched" ]; then
  echo "::error::fingerprint-paths matched no files under '$PACKAGE_PATH'; a cache key over an empty fingerprint would collide across unrelated packages."
  rm -f "$matched"
  exit 1
fi
hashes="${RUNNER_TEMP}/swift-test-fingerprint-$$.hashes"
xargs -0 shasum -a 256 -- < "$matched" | LC_ALL=C sort -u > "$hashes"
count=$(grep -c . "$hashes" || true)
fingerprint=$(shasum -a 256 < "$hashes" | cut -c1-40)
rm -f "$matched" "$hashes"
test -n "$fingerprint"
echo "Fingerprinted ${count} file(s) into $fingerprint"
cache_key="${KEY_PREFIX}-${RUNNER_OS}-${RUNNER_ARCH}-${TOOLCHAIN}-${fingerprint}"
case "$cache_key" in
  ''|*/*|*..*)
    echo "::error::The computed cache key '$cache_key' is not a single safe path component; key-prefix and toolchain must not contain '/' or '..', which the local backend would follow out of local-dir."
    exit 1
    ;;
esac
echo "key=$cache_key" >> "$GITHUB_OUTPUT"
