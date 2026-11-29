#!/usr/bin/env bash
{
  echo '### ccache stats'
  echo '```'
  ccache --show-stats --verbose
  echo '```'
} >> "$GITHUB_STEP_SUMMARY" || true
