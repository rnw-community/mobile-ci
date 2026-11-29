#!/usr/bin/env bash
echo "::error::e2e-suite mode must be 'validate', 'run' or 'release'; got '$MODE'."
exit 1
