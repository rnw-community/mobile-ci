#!/usr/bin/env bash
set -euo pipefail

case "$MODE" in
  restore|save) ;;
  *) echo "::error::mode must be 'restore' or 'save' (got '$MODE')."; exit 1 ;;
esac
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

cd "$WORKING_DIRECTORY"
root="$PWD"
root_physical="$(pwd -P)"

nearest_existing_ancestor() {
  local probe="$1" parent
  while [ ! -e "$probe" ]; do
    parent="$(dirname "$probe")"
    [ "$parent" = "$probe" ] && break
    probe="$parent"
  done
  (cd "$probe" 2>/dev/null && pwd -P)
}

absolute=()
exclude_prefixes=('./.git/' './.build/')
for directory in "$DERIVED_DATA_DIR" "$SPM_CLONES_DIR" "$CAS_DIR"; do
  case "$directory" in
    '') echo "::error::derived-data-dir, spm-clones-dir and cas-dir must all be non-empty."; exit 1 ;;
    /*) resolved="$directory" ;;
    *) resolved="$root/$directory" ;;
  esac
  case "$resolved" in
    *[[:space:]]*|*'*'*|*'?'*|*'['*)
      echo "::error::Cache directory '$resolved' contains whitespace or a shell glob metacharacter; xcodebuild-args is an unquoted shell word list and cannot carry it."
      exit 1
      ;;
  esac
  case "/$directory/" in
    */../*|*/./*)
      echo "::error::Cache directory '$directory' must not contain '.' or '..' segments; the local backend rsyncs into it with --delete, so a path that resolves back to the checkout would delete the checkout."
      exit 1
      ;;
  esac
  case "$directory" in
    /*) ;;
    *)
      ancestor="$(nearest_existing_ancestor "$resolved")"
      case "${ancestor:-/}/" in
        "$root_physical"/) ;;
        "$root_physical"/*) ;;
        *)
          echo "::error::The nearest existing ancestor of relative cache directory '$directory' is '${ancestor:-<unresolvable>}', outside the working directory '$root_physical' — a symlink in the checkout is redirecting it. Refusing to create anything there."
          exit 1
          ;;
      esac
      ;;
  esac
  mkdir -p "$resolved"
  physical="$(cd "$resolved" && pwd -P)"
  if [ "$physical" = "$root_physical" ] || [ "$physical" = '/' ]; then
    echo "::error::Cache directory '$directory' resolves to '$physical', which is the working directory or the filesystem root. The local backend rsyncs into it with --delete, so this would erase the checkout."
    exit 1
  fi
  case "$directory" in
    /*) ;;
    *)
      case "$physical/" in
        "$root_physical"/*) ;;
        *)
          echo "::error::Relative cache directory '$directory' resolves to '$physical', outside the working directory '$root_physical' — a symlink in the checkout is redirecting it. The local backend rsyncs into it with --delete, so this would delete files this action does not own. Pass an absolute path if you genuinely mean a directory outside the checkout."
          exit 1
          ;;
      esac
      ;;
  esac
  relative="${resolved#"$root"/}"
  if [ "$relative" != "$resolved" ]; then
    exclude_prefixes+=("./${relative%/}/")
  fi
  absolute+=("$resolved")
done

excluded() {
  for prefix in "${exclude_prefixes[@]}"; do
    case "$1" in
      "$prefix"*) return 0 ;;
    esac
  done
  return 1
}
keep_unexcluded() {
  while IFS= read -r -d '' found; do
    [ -n "$found" ] || continue
    excluded "$found" && continue
    printf '%s\0' "$found"
  done
}

matched="${RUNNER_TEMP}/xcode-cache-fingerprint-$$.list"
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
        | keep_unexcluded >> "$matched"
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
  echo "::error::fingerprint-paths matched no files under '$root'; a cache key over an empty fingerprint would collide across unrelated projects."
  rm -f "$matched"
  exit 1
fi

hashes="${RUNNER_TEMP}/xcode-cache-fingerprint-$$.hashes"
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
{
  printf 'key=%s\n' "$cache_key"
  printf 'cache-paths<<XCODE_CACHE_PATHS_EOF\n'
  printf '%s\n' "${absolute[@]}"
  printf 'XCODE_CACHE_PATHS_EOF\n'
  printf 'xcodebuild-args=-derivedDataPath %s' "${absolute[0]}"
  printf ' -clonedSourcePackagesDirPath %s' "${absolute[1]}"
  printf ' COMPILATION_CACHE_ENABLE_CACHING=YES'
  printf ' COMPILATION_CACHE_CAS_PATH=%s\n' "${absolute[2]}"
} >> "$GITHUB_OUTPUT"
