#!/usr/bin/env bash
if [ -n "${REDROID_EFFECTIVE_CONTAINER_NAME:-}" ]; then
  timeout 30 sudo docker rm -f "$REDROID_EFFECTIVE_CONTAINER_NAME" || true
else
  timeout 30 sudo docker rm -f "$CONTAINER_NAME_INPUT" || true
fi
if [ -n "${REDROID_DATA_DIR:-}" ]; then
  timeout 30 sudo rm -rf "$REDROID_DATA_DIR" || true
fi
