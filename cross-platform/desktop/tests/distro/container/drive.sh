# Helpers that drive the app inside a running compositor/X server. Sourced by compositor.sh.
# A scenario function sets (before calling drive_app): GRAB (command that writes a PNG to $1, or empty),
# EXPECT_SURFACE (layer-shell|window), and exports the display variables (WAYLAND_DISPLAY / DISPLAY, QT_QPA_PLATFORM,
# XDG_CURRENT_DESKTOP). Results go to summary.env as <PREFIX>_<KEY>=value, issues as ISSUE=<text> lines.

issue() { put ISSUE "$*"; }

# Wait until a command succeeds: wait_for <seconds> <command...>
wait_for() { local n=$(( $1 * 5 )); shift; while ! "$@" > /dev/null 2>&1; do n=$((n - 1)); [ $n -le 0 ] && return 1; sleep 0.2; done; }

# One control command; prints "rc|stdout|stderr" collapsed to one line, remembers the pieces.
cmd() {
    CMD_OUT=$(timeout 20 "$APP" "$@" 2> "$OUT/.cmd.err"); CMD_RC=$?
    CMD_ERR=$(cat "$OUT/.cmd.err")
}

# expect <label> <expected rc> <stdout regex> <args...>
expect() {
    local label=$1 rc=$2 re=$3; shift 3
    cmd "$@"
    if [ "$CMD_RC" -ne "$rc" ] || ! [[ $CMD_OUT =~ $re ]]; then
        issue "$label: '$*' gave rc=$CMD_RC out='$CMD_OUT' err='$CMD_ERR' (expected rc=$rc, /$re/)"
        CMDS_OK=0
    fi
}

# Globals a Wayland compositor offers: is the layer-shell protocol among them?
wayland_globals() {
    command -v wayland-info > /dev/null || { put "$1_GLOBALS" "wayland-info missing"; return; }
    timeout 20 wayland-info > "$OUT/wayland-globals-$1.txt" 2>&1
    if grep -q zwlr_layer_shell_v1 "$OUT/wayland-globals-$1.txt"; then put "$1_LAYER_SHELL_GLOBAL" yes; else put "$1_LAYER_SHELL_GLOBAL" no; fi
    # the interfaces that decide placement and capture behaviour
    local list
    list=$(grep -o "interface: '[a-z_0-9]*'" "$OUT/wayland-globals-$1.txt" \
        | sed "s/interface: '//; s/'//" \
        | grep -E '^(zwlr_layer_shell_v1|xdg_wm_base|org_kde_plasma_shell|zwlr_screencopy_manager_v1|ext_image_copy_capture_manager_v1|zxdg_decoration_manager_v1|ext_session_lock_manager_v1|zwlr_foreign_toplevel_manager_v1|org_kde_kwin_[a-z_]*|zkde_screencast_unstable_v1|gtk_shell1|xdg_toplevel_icon_manager_v1)$' \
        | sort -u | tr '\n' ' ')
    put "$1_GLOBALS" "$list"
}

# Grab the screen to $OUT/shots/<name>.png when the environment allows it.
grab() {
    [ -n "${GRAB:-}" ] || return 0
    mkdir -p "$OUT/shots"
    if [ -n "${PRE_GRAB:-}" ]; then eval "$PRE_GRAB" > /dev/null 2>&1; sleep 1.5; fi
    local f="$OUT/shots/$1.png"
    if timeout 60 bash -c "$GRAB \"\$0\"" "$f" > "$OUT/.grab.log" 2>&1 && [ -s "$f" ]; then
        GRABBED=$((${GRABBED:-0} + 1))
    else
        rm -f "$f"
        GRAB_ERR=$(tr '\n' ' ' < "$OUT/.grab.log" | cut -c1-200)
    fi
}

# drive_app <prefix> [tray-mode]: start the app, run every command, stop it. tray-mode: none (default; whatever host the
# session has) or mock (a StatusNotifierWatcher stand-in is started first).
drive_app() {
    local p=$1 tray=${2:-none} err="$OUT/app-$1.stderr" watcher_pid=""
    CMDS_OK=1; GRABBED=0; GRAB_ERR=""
    rm -f "$err" "$OUT/tray-$p.log"
    if [ "$tray" = mock ]; then
        python3 /container/tray-watcher.py "$OUT/tray-$p.log" > "$OUT/tray-$p.out" 2>&1 &
        watcher_pid=$!
        wait_for 10 grep -q 'watcher up' "$OUT/tray-$p.log" || issue "$p: mock tray watcher did not start: $(head -3 "$OUT/tray-$p.out" | tr '\n' ' ')"
    fi
    REELBRIEF_NO_HIDE=1 REELBRIEF_FAKE_RECORDER=1 "$APP" 2> "$err" > "$OUT/app-$p.stdout" &
    local pid=$!
    if ! wait_for 20 "$APP" --status; then
        put "${p}_START" "FAIL (no control socket after 20 s: $(head -c 300 "$err" | tr '\n' ' '))"
        issue "$p: the app did not start"
        kill "$pid" 2> /dev/null; [ -n "$watcher_pid" ] && kill "$watcher_pid" 2> /dev/null
        return 1
    fi
    put "${p}_START" ok

    expect "$p idle status" 0 '^ok idle$' --status
    expect "$p toggle" 0 '^ok recording$' --toggle
    # the pill is created on the first toggle; the stderr contract says one line appears
    wait_for 10 grep -q '^pill-surface:' "$err"
    expect "$p flag" 0 '^ok flags=1$' --flag
    expect "$p status" 0 '^ok recording [0-9:]+ flags=1$' --status
    sleep 1.5
    grab "$p-pill"
    expect "$p panel open" 0 '^ok$' --panel
    sleep 1.5
    grab "$p-pill-panel"
    # X11: how the window manager sees the app's windows (type/state decide taskbar entries and stacking)
    if [ -n "${DISPLAY:-}" ] && command -v xdotool > /dev/null; then
        local w info=""
        for w in $(xdotool search --pid "$pid" 2> /dev/null); do
            info+="$(xprop -id "$w" _NET_WM_NAME _NET_WM_WINDOW_TYPE _NET_WM_STATE 2> /dev/null | grep -v 'not found' | tr '\n' ' ' | tr -s ' ') ; "
        done
        put "${p}_X11_WINDOWS" "$info"
    fi
    expect "$p copy" 0 '^ok$' --copy
    expect "$p toggle off" 0 '^ok stopped$' --toggle
    expect "$p panel close" 0 '^ok$' --panel
    if ! kill -0 "$pid" 2> /dev/null; then issue "$p: the app died during the command run"; fi

    # the app's stderr contract
    local surface extra
    surface=$(sed -n 's/^pill-surface: //p' "$err" | head -1)
    extra=$(grep -v '^pill-surface: ' "$err" | head -5 | cut -c1-200 | tr '\n' '|')
    put "${p}_SURFACE" "${surface:-none}"
    put "${p}_STDERR_EXTRA" "${extra}"
    if [ "$(grep -c '^pill-surface:' "$err")" -ne 1 ]; then issue "$p: expected exactly one pill-surface line, got $(grep -c '^pill-surface:' "$err")"; fi
    if [ -n "${EXPECT_SURFACE:-}" ] && [ "$surface" != "$EXPECT_SURFACE" ]; then
        issue "$p: pill-surface is '${surface:-none}', expected '$EXPECT_SURFACE'"
    fi
    if [ -n "$extra" ]; then issue "$p: unexpected stderr (contract says only the pill-surface line): $extra"; fi

    expect "$p quit" 0 '^ok$' --quit
    local t=50; while kill -0 "$pid" 2> /dev/null && [ $t -gt 0 ]; do sleep 0.2; t=$((t - 1)); done
    if kill -0 "$pid" 2> /dev/null; then
        issue "$p: still running 10 s after --quit"; kill -9 "$pid" 2> /dev/null; QUIT_RC=hang
    else
        wait "$pid"; QUIT_RC=$?
    fi
    [ "$QUIT_RC" = 0 ] || issue "$p: exit code $QUIT_RC after --quit"
    # no instance any more: exit 2 and the documented message
    cmd --status
    if [ "$CMD_RC" -ne 2 ] || [ "$CMD_ERR" != "reelbrief-desktop is not running" ]; then
        issue "$p: after quit '--status' gave rc=$CMD_RC err='$CMD_ERR' (expected 2 + 'reelbrief-desktop is not running')"
        CMDS_OK=0
    fi
    put "${p}_COMMANDS" "$([ "$CMDS_OK" = 1 ] && echo pass || echo FAIL)"
    put "${p}_QUIT_RC" "$QUIT_RC"
    put "${p}_SHOTS" "$GRABBED${GRAB_ERR:+ (grab error: $GRAB_ERR)}"

    if [ "$tray" = mock ]; then
        sleep 0.5
        put "${p}_TRAY" "$(tr '\n' '|' < "$OUT/tray-$p.log" | cut -c1-600)"
        grep -q '^registered' "$OUT/tray-$p.log" || issue "$p: the app never registered a StatusNotifierItem with the watcher"
        kill "$watcher_pid" 2> /dev/null
    fi
}
