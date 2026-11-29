#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
if [ -n "$PROJECT" ] && [ -n "$WORKSPACE" ]; then
  echo '::error::Set exactly one of project/workspace, not both.'
  exit 1
fi
if [ -z "$PROJECT" ] && [ -z "$WORKSPACE" ]; then
  echo '::error::Set exactly one of project/workspace.'
  exit 1
fi
: "${TEAM_ID:?team-id is required}"
: "${BUILD_NUMBER:?build-number is required}"
: "${PROFILE_UUID:?profile-uuid is required}"

PWD_PHYSICAL="$(pwd -P)"
nearest_existing_ancestor() {
  local probe="$1" parent
  while [ ! -e "$probe" ]; do
    parent="$(dirname "$probe")"
    [ "$parent" = "$probe" ] && break
    probe="$parent"
  done
  (cd "$probe" 2>/dev/null && pwd -P)
}
assert_removable_child() {
  local label="$1"
  local candidate="$2"
  case "$candidate" in
    ''|.|..) echo "::error::${label} '$candidate' must be a path inside working-directory, not the directory itself."; return 1 ;;
    /*) echo "::error::${label} '$candidate' is absolute; only a path inside working-directory may be removed by this action."; return 1 ;;
  esac
  case "/$candidate/" in
    */../*|*/./*) echo "::error::${label} '$candidate' must not contain '.' or '..' segments."; return 1 ;;
  esac
  local parent
  parent="$(dirname "$candidate")"
  local real_root ancestor
  real_root="$PWD_PHYSICAL"
  ancestor="$(nearest_existing_ancestor "$parent")"
  case "${ancestor:-/}/" in
    "$real_root"/) ;;
    "$real_root"/*) ;;
    *)
      echo "::error::The nearest existing ancestor of ${label} '$candidate' is '${ancestor:-<unresolvable>}', outside working-directory '$real_root' — a symlink is redirecting it. Refusing to create or remove anything there."
      return 1
      ;;
  esac
  mkdir -p "$parent"
  local real_parent
  real_parent="$(cd "$parent" && pwd -P)"
  if [ "$real_parent" != "$real_root" ]; then
    case "$real_parent/" in
      "$real_root"/*) : ;;
      *) echo "::error::${label} '$candidate' resolves to '$real_parent', outside working-directory '$real_root' — an intermediate symlink would make this action remove data it does not own."; return 1 ;;
    esac
  fi
  return 0
}

archive_path="$ARCHIVE_PATH_INPUT"
if [ -z "$archive_path" ]; then
  archive_path="build/${SCHEME}.xcarchive"
fi
assert_removable_child 'archive-path' "$archive_path"
rm -rf "$archive_path"
mkdir -p "$(dirname "$archive_path")"

args=()
if [ -n "$PROJECT" ]; then
  test -e "$PROJECT" || { echo "::error::No project at '$PROJECT'."; exit 1; }
  args+=(-project "$PROJECT")
else
  test -e "$WORKSPACE" || { echo "::error::No workspace at '$WORKSPACE'."; exit 1; }
  args+=(-workspace "$WORKSPACE")
fi
args+=(-scheme "$SCHEME" -configuration "$CONFIGURATION")
args+=(-destination 'generic/platform=iOS' -archivePath "$archive_path")
args+=(-skipMacroValidation -skipPackagePluginValidation)
args+=("DEVELOPMENT_TEAM=$TEAM_ID" "CURRENT_PROJECT_VERSION=$BUILD_NUMBER")
args+=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$SIGNING_CERTIFICATE")
args+=("PROVISIONING_PROFILE_SPECIFIER=$PROFILE_UUID")
# shellcheck disable=SC2086
for word in $XCODEBUILD_ARGS; do
  args+=("$word")
done

echo "Archiving build $BUILD_NUMBER into $archive_path"
xcodebuild "${args[@]}" archive
test -d "$archive_path" || { echo "::error::xcodebuild reported success but produced no archive at '$archive_path'."; exit 1; }
echo "archive-path=$archive_path" >> "$GITHUB_OUTPUT"
