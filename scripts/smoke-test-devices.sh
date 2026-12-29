#!/usr/bin/env bash
set -euo pipefail

# Read-only hardware & tool readiness check for macOS phone recording.
# Does not record, modify settings, or hardcode any personal device IDs.

BUNDLED_ANDROID_DIR="$HOME/Library/Application Support/ReelBrief/tools/android"

find_tool() {
    local name="$1"
    if command -v "$name" >/dev/null 2>&1; then
        command -v "$name"
        return 0
    fi
    for candidate in \
        "$HOME/Library/Android/sdk/platform-tools/$name" \
        "/opt/homebrew/bin/$name" \
        "/usr/local/bin/$name" \
        "$BUNDLED_ANDROID_DIR/$name"; do
        if [[ -x "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

echo "==> Tool availability"
for tool in adb scrcpy idevice_id idevicesyslog; do
    if path="$(find_tool "$tool")"; then
        printf "  FOUND    %-16s %s\n" "$tool" "$path"
    else
        printf "  MISSING  %-16s (optional for some devices)\n" "$tool"
    fi
done

echo ""
echo "==> Android devices (via adb)"
if adb_bin="$(find_tool adb)"; then
    "$adb_bin" devices -l 2>&1 | sed 's/^/  /'
else
    echo "  adb not found — click \"Need to record an Android phone?\" inside ReelBrief to download the helper."
fi

echo ""
echo "==> iPhone USB devices"
if idevice_bin="$(find_tool idevice_id)"; then
    ids="$("$idevice_bin" -l 2>/dev/null || true)"
    if [[ -n "$ids" ]]; then
        count="$(printf '%s\n' "$ids" | wc -l | tr -d ' ')"
        echo "  idevice_id reports $count connected iOS device(s) (optional logs available if idevicesyslog is installed)."
    else
        echo "  No USB iOS device reported by idevice_id."
    fi
fi

usb_iphones="$(system_profiler SPUSBDataType 2>/dev/null | grep -c "iPhone" || true)"
echo "  USB bus entries matching iPhone: $usb_iphones"
echo ""
echo "Note: Physical iPhone recording requires a USB cable (wireless iPhone recording is not supported)."
