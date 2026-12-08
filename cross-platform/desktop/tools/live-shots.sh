#!/bin/sh
# Live check on Hyprland: runs the real app (layer-shell surfaces, the desktop's own UI font) and crops
# only its own surfaces out of the screen with grim, using the geometry from `hyprctl layers`.
#   tools/live-shots.sh [output-dir]      default: /tmp/reelbrief-live
# REELBRIEF_NO_HIDE=1 skips the no_screen_share rule that would otherwise blank the pill in grim.
# SCALE is the monitor scale (grim -s); 1.6 on the development machine.
cd "$(dirname "$0")/.." || exit 1
BIN=${BIN:-./build/reelbrief-desktop}
OUT=${1:-/tmp/reelbrief-live}
SCALE=${SCALE:-1.6}
mkdir -p "$OUT"
export HYPRLAND_INSTANCE_SIGNATURE=${HYPRLAND_INSTANCE_SIGNATURE:-$(ls -t "$XDG_RUNTIME_DIR/hypr" | head -1)}
export REELBRIEF_NO_HIDE=1 REELBRIEF_REDUCED_MOTION=1

layer() { hyprctl layers -j | jq -r --arg ns "$1" '.. | objects | select(.namespace? == $ns) | "\(.x),\(.y) \(.w)x\(.h)"' | head -1; }
shoot() { # <namespace> <file>
  g=$(layer "$1"); [ -n "$g" ] || { echo "no $1 layer" >&2; return 1; }
  echo "$1 $g -> $OUT/$2"
  grim -g "$g" -s "$SCALE" "$OUT/$2"
}

run() { # <scheme>
  REELBRIEF_FORCE_SCHEME=$1 "$BIN" >/dev/null 2>"$OUT/stderr-$1.txt" &
  sleep 1
  "$BIN" --panel >/dev/null; sleep 1.2; shoot reelbrief-panel "panel-idle-$1.png"
  "$BIN" --panel >/dev/null; sleep 0.3
  "$BIN" --toggle >/dev/null; sleep 0.6
  "$BIN" --panel >/dev/null; sleep 1.2; shoot reelbrief-panel "panel-recording-$1.png"
  "$BIN" --panel >/dev/null; sleep 0.3
  "$BIN" --flag >/dev/null; "$BIN" --flag >/dev/null; sleep 0.1; shoot reelbrief-pill "pill-flagged-lit-$1.png"
  sleep 1.2; shoot reelbrief-pill "pill-flagged-$1.png"
  "$BIN" --quit >/dev/null; sleep 0.5
  echo "stderr ($1):"; cat "$OUT/stderr-$1.txt"
}
run dark
run light
