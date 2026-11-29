#!/usr/bin/env bash
set -euo pipefail
apks=()
while IFS= read -r apk; do
  apks+=("$apk")
done < <(find "$APP_DIR/android/app/build/outputs/apk/release" \
           -maxdepth 1 -type f -name '*.apk' ! -name '*unsigned*' | sort)
if [ "${#apks[@]}" -ne 1 ]; then
  echo "::error::Expected exactly 1 signed release APK, found ${#apks[@]}: ${apks[*]:-<none>}"
  exit 1
fi
apk_path="${apks[0]}"
unzip -l "$apk_path" | grep -F 'assets/index.android.bundle' > /dev/null
mkdir -p "$OUTPUT_DIR"
cp "$apk_path" "$OUTPUT_DIR/app-release.apk"
echo "app-path=$OUTPUT_DIR/app-release.apk" >> "$GITHUB_OUTPUT"
