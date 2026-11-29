#!/usr/bin/env bash
set -euo pipefail
if command -v oras >/dev/null 2>&1 && grep -qE "^Version:[[:space:]]+${ORAS_VERSION}\$" <<EOF; then
$(oras version 2>/dev/null)
EOF
  echo "Reusing the oras ${ORAS_VERSION} already on PATH."
  exit 0
fi

case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *)
    echo "::error::oras is not available for $(uname -s); the ghcr backend cannot run on this runner. Use backend: artifact."
    exit 1
    ;;
esac
case "$(uname -m)" in
  x86_64|amd64) arch=amd64 ;;
  arm64|aarch64) arch=arm64 ;;
  *)
    echo "::error::oras is not available for $(uname -m); the ghcr backend cannot run on this runner. Use backend: artifact."
    exit 1
    ;;
esac

expected=''
while IFS= read -r line; do
  [ -n "$line" ] || continue
  case "$line" in
    "${os}_${arch}="*) expected="${line#*=}" ;;
  esac
done <<< "$ORAS_CHECKSUMS"
if [ -z "$expected" ]; then
  echo "::error::No oras is on PATH and oras-checksums has no ${os}_${arch} entry for version ${ORAS_VERSION}, so no verified binary can be installed. Add the checksum of oras_${ORAS_VERSION}_${os}_${arch}.tar.gz, or preinstall oras ${ORAS_VERSION} on the runner."
  exit 1
fi

install_dir="$RUNNER_TEMP/expo-base-binary-oras"
rm -rf "$install_dir"
mkdir -p "$install_dir"
asset="oras_${ORAS_VERSION}_${os}_${arch}.tar.gz"
curl -fsSL -o "$install_dir/$asset" \
  "https://github.com/oras-project/oras/releases/download/v${ORAS_VERSION}/${asset}"
if command -v sha256sum >/dev/null 2>&1; then
  actual=$(sha256sum "$install_dir/$asset" | cut -d' ' -f1)
else
  actual=$(shasum -a 256 "$install_dir/$asset" | cut -d' ' -f1)
fi
if [ "$actual" != "$expected" ]; then
  echo "::error::$asset hashes to $actual, not the pinned $expected."
  exit 1
fi
tar -xzf "$install_dir/$asset" -C "$install_dir" oras
chmod +x "$install_dir/oras"
echo "$install_dir" >> "$GITHUB_PATH"
echo "Installed oras ${ORAS_VERSION} (${os}_${arch}) into $install_dir."
