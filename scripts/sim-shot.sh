#!/bin/bash
# Takes a simulator screenshot once the screen has stopped changing, so there's no need to guess a
# `sleep` before it. Two identical frames in a row count as settled.
#
# Usage: scripts/sim-shot.sh <out.png> [udid]     # udid defaults to the booted simulator
#
# A screen that never settles (a spinner, a blinking cursor) is saved after SIM_SHOT_TIMEOUT seconds
# (default 8), with a note.

set -euo pipefail

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
  exit 2
fi
OUT="$1"
DEVICE="${2:-booted}"
TIMEOUT="${SIM_SHOT_TIMEOUT:-8}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

shot() {
  # simctl reports each capture on stderr, so show it only when the capture fails.
  xcrun simctl io "$DEVICE" screenshot "$1" >/dev/null 2>"$TMP/error" || { cat "$TMP/error" >&2; exit 1; }
}

shot "$TMP/previous.png"
SECONDS=0
while true; do
  sleep 0.5
  shot "$TMP/current.png"
  cmp -s "$TMP/previous.png" "$TMP/current.png" && break
  if [ "$SECONDS" -ge "$TIMEOUT" ]; then
    echo "Screen still changing after ${TIMEOUT}s; saved the latest frame." >&2
    break
  fi
  mv "$TMP/current.png" "$TMP/previous.png"
done

mv "$TMP/current.png" "$OUT"
echo "$OUT"
