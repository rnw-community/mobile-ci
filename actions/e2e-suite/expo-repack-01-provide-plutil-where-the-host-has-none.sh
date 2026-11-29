#!/usr/bin/env bash
set -euo pipefail
if [ "$PLATFORM" != ios ] || command -v plutil >/dev/null 2>&1; then
  echo "shim-dir=" >> "$GITHUB_OUTPUT"
  exit 0
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "::error::@expo/repack-app converts the iOS Info.plist with macOS plutil, which this host does not have, and the stand-in this action provides runs on python3, which this host does not have either. Install python3 on the repack host."
  exit 1
fi
shim_dir="$RUNNER_TEMP/expo-repack/plutil"
mkdir -p "$shim_dir"
cat > "$shim_dir/plutil" <<'PLUTIL'
#!/usr/bin/env python3
import plistlib
import sys

FORMATS = {'xml1': plistlib.FMT_XML, 'binary1': plistlib.FMT_BINARY}

arguments = sys.argv[1:]
if len(arguments) != 3 or arguments[0] != '-convert' or arguments[1] not in FORMATS:
    sys.stderr.write(
        'plutil ' + ' '.join(arguments) + ': not implemented. This is the stand-in '
        'rnw-community/mobile-ci expo-repack provides on a host with no plutil, and it '
        'implements only the in-place "plutil -convert xml1|binary1 <file>" '
        '@expo/repack-app uses. Run the repack on a host with a real plutil, or extend '
        'the stand-in.\n'
    )
    sys.exit(2)
path = arguments[2]
try:
    with open(path, 'rb') as handle:
        value = plistlib.load(handle)
    encoded = plistlib.dumps(value, fmt=FORMATS[arguments[1]], sort_keys=False)
except Exception as error:
    sys.stderr.write(f'{path}: not a property list plutil can convert: {error}\n')
    sys.exit(1)
with open(path, 'wb') as handle:
    handle.write(encoded)
PLUTIL
chmod +x "$shim_dir/plutil"
echo "shim-dir=$shim_dir" >> "$GITHUB_OUTPUT"
echo "This host has no plutil; @expo/repack-app converts the Info.plist with the python3 stand-in at $shim_dir/plutil."
