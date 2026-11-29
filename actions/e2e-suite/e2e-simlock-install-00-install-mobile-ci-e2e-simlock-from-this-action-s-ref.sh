#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "$GITHUB_ACTION_PATH/../../scripts/fetch-e2e-simlock.sh"
e2e_simlock_install "$GITHUB_ACTION_PATH/../../packages/e2e-simlock" "$E2E_DIR"
