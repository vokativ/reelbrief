#!/usr/bin/env bash
set -euo pipefail

# Live 5-round macOS DMG install/uninstall E2E verification for ReelBrief.
#
# Tests:
#   Round 1: Fresh install from DMG -> Setup opens -> click "Done — Ready to Record" ->
#            verify Setup closes cleanly (no loop!) and main UI opens -> close menu.
#   Round 2: Already onboarded -> quit -> cold relaunch -> verify NO Setup window & main UI opens ->
#            close -> trigger reopen (open -a) -> verify main UI reopens without Setup.
#   Round 3: Second full uninstall & reinstall -> Setup opens -> close via red close button (X) ->
#            verify stays closed (no loop!) -> reopen Setup -> quit while in Setup -> verify zero
#            respawn loop and wasInSetupBeforeQuit == 0.
#   Round 4: Fresh install -> Setup -> Done -> dismiss one-time menu bar hint -> open & close
#            Settings side panel alongside standalone menu -> open "Setup & Guide…" -> close (X)
#            with no loop -> reopen main UI directly.
#   Round 5: Upgrade-in-place reinstall (preserving prefs) -> verify prefs & no Setup loop ->
#            launch --design-preview on a multi-shot brief -> verify Review window opens & quits cleanly.
#
# Never runs tccutil (never modifies your macOS TCC permissions) and backs up + restores
# com.reelbrief.app UserDefaults automatically.
#
# Usage:
#   ./scripts/e2e-install-test-macos.sh <path-to-dmg> [screenshot-output-dir] [preview-session-dir]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DMG_PATH="${1:-}"
OUT_DIR="${2:-/tmp/reelbrief-e2e-rounds}"
DEFAULT_PREVIEW_DIR="$REPO_ROOT/feedback/2026-12-30_08-37-40"
if [[ "$#" -ge 3 ]]; then
    PREVIEW_SESSION_DIR="$3"
elif [[ -d "$DEFAULT_PREVIEW_DIR" ]]; then
    PREVIEW_SESSION_DIR="$DEFAULT_PREVIEW_DIR"
else
    PREVIEW_SESSION_DIR=""
fi
APP_DEST="/Applications/ReelBrief.app"
DEV_COPY="$HOME/Applications/ReelBrief.app"
MNT_DIR="/tmp/rb-e2e-mnt-$$"
PREFS_BACKUP="$(mktemp /tmp/reelbrief-prefs-backup-XXXXXX.plist)"
HAD_PREFS=0
CAN_SCREENSHOT=1

if [[ -z "$DMG_PATH" || ! -f "$DMG_PATH" ]]; then
    echo "error: provide a valid DMG path: $0 <path-to-dmg> [output-dir]" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR"/*.png

cleanup() {
    if mount | grep -q "on $MNT_DIR "; then
        hdiutil detach "$MNT_DIR" -quiet || hdiutil detach "$MNT_DIR" -force -quiet || true
    fi
    rmdir "$MNT_DIR" 2>/dev/null || true

    if [[ "$HAD_PREFS" -eq 1 && -s "$PREFS_BACKUP" ]]; then
        defaults import com.reelbrief.app "$PREFS_BACKUP" >/dev/null 2>&1 || true
        defaults write com.reelbrief.app wasInSetupBeforeQuit -bool false >/dev/null 2>&1 || true
        echo "==> Restored original com.reelbrief.app preferences."
    fi
    rm -f "$PREFS_BACKUP"
}
trap cleanup EXIT

if defaults export com.reelbrief.app "$PREFS_BACKUP" >/dev/null 2>&1 && [[ -s "$PREFS_BACKUP" ]]; then
    HAD_PREFS=1
    echo "==> Backed up existing com.reelbrief.app preferences."
fi

# Verify System Events Accessibility is available for live clicking.
if ! osascript -e 'tell application "System Events" to tell process "Finder" to get count of menu bar items of menu bar 1' >/dev/null 2>&1; then
    echo "error: Accessibility permission is required for osascript / System Events to drive ReelBrief windows." >&2
    echo "       Turn on your terminal app under System Settings -> Privacy & Security -> Accessibility." >&2
    exit 2
fi

quit_reelbrief() {
    osascript -e 'tell application "ReelBrief" to quit' >/dev/null 2>&1 || true
    sleep 1.2
    pkill -x ReelBrief 2>/dev/null || true
    sleep 0.4
}

uninstall_reelbrief() {
    quit_reelbrief
    rm -rf "$APP_DEST" "$DEV_COPY"
    defaults delete com.reelbrief.app >/dev/null 2>&1 || true
}

install_from_dmg() {
    mkdir -p "$MNT_DIR"
    hdiutil attach -nobrowse -readonly -mountpoint "$MNT_DIR" "$DMG_PATH" -quiet
    cp -R "$MNT_DIR/ReelBrief.app" "$APP_DEST"
    hdiutil detach "$MNT_DIR" -quiet
    rmdir "$MNT_DIR" 2>/dev/null || true
}

capture() {
    local name="$1"
    if [[ "$CAN_SCREENSHOT" -eq 0 ]]; then
        return 0
    fi
    local path="$OUT_DIR/$name"
    if screencapture -x "$path" 2>/dev/null && [[ -s "$path" ]]; then
        echo "    [shot] $name ($(wc -c < "$path" | tr -d ' ') bytes)"
    else
        echo "    [shot] screencapture unavailable or denied; skipping remaining screenshots"
        CAN_SCREENSHOT=0
        rm -f "$path"
    fi
}

window_info() {
    osascript <<'EOF'
tell application "System Events"
    if not (exists process "ReelBrief") then return "PROCESS_NOT_RUNNING"
    tell process "ReelBrief"
        set ws to name of every window
        set wc to count of windows
        set mb to count of menu bars
        set joined to ""
        repeat with i from 1 to count of ws
            if i > 1 then set joined to joined & " | "
            set joined to joined & (item i of ws)
        end repeat
        return "count=" & wc & " menuBars=" & mb & " names=[" & joined & "]"
    end tell
end tell
EOF
}

click_done_button() {
    osascript <<'EOF'
tell application "System Events"
    tell process "ReelBrief"
        set frontmost to true
        delay 0.3
        set w to window "ReelBrief — Setup & How to Use"
        try
            set elems to entire contents of w
            repeat with el in elems
                try
                    if (class of el as string) is "button" then
                        set tt to ""
                        set nm to ""
                        set ds to ""
                        try
                            set tt to (title of el) as string
                        end try
                        try
                            set nm to (name of el) as string
                        end try
                        try
                            set ds to (description of el) as string
                        end try
                        if tt is "Done — Ready to Record" or nm is "Done — Ready to Record" or ds is "Done — Ready to Record" then
                            click el
                            return "Done — Ready to Record"
                        end if
                        if tt is "I'll Finish Later" or nm is "I'll Finish Later" or ds is "I'll Finish Later" then
                            click el
                            return "I'll Finish Later"
                        end if
                    end if
                end try
            end repeat
        end try
        key code 36 -- Return (defaultAction)
        return "Return"
    end tell
end tell
EOF
}

click_close_button() {
    local win_name="$1"
    osascript <<EOF
tell application "System Events"
    tell process "ReelBrief"
        set frontmost to true
        delay 0.2
        if exists window "$win_name" then
            set w to window "$win_name"
            click (first button of w whose subrole is "AXCloseButton")
            return "closed $win_name"
        else
            key code 53 -- Escape
            return "pressed Escape"
        end if
    end tell
end tell
EOF
}

click_reelbrief_button() {
    local label="$1"
    osascript - "$label" <<'EOF'
on run argv
    set targetLabel to item 1 of argv
    tell application "System Events"
        tell process "ReelBrief"
            set frontmost to true
            delay 0.25
            if not (exists window "ReelBrief") then
                error "Window 'ReelBrief' not found"
            end if
            set w to window "ReelBrief"
            set elems to entire contents of w
            repeat with el in elems
                try
                    set elClass to class of el as string
                    if elClass is "button" or elClass is "UI element" then
                        set tt to ""
                        set nm to ""
                        set ds to ""
                        set hp to ""
                        try
                            set tt to (title of el) as string
                        end try
                        try
                            set nm to (name of el) as string
                        end try
                        try
                            set ds to (description of el) as string
                        end try
                        try
                            set hp to (help of el) as string
                        end try
                        if tt is targetLabel or nm is targetLabel or ds is targetLabel or hp is targetLabel then
                            click el
                            return "clicked:" & tt & "|" & nm & "|" & ds & "|" & hp
                        end if
                    end if
                end try
            end repeat
            repeat with el in elems
                try
                    set elClass to class of el as string
                    if elClass is "button" or elClass is "UI element" then
                        set tt to ""
                        set nm to ""
                        set ds to ""
                        set hp to ""
                        try
                            set tt to (title of el) as string
                        end try
                        try
                            set nm to (name of el) as string
                        end try
                        try
                            set ds to (description of el) as string
                        end try
                        try
                            set hp to (help of el) as string
                        end try
                        if tt contains targetLabel or nm contains targetLabel or ds contains targetLabel or hp contains targetLabel then
                            click el
                            return "clicked-partial:" & tt & "|" & nm & "|" & ds & "|" & hp
                        end if
                    end if
                end try
            end repeat
            error "Button matching '" & targetLabel & "' not found in window 'ReelBrief'"
        end tell
    end tell
end run
EOF
}

click_setup_and_guide_button() {
    osascript <<'EOF'
tell application "System Events"
    tell process "ReelBrief"
        set frontmost to true
        delay 0.25
        if not (exists window "ReelBrief") then
            error "Window 'ReelBrief' not found"
        end if
        set w to window "ReelBrief"
        set elems to entire contents of w
        set seenPrivacy to false
        repeat with el in elems
            try
                set elClass to class of el as string
                if elClass is "static text" then
                    set vl to ""
                    try
                        set vl to (value of el) as string
                    end try
                    if vl contains "RECORDED & PROCESSED ON THIS MAC" then
                        set seenPrivacy to true
                    end if
                else if seenPrivacy and elClass is "button" then
                    click el
                    return "clicked Setup & Guide row"
                end if
            end try
        end repeat
        error "Setup & Guide button not found after privacy footer"
    end tell
end tell
EOF
}

close_settings_panel() {
    osascript <<'EOF'
tell application "System Events"
    tell process "ReelBrief"
        set frontmost to true
        delay 0.2
        repeat with w in windows
            try
                set elems to entire contents of w
                repeat with el in elems
                    try
                        set elClass to class of el as string
                        if elClass is "button" then
                            set tt to ""
                            set nm to ""
                            set ds to ""
                            try
                                set tt to (title of el) as string
                            end try
                            try
                                set nm to (name of el) as string
                            end try
                            try
                                set ds to (description of el) as string
                            end try
                            if tt is "Close settings" or nm is "Close settings" or ds is "Close settings" then
                                click el
                                return "clicked Close settings"
                            end if
                        end if
                    end try
                end repeat
            end try
        end repeat
        key code 53 -- Escape
        return "pressed Escape"
    end tell
end tell
EOF
}

window_count() {
    osascript <<'EOF'
tell application "System Events"
    if not (exists process "ReelBrief") then return "0"
    tell process "ReelBrief"
        return (count of windows) as string
    end tell
end tell
EOF
}

assert_contains() {
    local haystack="$1" needle="$2" label="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        echo "  FAIL: $label (expected '$needle' in '$haystack')" >&2
        exit 1
    fi
    echo "  PASS: $label"
}

assert_not_contains() {
    local haystack="$1" needle="$2" label="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        echo "  FAIL: $label (unexpected '$needle' in '$haystack')" >&2
        exit 1
    fi
    echo "  PASS: $label"
}

SETUP_TITLE="ReelBrief — Setup & How to Use"

echo ""
echo "================================================================"
echo "ROUND 1: Fresh install -> Setup -> Done -> Menu (no loop)"
echo "================================================================"
uninstall_reelbrief
install_from_dmg
open -a "$APP_DEST"
sleep 2.2
info="$(window_info)"
echo "  after launch: $info"
capture "r1_01_setup.png"
assert_contains "$info" "$SETUP_TITLE" "Setup window opened on fresh install"

action="$(click_done_button)"
echo "  action: $action"
sleep 1.8
info="$(window_info)"
echo "  after $action: $info"
capture "r1_02_after_done.png"
assert_not_contains "$info" "$SETUP_TITLE" "Setup did NOT reopen after $action"
HAS_ONBOARDED="$(defaults read com.reelbrief.app hasCompletedOnboarding 2>/dev/null || echo "0")"
if [[ "$HAS_ONBOARDED" != "1" ]]; then
    echo "  FAIL: hasCompletedOnboarding expected 1, got '$HAS_ONBOARDED'" >&2
    exit 1
fi
echo "  PASS: hasCompletedOnboarding=1"

SCREEN_GRANTED_IN_ROUND1=0
if [[ "$info" == *"names=[ReelBrief]"* || "$action" == "Done — Ready to Record" ]]; then
    SCREEN_GRANTED_IN_ROUND1=1
    assert_not_contains "$info" "count=0" "Main ReelBrief UI opened after Done"
    close_action="$(click_close_button "ReelBrief")"
    echo "  close menu: $close_action"
    sleep 1.0
    info="$(window_info)"
    echo "  after closing menu: $info"
    capture "r1_03_closed.png"
    assert_not_contains "$info" "$SETUP_TITLE" "Setup stayed closed after closing menu"
else
    assert_contains "$info" "count=0" "Setup closed cleanly without looping (Screen Recording not yet granted for /Applications/ReelBrief.app)"
fi

echo ""
echo "================================================================"
echo "ROUND 2: Cold relaunch & Reopen"
echo "================================================================"
quit_reelbrief
if pgrep -x ReelBrief >/dev/null 2>&1; then
    echo "  FAIL: ReelBrief still running after quit" >&2
    exit 1
fi
echo "  PASS: ReelBrief quit cleanly"

open -a "$APP_DEST"
sleep 2.0
info="$(window_info)"
echo "  after cold relaunch: $info"
capture "r2_01_relaunch.png"
if [[ "$SCREEN_GRANTED_IN_ROUND1" -eq 1 ]]; then
    assert_not_contains "$info" "$SETUP_TITLE" "Setup did NOT open on onboarded relaunch"
    assert_not_contains "$info" "count=0" "Main ReelBrief UI opened on onboarded relaunch"

    click_close_button "ReelBrief" >/dev/null
    sleep 0.9
    info_closed="$(window_info)"
    echo "  after closing menu: $info_closed"
    assert_contains "$info_closed" "count=0" "Menu closed cleanly before reopen test"

    open -a "$APP_DEST"
    sleep 1.5
    info="$(window_info)"
    echo "  after reopen (open -a): $info"
    capture "r2_02_reopen.png"
    assert_not_contains "$info" "$SETUP_TITLE" "Setup did NOT open on reopen"
    assert_not_contains "$info" "count=0" "Main ReelBrief UI reopened"
else
    assert_contains "$info" "$SETUP_TITLE" "Setup opened on relaunch while Screen Recording is still needed"
    close_action="$(click_close_button "$SETUP_TITLE")"
    sleep 1.2
    info_closed="$(window_info)"
    echo "  after closing Setup ($close_action): $info_closed"
    assert_contains "$info_closed" "count=0" "Setup stayed closed without looping"

    open -a "$APP_DEST"
    sleep 1.5
    info="$(window_info)"
    echo "  after reopen (open -a): $info"
    assert_contains "$info" "$SETUP_TITLE" "Reopen showed Setup while Screen Recording is still needed"
fi

echo ""
echo "================================================================"
echo "ROUND 3: Fresh reinstall -> Close Setup (X) -> Quit in Setup"
echo "================================================================"
uninstall_reelbrief
install_from_dmg
open -a "$APP_DEST"
sleep 2.2
info="$(window_info)"
echo "  after reinstall launch: $info"
capture "r3_01_fresh_setup.png"
assert_contains "$info" "$SETUP_TITLE" "Setup window opened after second fresh install"

close_action="$(click_close_button "$SETUP_TITLE")"
echo "  action: $close_action"
sleep 1.8
info="$(window_info)"
echo "  after red close (X): $info"
capture "r3_02_after_close_x.png"
assert_not_contains "$info" "$SETUP_TITLE" "Setup did NOT loop back after closing with X"
assert_contains "$info" "count=0" "Zero windows remain after dismissing Setup"

open -a "$APP_DEST"
sleep 1.8
info="$(window_info)"
echo "  after reopening Setup: $info"
assert_contains "$info" "$SETUP_TITLE" "Setup reopened via open -a while incomplete"

quit_reelbrief
sleep 2.2
if pgrep -x ReelBrief >/dev/null 2>&1; then
    echo "  FAIL: ReelBrief respawned after quitting while in Setup!" >&2
    exit 1
fi
echo "  PASS: Zero respawn after quitting while in Setup"

was_flag="$(defaults read com.reelbrief.app wasInSetupBeforeQuit 2>/dev/null || echo "0")"
echo "  wasInSetupBeforeQuit=$was_flag"
if [[ "$SCREEN_GRANTED_IN_ROUND1" -eq 1 && "$was_flag" != "0" ]]; then
    echo "  FAIL: wasInSetupBeforeQuit stuck at '$was_flag' while Screen Recording is granted" >&2
    exit 1
fi
echo "  PASS: wasInSetupBeforeQuit matches Screen Recording state ($was_flag)"

echo ""
echo "================================================================"
echo "ROUND 4: Settings side panel, menu bar hint, Setup & Guide loop check"
echo "================================================================"
uninstall_reelbrief
install_from_dmg
open -a "$APP_DEST"
sleep 2.2
info="$(window_info)"
echo "  after fresh launch: $info"
assert_contains "$info" "$SETUP_TITLE" "Setup window opened in Round 4"

action="$(click_done_button)"
echo "  action: $action"
sleep 1.8
info="$(window_info)"
echo "  after $action: $info"
assert_not_contains "$info" "$SETUP_TITLE" "Setup did NOT loop after $action in Round 4"

if [[ "$SCREEN_GRANTED_IN_ROUND1" -eq 1 ]]; then
    assert_contains "$info" "names=[ReelBrief]" "Standalone ReelBrief window opened in Round 4"

    hint_before="$(defaults read com.reelbrief.app hasDismissedMenuBarHint 2>/dev/null || echo "0")"
    if [[ "$hint_before" == "1" ]]; then
        echo "  FAIL: hasDismissedMenuBarHint expected not 1 before dismissal, got '$hint_before'" >&2
        exit 1
    fi
    echo "  PASS: hasDismissedMenuBarHint is not 1 before dismissal ($hint_before)"

    dismiss_action="$(click_reelbrief_button "Hides this menu bar tip")"
    echo "  dismiss tip: $dismiss_action"
    sleep 0.8
    hint_after="$(defaults read com.reelbrief.app hasDismissedMenuBarHint 2>/dev/null || echo "0")"
    if [[ "$hint_after" != "1" ]]; then
        echo "  FAIL: hasDismissedMenuBarHint expected 1 after dismissing tip, got '$hint_after'" >&2
        exit 1
    fi
    echo "  PASS: hasDismissedMenuBarHint=1 after dismissing tip"
    capture "r4_01_hint_dismissed.png"

    more_action="$(click_reelbrief_button "Opens settings beside this window")"
    echo "  open settings: $more_action"
    sleep 1.0
    info_panel="$(window_info)"
    wc_panel="$(window_count)"
    echo "  with settings panel: $info_panel"
    capture "r4_02_settings_open.png"
    if [[ "$wc_panel" -lt 2 ]]; then
        echo "  FAIL: expected >= 2 windows when Settings side panel is open, got $wc_panel ($info_panel)" >&2
        exit 1
    fi
    echo "  PASS: Settings side panel opened alongside standalone menu (count=$wc_panel)"

    close_panel_action="$(close_settings_panel)"
    echo "  close settings: $close_panel_action"
    sleep 0.8
    info_after_panel="$(window_info)"
    wc_after_panel="$(window_count)"
    echo "  after closing settings: $info_after_panel"
    assert_not_contains "$info_after_panel" "$SETUP_TITLE" "Setup did NOT open after closing settings panel"
    if [[ "$wc_after_panel" -ne 1 ]]; then
        echo "  FAIL: expected 1 window after closing settings panel, got $wc_after_panel ($info_after_panel)" >&2
        exit 1
    fi
    assert_contains "$info_after_panel" "names=[ReelBrief]" "Only standalone ReelBrief window remains"

    setup_action="$(click_setup_and_guide_button)"
    echo "  open Setup & Guide: $setup_action"
    sleep 1.5
    info_setup="$(window_info)"
    echo "  after Setup & Guide: $info_setup"
    capture "r4_03_setup_reopened.png"
    assert_contains "$info_setup" "$SETUP_TITLE" "Setup & Guide window opened"
    assert_not_contains "$info_setup" "names=[ReelBrief]" "Standalone ReelBrief window closed when Setup opened"

    close_setup_action="$(click_close_button "$SETUP_TITLE")"
    echo "  close Setup & Guide: $close_setup_action"
    sleep 1.5
    info_closed="$(window_info)"
    echo "  after closing Setup & Guide (X): $info_closed"
    assert_not_contains "$info_closed" "$SETUP_TITLE" "Setup & Guide did NOT loop back after closing with X"
    assert_contains "$info_closed" "count=0" "Zero windows remain after closing Setup & Guide"

    open -a "$APP_DEST"
    sleep 1.5
    info_reopen="$(window_info)"
    echo "  after reopen (open -a): $info_reopen"
    assert_not_contains "$info_reopen" "$SETUP_TITLE" "Setup did NOT open on reopen after closing Setup & Guide"
    assert_contains "$info_reopen" "names=[ReelBrief]" "Main ReelBrief UI reopened directly"
else
    echo "  NOTE: Screen Recording TCC is not granted for this signing identity yet; verifying closed Setup stays closed without loop."
    assert_contains "$info" "count=0" "Setup stayed closed without looping in Round 4"
fi

echo ""
echo "================================================================"
echo "ROUND 5: Upgrade-in-place (preserve prefs) + Review window check"
echo "================================================================"
quit_reelbrief
if pgrep -x ReelBrief >/dev/null 2>&1; then
    echo "  FAIL: ReelBrief still running before upgrade-in-place" >&2
    exit 1
fi
echo "  PASS: ReelBrief quit cleanly before upgrade-in-place"

# Upgrade in place: replace the app bundle WITHOUT wiping com.reelbrief.app defaults
defaults write com.reelbrief.app hasCompletedOnboarding -bool true
rm -rf "$APP_DEST" "$DEV_COPY"
install_from_dmg
open -a "$APP_DEST"
sleep 2.0
info_upgrade="$(window_info)"
echo "  after upgrade-in-place launch: $info_upgrade"
capture "r5_01_after_upgrade.png"
if [[ "$SCREEN_GRANTED_IN_ROUND1" -eq 1 ]]; then
    assert_not_contains "$info_upgrade" "$SETUP_TITLE" "Setup did NOT open after upgrade-in-place"
    assert_contains "$info_upgrade" "names=[ReelBrief]" "Standalone ReelBrief window opened after upgrade-in-place"
    hint_persisted="$(defaults read com.reelbrief.app hasDismissedMenuBarHint 2>/dev/null || echo "0")"
    if [[ "$hint_persisted" != "1" ]]; then
        echo "  FAIL: hasDismissedMenuBarHint expected to remain 1 across upgrade, got '$hint_persisted'" >&2
        exit 1
    fi
    echo "  PASS: hasDismissedMenuBarHint=1 preserved across upgrade-in-place"
else
    assert_contains "$info_upgrade" "$SETUP_TITLE" "Setup opened after upgrade while Screen Recording TCC is not yet granted"
fi

quit_reelbrief
if pgrep -x ReelBrief >/dev/null 2>&1; then
    echo "  FAIL: ReelBrief still running before Review window preview" >&2
    exit 1
fi

if [[ -n "$PREVIEW_SESSION_DIR" && -f "$PREVIEW_SESSION_DIR/session.json" ]]; then
    echo "  Launching --design-preview with: $PREVIEW_SESSION_DIR"
    "$APP_DEST/Contents/MacOS/ReelBrief" --design-preview "$PREVIEW_SESSION_DIR" >/dev/null 2>&1 &
    PREVIEW_PID=$!
    sleep 2.5
    info_review="$(window_info)"
    echo "  after --design-preview launch: $info_review"
    capture "r5_02_review_preview.png"
    assert_contains "$info_review" "ReelBrief — Check Your Notes" "Multi-shot Review window opened in --design-preview"

    quit_reelbrief
    sleep 1.0
    wait "$PREVIEW_PID" 2>/dev/null || true
    if pgrep -x ReelBrief >/dev/null 2>&1; then
        echo "  FAIL: ReelBrief still running after quitting Review preview" >&2
        exit 1
    fi
    echo "  PASS: Review preview quit cleanly with 0 stray processes"
else
    echo "  NOTE: Skipping --design-preview Review check (no session.json found at '${PREVIEW_SESSION_DIR:-<none>}')."
fi

echo ""
echo "ALL 5 LIVE E2E INSTALL/UNINSTALL ROUNDS PASSED."
