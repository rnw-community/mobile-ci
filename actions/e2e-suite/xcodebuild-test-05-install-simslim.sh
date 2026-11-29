#!/usr/bin/env bash
set -euo pipefail
if ! grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' <<EOF; then
$SIMSLIM_VERSION
EOF
  echo "::error::simslim-version '$SIMSLIM_VERSION' must be a plain X.Y.Z version (digits and dots only) to be used safely in a local path and release URL."
  exit 1
fi
if [ -n "$SIMSLIM_SHA256" ] && ! grep -qE '^[0-9a-f]{64}$' <<EOF; then
$SIMSLIM_SHA256
EOF
  echo "::error::simslim-sha256 '$SIMSLIM_SHA256' must be empty or a 64-character lowercase hex SHA-256 digest."
  exit 1
fi
expected_version_line="simslim $SIMSLIM_VERSION"
existing_bin="$(command -v simslim || true)"
if [ -n "$existing_bin" ] && [ "$("$existing_bin" version 2>/dev/null | tail -n 1 | tr -d '\r' || true)" = "$expected_version_line" ]; then
  echo "Using existing simslim $SIMSLIM_VERSION already on PATH: $existing_bin"
  exit 0
fi
if [ -z "$SIMSLIM_SHA256" ]; then
  echo "::error::No simslim $SIMSLIM_VERSION on PATH and simslim-sha256 is empty, so the release asset cannot be integrity-checked; refusing to download. Preinstall simslim $SIMSLIM_VERSION on the host or set simslim-sha256 to the asset's digest."
  exit 1
fi
host_arch="$(uname -m)"
if [ "$host_arch" != "arm64" ]; then
  echo "::error::MobAI-App/simslim only publishes macos-arm64 release binaries and this host reports '$host_arch'; preinstall simslim $SIMSLIM_VERSION on PATH (e.g. 'go install github.com/mobai-app/simslim/cmd/simslim@v$SIMSLIM_VERSION') instead."
  exit 1
fi

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

asset_name="simslim-v${SIMSLIM_VERSION}-macos-arm64.tar.gz"
pinned_root="$HOME/.simslim-pinned"
pinned_tarball="$pinned_root/$asset_name"
lock_dir="$pinned_root/.lock-$SIMSLIM_VERSION"
mkdir -p "$pinned_root"

cached_tarball_verified() {
  [ -f "$pinned_tarball" ] && [ "$(sha256_of "$pinned_tarball")" = "$SIMSLIM_SHA256" ]
}

if ! cached_tarball_verified; then
  lock_acquired=''
  lock_deadline=$((SECONDS + 300))
  lock_is_stale() {
    lock_pid="$(cat "$lock_dir/pid" 2>/dev/null || true)"
    if [ -n "$lock_pid" ]; then
      if kill -0 "$lock_pid" 2>/dev/null; then
        [ -n "$(find "$lock_dir" -maxdepth 0 -mmin +60 2>/dev/null)" ]
        return
      fi
      return 0
    else
      [ -n "$(find "$lock_dir" -maxdepth 0 -mmin +1 2>/dev/null)" ]
    fi
  }
  while :; do
    if mkdir "$lock_dir" 2>/dev/null; then
      echo "$$" > "$lock_dir/pid"
      lock_acquired=1
      break
    fi
    if cached_tarball_verified; then
      break
    fi
    if lock_is_stale; then
      echo "::warning::Removing stale simslim download lock '$lock_dir' left behind by a terminated job."
      rm -rf "$lock_dir"
      continue
    fi
    if [ "$SECONDS" -ge "$lock_deadline" ]; then
      echo "::error::Timed out waiting for the simslim download lock '$lock_dir'; a concurrent download on this host may be stuck."
      exit 1
    fi
    sleep 2
  done

  if [ -n "$lock_acquired" ]; then
    cleanup() {
      [ -n "${scratch_dir:-}" ] && rm -rf "$scratch_dir"
      rm -rf "$lock_dir"
    }
    trap cleanup EXIT

    if ! cached_tarball_verified; then
      download_url="https://github.com/MobAI-App/simslim/releases/download/v${SIMSLIM_VERSION}/${asset_name}"
      scratch_dir="$(mktemp -d "$pinned_root/.download-XXXXXX")"
      tarball_path="$scratch_dir/$asset_name"
      curl_exit=0
      http_status="$(curl -sSL --retry 3 --retry-connrefused --max-time 300 -w '%{http_code}' -o "$tarball_path" "$download_url")" || curl_exit=$?
      if [ "$curl_exit" -ne 0 ] || [ "$http_status" != "200" ]; then
        echo "::error::Download of simslim-version '$SIMSLIM_VERSION' from '$download_url' failed (curl exit $curl_exit, HTTP status '$http_status'). Confirm a 'v$SIMSLIM_VERSION' release publishing a $asset_name asset exists at https://github.com/MobAI-App/simslim/releases."
        exit 1
      fi
      actual_sha="$(sha256_of "$tarball_path")"
      if [ "$actual_sha" != "$SIMSLIM_SHA256" ]; then
        echo "::error::SHA-256 mismatch for $asset_name: expected $SIMSLIM_SHA256 (simslim-sha256), got $actual_sha. Refusing to install. If simslim-version was bumped, update simslim-sha256 to the new asset's digest."
        exit 1
      fi
      mv -f "$tarball_path" "$pinned_tarball"
      echo "Downloaded and verified $asset_name against simslim-sha256 $SIMSLIM_SHA256."
    fi
    trap - EXIT
    cleanup
  fi
fi

job_dir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/simslim-${SIMSLIM_VERSION}-XXXXXX")"
if ! cached_tarball_verified; then
  echo "::error::Cached $pinned_tarball no longer matches simslim-sha256 $SIMSLIM_SHA256; refusing to extract from it. Delete it and re-run."
  exit 1
fi
tar -xzf "$pinned_tarball" -C "$job_dir"
job_bin="$job_dir/simslim"
if [ ! -f "$job_bin" ]; then
  echo "::error::$asset_name did not contain a top-level 'simslim' binary; refusing to install."
  exit 1
fi
chmod +x "$job_bin"
if [ "$("$job_bin" version 2>/dev/null | tail -n 1 | tr -d '\r' || true)" != "$expected_version_line" ]; then
  echo "::error::Extracted simslim at '$job_bin' reports '$("$job_bin" version 2>&1 | tail -n 1 || true)', not '$expected_version_line'; refusing to run an unexpected binary."
  exit 1
fi
echo "$job_dir" >> "$GITHUB_PATH"
echo "Installed simslim $SIMSLIM_VERSION for this job at $job_bin (extracted from the digest-verified $pinned_tarball)."
