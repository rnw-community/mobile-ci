#!/usr/bin/env bash
set -euo pipefail
cd "$WORKING_DIRECTORY"
: "${BUNDLE_ID:?bundle-id is required}"
case "$UPLOAD" in
  true) destination='upload' ;;
  false) destination='export' ;;
  *) echo "::error::upload must be 'true' or 'false' (got '$UPLOAD')."; exit 1 ;;
esac

xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}
export_method_xml=$(xml_escape "$EXPORT_METHOD")
team_id_xml=$(xml_escape "$TEAM_ID")
signing_certificate_xml=$(xml_escape "$SIGNING_CERTIFICATE")
bundle_id_xml=$(xml_escape "$BUNDLE_ID")
profile_uuid_xml=$(xml_escape "$PROFILE_UUID")

export_options="$RUNNER_TEMP/xcode-archive-upload-ExportOptions-$$.plist"
cat > "$export_options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>${export_method_xml}</string>
<key>destination</key><string>${destination}</string>
<key>teamID</key><string>${team_id_xml}</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>${signing_certificate_xml}</string>
<key>provisioningProfiles</key><dict>
<key>${bundle_id_xml}</key><string>${profile_uuid_xml}</string>
</dict>
<key>distributionBundleIdentifier</key><string>${bundle_id_xml}</string>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
plutil -lint "$export_options" > /dev/null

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
assert_removable_child 'export-path' "$EXPORT_PATH"
rm -rf "$EXPORT_PATH"
args=(-exportArchive -archivePath "$ARCHIVE_PATH" -exportPath "$EXPORT_PATH" -exportOptionsPlist "$export_options")
if [ "$destination" = 'upload' ]; then
  : "${ASC_KEY_ID:?asc-key-id is required when upload is true}"
  : "${ASC_ISSUER_ID:?asc-issuer-id is required when upload is true}"
  : "${ASC_KEY_PATH:?asc-key-path is required when upload is true}"
  test -s "$ASC_KEY_PATH" || { echo "::error::No App Store Connect key at '$ASC_KEY_PATH'."; exit 1; }
  args+=(-authenticationKeyPath "$ASC_KEY_PATH")
  args+=(-authenticationKeyID "$ASC_KEY_ID")
  args+=(-authenticationKeyIssuerID "$ASC_ISSUER_ID")
  echo "Exporting and uploading $ARCHIVE_PATH to App Store Connect"
else
  echo "Exporting $ARCHIVE_PATH to $EXPORT_PATH without contacting App Store Connect"
fi
echo "export-path=$EXPORT_PATH" >> "$GITHUB_OUTPUT"
xcodebuild "${args[@]}"
rm -f "$export_options"
