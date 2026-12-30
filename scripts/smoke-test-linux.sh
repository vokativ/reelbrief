#!/usr/bin/env bash
set -euo pipefail

# Read-only hardware, tool, portal, and wireless-Android readiness check for Linux.
# Does NOT record, modify settings, wake displays, run adb kill-server, or run adb disconnect.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "==> Session environment"
echo "  XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-<unset>}"
echo "  XDG_CURRENT_DESKTOP=${XDG_CURRENT_DESKTOP:-<unset>}"

echo ""
echo "==> Tool availability"
for tool in gpu-screen-recorder ffmpeg ffprobe whisper-cli adb scrcpy hyprctl busctl gdbus; do
    if path="$(command -v "$tool" 2>/dev/null)"; then
        printf "  FOUND    %-22s %s\n" "$tool" "$path"
    else
        printf "  MISSING  %-22s\n" "$tool"
    fi
done

echo ""
echo "==> reelbrief-cli doctor --json"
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
    echo "  CLI: $CLI_BIN"
    if doctor_json="$("$CLI_BIN" doctor --json 2>&1)"; then
        python3 - "$doctor_json" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
except Exception as e:
    print(f"  WARN: could not parse doctor --json: {e}")
    sys.exit(0)
print(f"  ready={d.get('ready')} androidReady={d.get('androidReady')} backend={d.get('backendName', d.get('backend'))}")
missing = [t["name"] for t in d.get("tools", []) if not t.get("found")]
if missing:
    print(f"  missing tools: {', '.join(missing)}")
PY
    else
        echo "  WARN: doctor --json exited non-zero"
    fi
else
    echo "  MISSING  reelbrief-cli"
fi

echo ""
echo "==> Hyprland shortcut conflicts (Ctrl+Shift+9 / Ctrl+Shift+8)"
if [[ "${XDG_CURRENT_DESKTOP:-}" == *Hyprland* ]] && command -v hyprctl >/dev/null 2>&1; then
    HYPR_SIG="${HYPRLAND_INSTANCE_SIGNATURE:-}"
    if [[ -z "$HYPR_SIG" ]] && [[ -d "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr" ]]; then
        HYPR_SIG="$(ls -t "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr" 2>/dev/null | head -n 1 || true)"
    fi
    if [[ -n "$HYPR_SIG" ]] && binds_out="$(HYPRLAND_INSTANCE_SIGNATURE="$HYPR_SIG" hyprctl binds 2>/dev/null)"; then
        python3 - "$binds_out" <<'PY'
import sys

lines = sys.argv[1].splitlines()
toggle_rb = flag_rb = False
toggle_conflict = flag_conflict = ""
in_bind = False
modmask = -1
submap = key = desc = disp = arg = ""

def flush():
    global toggle_rb, flag_rb, toggle_conflict, flag_conflict
    global in_bind, modmask, submap, key, desc, disp, arg
    if not in_bind:
        return
    if submap == "" and modmask == 5 and key in ("9", "8"):
        label = desc or f"{disp} {arg}".strip() or "another binding"
        if key == "9":
            if "com.reelbrief.app:toggle" in arg or "--toggle" in arg:
                toggle_rb = True
            elif not toggle_conflict:
                toggle_conflict = label
        else:
            if "com.reelbrief.app:flag" in arg or "--flag" in arg:
                flag_rb = True
            elif not flag_conflict:
                flag_conflict = label
    in_bind = False
    modmask = -1
    submap = key = desc = disp = arg = ""

for raw in lines:
    line = raw.strip()
    if line in ("bind", "bindd") or line.startswith(("bind ", "bindd ")):
        flush()
        in_bind = True
        continue
    if not in_bind or ":" not in line:
        continue
    k, v = line.split(":", 1)
    k, v = k.strip(), v.strip()
    if k == "modmask":
        try:
            modmask = int(v)
        except ValueError:
            modmask = -1
    elif k == "submap":
        submap = v
    elif k == "key":
        key = v
    elif k == "description":
        desc = v
    elif k == "dispatcher":
        disp = v
    elif k == "arg":
        arg = v
flush()

def report(combo, is_rb, conflict):
    if is_rb:
        print(f"  OK       {combo}: bound to ReelBrief")
    elif conflict:
        print(f"  CONFLICT {combo}: already bound to {conflict}")
    else:
        print(f"  FREE     {combo}: no conflicting Hyprland bind")

report("Ctrl+Shift+9", toggle_rb, toggle_conflict)
report("Ctrl+Shift+8", flag_rb, flag_conflict)
PY
    else
        echo "  Skipped (could not query hyprctl binds)"
    fi
else
    echo "  Skipped (not a Hyprland session or hyprctl missing)"
fi

echo ""
echo "==> XDG Desktop Portal GlobalShortcuts (read-only)"
if command -v gdbus >/dev/null 2>&1; then
    if ver="$(gdbus call --session --dest org.freedesktop.portal.Desktop \
        --object-path /org/freedesktop/portal/desktop \
        --method org.freedesktop.DBus.Properties.Get \
        org.freedesktop.portal.GlobalShortcuts version 2>/dev/null)"; then
        echo "  GlobalShortcuts version: $ver"
    else
        echo "  Unavailable or no session bus"
    fi
elif command -v busctl >/dev/null 2>&1; then
    if ver="$(busctl --user get-property org.freedesktop.portal.Desktop \
        /org/freedesktop/portal/desktop org.freedesktop.portal.GlobalShortcuts version 2>/dev/null)"; then
        echo "  GlobalShortcuts version: $ver"
    else
        echo "  Unavailable or no session bus"
    fi
else
    echo "  Neither gdbus nor busctl installed"
fi

echo ""
echo "==> AT-SPI2 Python bindings"
if [[ -x /usr/bin/python3 ]] && /usr/bin/python3 -c "import gi; gi.require_version('Atspi','2.0'); from gi.repository import Atspi" >/dev/null 2>&1; then
    echo "  AVAILABLE (/usr/bin/python3, gi.repository.Atspi 2.0)"
elif python3 -c "import gi; gi.require_version('Atspi','2.0'); from gi.repository import Atspi" >/dev/null 2>&1; then
    echo "  AVAILABLE (python3, gi.repository.Atspi 2.0)"
else
    echo "  UNAVAILABLE"
fi

echo ""
echo "==> Android devices & wireless mDNS (read-only)"
if command -v adb >/dev/null 2>&1; then
    adb devices -l 2>&1 | sed 's/^/  /'
    echo "  --- mdns services ---"
    adb mdns services 2>&1 | sed 's/^/  /' || true
else
    echo "  adb not found"
fi
