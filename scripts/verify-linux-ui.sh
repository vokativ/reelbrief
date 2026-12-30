#!/usr/bin/env bash
set -euo pipefail

# Headless Linux UI snapshot verifier for ReelBrief.
# Renders the 6 baseline + 8 extended v1.2.0 UI states via --screenshot-all, validates
# PNG existence/size/dimensions using python3 stdlib, and checks cold-Android isolation.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${1:-/tmp/reelbrief-linux-ui-verify}"

APP_BIN="$REPO_ROOT/cross-platform/desktop/build/reelbrief-desktop"
if [[ ! -x "$APP_BIN" ]]; then
    if command -v reelbrief-desktop >/dev/null 2>&1; then
        APP_BIN="$(command -v reelbrief-desktop)"
    else
        echo "error: reelbrief-desktop binary not found. Build cross-platform/desktop first." >&2
        exit 1
    fi
fi

EXPECTED=(
    "pill-recording.png"
    "pill-flagged.png"
    "panel-idle-light.png"
    "panel-idle-dark.png"
    "panel-recording-light.png"
    "panel-recording-dark.png"
    "pill-processing-step2.png"
    "pill-processing-step3.png"
    "panel-multi-device-dark.png"
    "panel-missing-phone-dark.png"
    "setup-dark.png"
    "settings-dark.png"
    "android-connect-dark.png"
    "review-multishot-dark.png"
)

mkdir -p "$OUT_DIR"
for name in "${EXPECTED[@]}"; do
    rm -f "$OUT_DIR/$name"
done

echo "==> Using desktop binary: $APP_BIN"
echo "==> Output folder: $OUT_DIR"
"$APP_BIN" --screenshot-all "$OUT_DIR" >/dev/null

FAILED=0
echo "==> Verifying ${#EXPECTED[@]} generated PNGs..."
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
    dims="$(python3 - "$path" <<'PY'
import struct, sys
with open(sys.argv[1], "rb") as f:
    sig = f.read(8)
    if sig != b"\x89PNG\r\n\x1a\n":
        sys.exit(1)
    ln, tag = struct.unpack(">I4s", f.read(8))
    if tag != b"IHDR" or ln < 8:
        sys.exit(1)
    w, h = struct.unpack(">II", f.read(8))
    print(f"{w}x{h}")
PY
)" || dims=""
    if [[ -z "$dims" ]]; then
        echo "  INVALID PNG: $name" >&2
        FAILED=1
        continue
    fi
    printf "  OK  %-30s  %7d bytes  %s\n" "$name" "$size" "$dims"
done

if [[ "$FAILED" -ne 0 ]]; then
    echo "UI snapshot verification FAILED." >&2
    exit 1
fi

CLI_BIN=""
for candidate in \
    "$REPO_ROOT/cross-platform/target/release/reelbrief-cli" \
    "$REPO_ROOT/cross-platform/target/debug/reelbrief-cli"; do
    if [[ -x "$candidate" ]]; then
        CLI_BIN="$candidate"
        break
    fi
done
if [[ -z "$CLI_BIN" ]] && command -v reelbrief-cli >/dev/null 2>&1; then
    CLI_BIN="$(command -v reelbrief-cli)"
fi

if [[ -n "$CLI_BIN" ]]; then
    echo "==> Verifying cold-install Android isolation via $CLI_BIN..."
    doctor_json="$(REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1 "$CLI_BIN" doctor --json)"
    python3 - "$doctor_json" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
if data.get("androidReady") is not False:
    print(f"  FAIL: expected androidReady=false with REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1, got {data.get('androidReady')}", file=sys.stderr)
    sys.exit(1)
print("  OK  REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1 -> androidReady=false")
PY
else
    echo "==> Skipping CLI cold-Android check (reelbrief-cli not built yet)."
fi

echo "All ${#EXPECTED[@]} Linux UI snapshots verified in $OUT_DIR."
