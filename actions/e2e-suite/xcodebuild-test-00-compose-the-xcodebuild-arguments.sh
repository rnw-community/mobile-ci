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
case "$MODE" in
  build|test|build-and-test) ;;
  *) echo "::error::mode must be 'build', 'test' or 'build-and-test' (got '$MODE')."; exit 1 ;;
esac
if [ -n "$DESTINATION_ID" ]; then
  if ! grep -qE '^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$' <<EOF; then
$DESTINATION_ID
EOF
    echo "::error::destination-id must be a simulator UDID (got '$DESTINATION_ID')."
    exit 1
  fi
  destination="platform=iOS Simulator,id=$DESTINATION_ID"
elif [ "$MODE" = 'build' ]; then
  destination='generic/platform=iOS Simulator'
else
  echo "::error::destination-id is required for mode '$MODE'; only mode 'build' can target a generic simulator."
  exit 1
fi

args=()
if [ -n "$PROJECT" ]; then
  test -e "$PROJECT" || { echo "::error::No project at '$PROJECT'."; exit 1; }
  args+=(-project "$PROJECT")
  container="$PROJECT"
else
  test -e "$WORKSPACE" || { echo "::error::No workspace at '$WORKSPACE'."; exit 1; }
  args+=(-workspace "$WORKSPACE")
  container="$WORKSPACE"
fi
args+=(-scheme "$SCHEME" -configuration "$CONFIGURATION" -sdk "$SDK")
args+=(-destination "$destination")
args+=(-skipMacroValidation -skipPackagePluginValidation)
if [ -n "$TEST_PLAN" ]; then
  args+=(-testPlan "$TEST_PLAN")
fi

resolved_lockfile=''
for candidate in \
  'Package.resolved' \
  "$container/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" \
  "$container/xcshareddata/swiftpm/Package.resolved"; do
  if [ -f "$candidate" ]; then
    resolved_lockfile="$candidate"
    break
  fi
done
if [ -n "$resolved_lockfile" ]; then
  echo "Package.resolved found at '$resolved_lockfile'; disabling automatic package resolution."
  args+=(-disableAutomaticPackageResolution)
else
  echo '::notice::No Package.resolved found; leaving automatic package resolution enabled.'
fi

# shellcheck disable=SC2086
for word in $XCODEBUILD_ARGS; do
  args+=("$word")
done

{
  printf 'common-args<<XCODEBUILD_ARGS_EOF\n'
  printf '%s\n' "${args[@]}"
  printf 'XCODEBUILD_ARGS_EOF\n'
} >> "$GITHUB_OUTPUT"
