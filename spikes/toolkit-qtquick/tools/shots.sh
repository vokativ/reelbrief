#!/bin/sh
# Takes the screenshots in shots/ (Hyprland only). Geometry comes from `hyprctl layers`, so only the
# app's own surfaces are captured. REELBRIEF_NO_HIDE=1: grim honours Hyprland's no_screen_share rule.
cd "$(dirname "$0")/.." || exit 1
BIN=./build/reelbrief-qtquick
export HYPRLAND_INSTANCE_SIGNATURE=${HYPRLAND_INSTANCE_SIGNATURE:-$(ls -t "$XDG_RUNTIME_DIR/hypr" | head -1)}
layer() { hyprctl layers -j | jq -r --arg ns "$1" '.. | objects | select(.namespace? == $ns) | "\(.x),\(.y) \(.w)x\(.h)"' | head -1; }
shoot() { # <namespace> <file>
  g=$(layer "$1"); [ -n "$g" ] || { echo "no $1 layer"; return 1; }
  grim -g "$g" -s 1.6 "shots/$2"
}
run() { # <scheme> <suffix>
  REELBRIEF_NO_HIDE=1 REELBRIEF_FORCE_SCHEME=$1 $BIN >/dev/null 2>&1 &
  sleep 1
  $BIN --panel >/dev/null; sleep 1.5; shoot reelbrief-panel "panel-$1.png"
  $BIN --panel >/dev/null; sleep 0.3
  $BIN --toggle >/dev/null; sleep 0.5
  $BIN --panel >/dev/null; sleep 1.5; shoot reelbrief-panel "panel-$1-recording.png"
  $BIN --panel >/dev/null; sleep 0.3
  $BIN --flag >/dev/null; $BIN --flag >/dev/null; sleep 2.5; shoot reelbrief-pill "pill-$1.png"
  $BIN --quit >/dev/null; sleep 0.5
}
run dark
run light
