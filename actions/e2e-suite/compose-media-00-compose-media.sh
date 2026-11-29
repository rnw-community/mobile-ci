#!/usr/bin/env bash
set -eu
if [ -z "$INPUT_DIR" ] || [ -z "$OUTPUT_DIR" ]; then
  echo "::error::input-dir and output-dir are both required."
  exit 1
fi

set -- --input-dir "$INPUT_DIR" --output-dir "$OUTPUT_DIR"
case "$MODE" in
  frame)
    script=frame-device.sh
    set -- "$@" --device "$DEVICE" --orientation "$ORIENTATION" --background "$BACKGROUND" --canvas "$CANVAS"
    [ -z "$FIT" ] || set -- "$@" --fit "$FIT"
    [ -z "$OUTPUT_TEMPLATE" ] || set -- "$@" --output-template "$OUTPUT_TEMPLATE"
    ;;
  stills)
    script=compose-web-media.sh
    set -- "$@" --device "$DEVICE" --orientation "$ORIENTATION" --background "$BACKGROUND"
    [ -z "$WIDTH" ] || set -- "$@" --width "$WIDTH"
    [ -z "$HEIGHT" ] || set -- "$@" --height "$HEIGHT"
    [ -z "$OUTPUT_TEMPLATE" ] || set -- "$@" --output-template "$OUTPUT_TEMPLATE"
    [ -z "$WEBP_ENCODER" ] || set -- "$@" --webp-encoder "$WEBP_ENCODER"
    [ -z "$MAX_AVIF_BYTES" ] || set -- "$@" --max-avif-bytes "$MAX_AVIF_BYTES"
    [ -z "$MAX_WEBP_BYTES" ] || set -- "$@" --max-webp-bytes "$MAX_WEBP_BYTES"
    ;;
  clips)
    script=compose-web-clips.sh
    [ -z "$OUTPUT_TEMPLATE" ] || set -- "$@" --output-template "$OUTPUT_TEMPLATE"
    [ -z "$WEBP_ENCODER" ] || set -- "$@" --webp-encoder "$WEBP_ENCODER"
    [ -z "$WEBM_CODEC" ] || set -- "$@" --webm-codec "$WEBM_CODEC"
    [ -z "$MAX_SECONDS" ] || set -- "$@" --max-seconds "$MAX_SECONDS"
    [ -z "$FPS" ] || set -- "$@" --fps "$FPS"
    [ -z "$MAX_WEBM_BYTES" ] || set -- "$@" --max-webm-bytes "$MAX_WEBM_BYTES"
    [ -z "$MAX_MP4_BYTES" ] || set -- "$@" --max-mp4-bytes "$MAX_MP4_BYTES"
    [ -z "$MAX_POSTER_BYTES" ] || set -- "$@" --max-poster-bytes "$MAX_POSTER_BYTES"
    ;;
  *)
    echo "::error::Unsupported mode '$MODE'; expected frame, stills, or clips."
    exit 1
    ;;
esac
[ -z "$SCENES" ] || set -- "$@" --scenes "$SCENES"
if [ "$MODE" != clips ]; then
  [ -z "$FRAMES_DIR" ] || set -- "$@" --frames-dir "$FRAMES_DIR"
  [ -z "$FRAME_FILE" ] || set -- "$@" --frame "$FRAME_FILE"
  [ -z "$FRAME_CUTOUT" ] || set -- "$@" --cutout "$FRAME_CUTOUT"
fi

manifest="$(mktemp -d "$RUNNER_TEMP/compose-media.XXXXXX")/manifest.tsv"
set -- "$@" --manifest "$manifest"
bash "$MEDIA_SCRIPTS_DIR/$script" "$@"

if [ ! -f "$manifest" ]; then
  echo "::error::$script exited 0 but wrote no manifest, so what it published is unknown."
  exit 1
fi
count="$(grep -c . "$manifest" || true)"
echo "manifest=$manifest" >> "$GITHUB_OUTPUT"
echo "count=$count" >> "$GITHUB_OUTPUT"
echo "Published $count file(s) to $OUTPUT_DIR ($MODE)." >> "$GITHUB_STEP_SUMMARY"
