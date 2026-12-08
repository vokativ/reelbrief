#!/bin/sh
# Live pictures on Hyprland: runs the real app (layer-shell surfaces, the desktop's own UI font) and crops
# only its own surfaces out of the screen with grim, using the geometry from `hyprctl layers`.
#   tools/live-shots.sh [output-dir]      default: /tmp/reelbrief-live
# Safe to run on a working desktop: nothing is recorded (fake recorder), the user's settings and a running
# ReelBrief are left alone (own config folder and socket), the shots are taken on an empty workspace (only the
# wallpaper shows around the surfaces) and the workspace that was in front comes back at the end.
# SCALE is the monitor scale (grim -s); 1.6 on the development machine.
cd "$(dirname "$0")/.." || exit 1
BIN=${BIN:-./build/reelbrief-desktop}
OUT=${1:-/tmp/reelbrief-live}
SCALE=${SCALE:-1.6}
mkdir -p "$OUT"

# The running compositor: the newest instance folder can belong to one that has exited.
if [ -z "$HYPRLAND_INSTANCE_SIGNATURE" ] || ! hyprctl version >/dev/null 2>&1; then
  for sig in $(ls -t "$XDG_RUNTIME_DIR/hypr"); do
    if HYPRLAND_INSTANCE_SIGNATURE=$sig hyprctl version >/dev/null 2>&1; then
      export HYPRLAND_INSTANCE_SIGNATURE=$sig
      break
    fi
  done
fi
hyprctl version >/dev/null 2>&1 || { echo "no running Hyprland" >&2; exit 1; }
# A sleeping display has no picture to crop (and gpu-screen-recorder lists no monitors then).
if hyprctl monitors -j | jq -e 'any(.[]; .dpmsStatus == false)' >/dev/null; then
  echo "a display is asleep (DPMS off); wake it first" >&2
  exit 1
fi

CONFIG=$(mktemp -d)
export REELBRIEF_NO_HIDE=1 REELBRIEF_REDUCED_MOTION=1 REELBRIEF_FAKE_RECORDER=1
export REELBRIEF_CONFIG_DIR="$CONFIG" REELBRIEF_SOCKET=reelbrief-live-shots

back_to=$(hyprctl activeworkspace -j | jq -r '.id')
empty=$(hyprctl workspaces -j | jq -r '[.[].id] as $used | [range(1; 100)] - $used | first')
cleanup() {
  "$BIN" --quit >/dev/null 2>&1
  hyprctl dispatch "hl.dsp.focus({ workspace = \"$back_to\" })" >/dev/null
  rm -rf "$CONFIG"
}
trap cleanup EXIT INT TERM
hyprctl dispatch "hl.dsp.focus({ workspace = \"$empty\" })" >/dev/null

layer() { hyprctl layers -j | jq -r --arg ns "$1" '.. | objects | select(.namespace? == $ns) | "\(.x),\(.y) \(.w)x\(.h)"' | head -1; }
wait_layer() { # <namespace>: up to 5 s for the surface to be mapped
  i=0
  while [ $i -lt 50 ]; do [ -n "$(layer "$1")" ] && return 0; sleep 0.1; i=$((i + 1)); done
  return 1
}
shoot() { # <namespace> <file>
  wait_layer "$1" || { echo "no $1 layer" >&2; return 1; }
  sleep 0.6 # the open animation
  g=$(layer "$1")
  echo "$1 $g -> $OUT/$2"
  grim -g "$g" -s "$SCALE" "$OUT/$2"
}
quiet() { # nothing from an earlier run over the panel (the fake recorder's Stop leaves a notice)
  command -v omarchy >/dev/null && omarchy notification dismiss ReelBrief >/dev/null 2>&1
  sleep 0.3
}

run() { # <scheme>
  quiet
  REELBRIEF_FORCE_SCHEME=$1 "$BIN" >/dev/null 2>"$OUT/stderr-$1.txt" &
  i=0; until "$BIN" --status >/dev/null 2>&1 || [ $i -ge 50 ]; do sleep 0.1; i=$((i + 1)); done
  "$BIN" --panel >/dev/null; shoot reelbrief-panel "panel-idle-$1.png"
  "$BIN" --panel >/dev/null; sleep 0.3
  "$BIN" --toggle >/dev/null; sleep 2.2
  "$BIN" --panel >/dev/null; shoot reelbrief-panel "panel-recording-$1.png"
  "$BIN" --panel >/dev/null; sleep 0.3
  "$BIN" --flag >/dev/null; "$BIN" --flag >/dev/null; sleep 0.1; grim -g "$(layer reelbrief-pill)" -s "$SCALE" "$OUT/pill-flagged-lit-$1.png"
  sleep 1.2; shoot reelbrief-pill "pill-flagged-$1.png"
  "$BIN" --quit >/dev/null; sleep 0.5
  echo "stderr ($1):"; cat "$OUT/stderr-$1.txt"
}
run dark
run light
quiet
