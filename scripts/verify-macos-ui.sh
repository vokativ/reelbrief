#!/usr/bin/env bash
set -euo pipefail

# Headless macOS UI snapshot verifier for ReelBrief.
# Renders key menu, settings, and processing pill states to PNG without touching the mouse
# or requiring Accessibility permission, then validates every PNG exists and has valid dimensions.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${1:-/tmp/reelbrief-ui-verify}"

mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR"/*.png

APP_BIN="$HOME/Applications/ReelBrief.app/Contents/MacOS/ReelBrief"
if [[ ! -x "$APP_BIN" ]]; then
    RELEASE_BIN="$REPO_ROOT/.build/release/ReelBrief"
    if [[ -x "$RELEASE_BIN" ]]; then
        APP_BIN="$RELEASE_BIN"
    else
        echo "error: ReelBrief binary not found at $APP_BIN or $RELEASE_BIN. Run ./scripts/build-app.sh first." >&2
        exit 1
    fi
fi

echo "==> Using binary: $APP_BIN"
echo "==> Output folder: $OUT_DIR"

echo "==> Pass 1: rendering desktop, multi-device, iPhone, and processing pill states..."
REELBRIEF_MENU_SNAPSHOT_DIR="$OUT_DIR" \
REELBRIEF_SNAPSHOT_SCENARIOS="all" \
REELBRIEF_SNAPSHOT_EXIT="1" \
"$APP_BIN" >/dev/null 2>&1

echo "==> Pass 2: rendering cold-install Android helper state..."
COLD_DIR="$OUT_DIR/cold"
mkdir -p "$COLD_DIR"
rm -f "$COLD_DIR"/*.png
REELBRIEF_MENU_SNAPSHOT_DIR="$COLD_DIR" \
REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS="1" \
REELBRIEF_SNAPSHOT_EXIT="1" \
"$APP_BIN" >/dev/null 2>&1
if [[ -f "$COLD_DIR/menu.png" ]]; then
    mv "$COLD_DIR/menu.png" "$OUT_DIR/menu-cold-android.png"
fi
if [[ -f "$COLD_DIR/settings-panel.png" ]]; then
    mv "$COLD_DIR/settings-panel.png" "$OUT_DIR/settings-cold-android.png"
fi
rmdir "$COLD_DIR" 2>/dev/null || true

EXPECTED=(
    "menu-desktop.png"
    "settings-desktop.png"
    "menu-multi-device.png"
    "menu-mobile-iphone.png"
    "settings-mobile-iphone.png"
    "processing-pill-step2.png"
    "processing-pill-step3.png"
    "menu-cold-android.png"
    "settings-cold-android.png"
)

FAILED=0
echo "==> Verifying generated PNGs..."
for name in "${EXPECTED[@]}"; do
    path="$OUT_DIR/$name"
    if [[ ! -f "$path" ]]; then
        echo "  MISSING: $name" >&2
        FAILED=1
        continue
    fi
    size="$(wc -c < "$path" | tr -d ' ')"
    if [[ "$size" -lt 5000 ]]; then
        echo "  TOO SMALL ($size bytes): $name" >&2
        FAILED=1
        continue
    fi
    dims="$(sips -g pixelWidth -g pixelHeight "$path" 2>/dev/null | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{print w"x"h}')"
    if [[ -z "$dims" || "$dims" == "x" ]]; then
        echo "  INVALID IMAGE: $name" >&2
        FAILED=1
        continue
    fi
    printf "  OK  %-30s  %7d bytes  %s\n" "$name" "$size" "$dims"
done

if [[ "$FAILED" -ne 0 ]]; then
    echo "UI snapshot verification FAILED." >&2
    exit 1
fi

echo "All ${#EXPECTED[@]} UI snapshots verified in $OUT_DIR."
