#!/usr/bin/env bash
set -euo pipefail

# Optional local interactive AppleScript smoke test for ReelBrief.
# Requires macOS Accessibility permission for your terminal/runner app (System Settings ->
# Privacy & Security -> Accessibility) and an unlocked desktop. Not suitable for headless CI.

APP_BUNDLE="$HOME/Applications/ReelBrief.app"
APP_NAME="ReelBrief"

echo "==> Checking Accessibility permission for osascript..."
if ! osascript -e 'tell application "System Events" to tell process "Finder" to get count of menu bar items of menu bar 1' >/dev/null 2>&1; then
    cat >&2 <<'EOF'
Accessibility permission is not enabled for osascript / this terminal.

This AppleScript smoke test is optional. For zero-permission automated checks, use:
  swift test
  ./scripts/verify-macos-ui.sh

To enable this interactive check, turn on your terminal app under:
  System Settings -> Privacy & Security -> Accessibility
EOF
    exit 2
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "error: $APP_BUNDLE not found. Run ./scripts/build-app.sh first." >&2
    exit 1
fi

if ! pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    echo "==> Launching $APP_BUNDLE..."
    open -a "$APP_BUNDLE"
    sleep 2
fi

echo "==> Opening menu bar popover via System Events..."
osascript <<'EOF'
tell application "System Events"
    tell process "ReelBrief"
        set frontmost to true
        set mbCount to count of menu bars
        if mbCount is 0 then
            return "SKIP: ReelBrief exposes 0 menu bars to System Events (hidden behind notch, Control Center, or accessory process). Use ./scripts/verify-macos-ui.sh instead."
        end if
        set targetBar to menu bar mbCount
        if (count of menu bar items of targetBar) is 0 then
            return "SKIP: ReelBrief menu bar item not exposed to System Events. Use ./scripts/verify-macos-ui.sh instead."
        end if
        click menu bar item 1 of targetBar
        delay 0.6
        set openCount to count of windows
        if openCount is 0 then
            error "ReelBrief popover did not open."
        end if
        key code 53 -- Escape
        delay 0.4
        set afterCount to count of windows
        return "Opened windows: " & openCount & ", after Escape: " & afterCount
    end tell
end tell
EOF

echo "AppleScript UI smoke test passed."
