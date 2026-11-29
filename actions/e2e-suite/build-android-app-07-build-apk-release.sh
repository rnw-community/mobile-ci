#!/usr/bin/env bash
set -euo pipefail
gradle_args=()
if [ -n "$GRADLE_ARGS" ]; then
  normalized_gradle_args="${GRADLE_ARGS//$'\n'/ }"
  normalized_gradle_args="${normalized_gradle_args//$'\r'/ }"
  read -r -a gradle_args <<< "$normalized_gradle_args"
fi
gradle_args+=(-Pandroid.enableShrinkResourcesInReleaseBuilds=false)

if [ -n "$ANDROID_ABIS" ]; then
  IFS=, read -r -a abi_list <<< "$ANDROID_ABIS"
  case "$ANDROID_ABIS" in
    ,*|*,|*,,*) abi_list=('') ;;
  esac
  for abi in "${abi_list[@]}"; do
    case "$abi" in
      armeabi-v7a|arm64-v8a|x86|x86_64) ;;
      *)
        echo "::error::android-abis '$ANDROID_ABIS' must be a comma-separated list of armeabi-v7a, arm64-v8a, x86 and x86_64, without spaces."
        exit 1
        ;;
    esac
  done
  already_pinned=false
  for arg in ${gradle_args[@]+"${gradle_args[@]}"}; do
    case "$arg" in
      -PreactNativeArchitectures=*)
        if [ "${arg#*=}" != "$ANDROID_ABIS" ]; then
          echo "::error::android-abis is '$ANDROID_ABIS' but gradle-args passes $arg. Gradle would build one set of ABIs while the native key describes another; drop one of the two."
          exit 1
        fi
        already_pinned=true
        ;;
    esac
  done
  env_abis="${ORG_GRADLE_PROJECT_reactNativeArchitectures:-}"
  if [ -n "$env_abis" ] && [ "$env_abis" != "$ANDROID_ABIS" ]; then
    echo "::error::android-abis is '$ANDROID_ABIS' but ORG_GRADLE_PROJECT_reactNativeArchitectures is '$env_abis'. Gradle would build one set of ABIs while the native key describes another; drop one of the two."
    exit 1
  fi
  if [ "$already_pinned" = false ]; then
    gradle_args+=("-PreactNativeArchitectures=$ANDROID_ABIS")
  fi
fi

build_start=$(date +%s)
gradle_log="$RUNNER_TEMP/mobile-ci-gradle-build.log"
if ! ./gradlew --no-daemon "$GRADLE_TASK" ${gradle_args[@]+"${gradle_args[@]}"} 2>&1 | tee "$gradle_log"; then
  missing="$(awk '/Failed to install the following SDK components/ { listing = 1; next } listing && match($0, /^[[:space:]]+[a-z-]+;[A-Za-z0-9._-]+([[:space:]]|$)/) { split(substr($0, RSTART, RLENGTH), field, " "); print field[1] }' "$gradle_log" | sort -u)"
  if [ -z "$missing" ]; then
    exit 1
  fi
  sdk_root=''
  [ ! -f local.properties ] || sdk_root="$(sed -n 's/^sdk\.dir=//p' local.properties | tail -n 1)"
  sdk_root="${sdk_root:-${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}}"
  sdkmanager=''
  for candidate in "$sdk_root"/cmdline-tools/*/bin/sdkmanager; do
    [ -x "$candidate" ] && sdkmanager="$candidate" && break
  done
  if [ -z "$sdkmanager" ]; then
    echo "::error::Infrastructure failure: Gradle could not install the SDK component(s) $(echo "$missing" | tr '\n' ' ')and no sdkmanager is on the SDK root to retry them."
    exit 1
  fi
  echo "::warning::Gradle could not install the SDK component(s) $(echo "$missing" | tr '\n' ' ')(a truncated or corrupt download); installing them with sdkmanager, up to 3 attempts each, and building once more."
  for package in $missing; do
    installed=0
    for attempt in 1 2 3; do
      if "$sdkmanager" --sdk_root="$sdk_root" --install "$package" < <(yes 2>/dev/null); then
        installed=1
        break
      fi
      echo "sdkmanager could not install '$package' (attempt $attempt of 3)."
      [ "$attempt" = 3 ] || sleep $((attempt * 15))
    done
    if [ "$installed" != 1 ]; then
      echo "::error::Infrastructure failure: sdkmanager could not install the SDK component '$package' after 3 attempts."
      exit 1
    fi
  done
  ./gradlew --no-daemon "$GRADLE_TASK" ${gradle_args[@]+"${gradle_args[@]}"}
fi
build_end=$(date +%s)
{
  echo "### Android build (cold — native build ran)"
  echo "Duration: $((build_end - build_start))s"
  echo "ABIs: ${ANDROID_ABIS:-every ABI the project declares}"
  echo "Native compile jobs: ${MOBILE_CI_COMPILE_SLOTS:-unbounded (ninja default)}"
} >> "$GITHUB_STEP_SUMMARY"
