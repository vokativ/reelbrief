#!/bin/bash
# One compositor session. Args: <kind: kde|gnome|sway|x11> <variant: nohost|host>. Runs under dbus-run-session.
set -u
source /container/lib.sh
source /container/drive.sh
kind=$1 variant=$2
unset WAYLAND_DISPLAY DISPLAY
cleanup() { jobs -p | xargs -r kill 2> /dev/null; sleep 0.5; jobs -p | xargs -r kill -9 2> /dev/null; }
trap cleanup EXIT

tray_mode=none; [ "$variant" = host ] && tray_mode=mock
host_kind="none"; [ "$variant" = host ] && host_kind="mock StatusNotifierWatcher (no pixels drawn)"
wayland_wait() { wait_for 30 test -S "$XDG_RUNTIME_DIR/$1" || { issue "$variant: compositor socket $1 never appeared"; tail -20 "$OUT/compositor-$variant.log" >> "$OUT/compositor-$variant.tail"; exit 1; }; }

case $kind in
kde)
    export XDG_CURRENT_DESKTOP=KDE XDG_SESSION_DESKTOP=KDE XDG_SESSION_TYPE=wayland KDE_FULL_SESSION=true QT_QPA_PLATFORM=wayland
    # the packaged binary carries file capabilities (cap_sys_nice) that a default container may not grant: run a plain copy
    cp "$(command -v kwin_wayland)" /tmp/kwin_wayland
    /tmp/kwin_wayland --virtual --width 1920 --height 1080 --no-lockscreen --no-global-shortcuts --socket wl-rb \
        > "$OUT/compositor-$variant.log" 2>&1 &
    wayland_wait wl-rb
    export WAYLAND_DISPLAY=wl-rb
    put COMPOSITOR "kwin $(pacman -Q kwin | cut -d' ' -f2)"
    put DESKTOP "KDE Plasma (kwin_wayland --virtual, no plasmashell)"
    EXPECT_SURFACE=layer-shell
    GRAB='spectacle -b -n -f -o'
    ;;
gnome)
    export XDG_CURRENT_DESKTOP=GNOME XDG_SESSION_DESKTOP=gnome XDG_SESSION_TYPE=wayland QT_QPA_PLATFORM=wayland
    # gnome-shell talks to systemd-logind on the *system* bus at start-up and aborts without it. systemd-logind runs
    # fine on its own (no systemd as PID 1) in the container: it is only a seat-less D-Bus service there.
    mkdir -p /run/dbus; rm -f /run/dbus/pid; dbus-daemon --system --fork 2> /dev/null
    /usr/lib/systemd/systemd-logind > "$OUT/logind-$variant.log" 2>&1 &
    sleep 1
    gnome-shell --headless --wayland --no-x11 --unsafe-mode --virtual-monitor 1920x1080 > "$OUT/compositor-$variant.log" 2>&1 &
    shell_pid=$!
    sleep 6
    put COMPOSITOR "$(gnome-shell --version 2>&1 | head -1)"
    put DESKTOP "GNOME Shell (headless, virtual monitor, no extensions)"
    if ! kill -0 "$shell_pid" 2> /dev/null; then
        issue "$variant: gnome-shell exited at start-up (see compositor-$variant.log); fell back to bare mutter, which is the same xdg-shell-only compositor without the Shell UI"
        rm -f "$XDG_RUNTIME_DIR"/wayland-0 "$XDG_RUNTIME_DIR"/wayland-0.lock
        mutter --headless --wayland --no-x11 --virtual-monitor 1920x1080 > "$OUT/compositor-$variant.mutter.log" 2>&1 &
        put DESKTOP "mutter (headless, virtual monitor; gnome-shell itself would not start)"
    fi
    wayland_wait wayland-0
    export WAYLAND_DISPLAY=wayland-0
    EXPECT_SURFACE=window
    # the Shell's screenshot D-Bus API is refused to ordinary clients; --unsafe-mode (above) lifts that
    # a headless GNOME Shell starts in the Overview, which shows windows as thumbnails: leave it before every grab
    PRE_GRAB='gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell --method org.gnome.Shell.Eval "Main.overview.hide()"'
    GRAB='gdbus call --session --dest org.gnome.Shell.Screenshot --object-path /org/gnome/Shell/Screenshot --method org.gnome.Shell.Screenshot.Screenshot false false'
    ;;
sway)
    export XDG_CURRENT_DESKTOP=sway XDG_SESSION_DESKTOP=sway XDG_SESSION_TYPE=wayland QT_QPA_PLATFORM=wayland
    conf=/container/sway.conf; [ "$variant" = host ] && conf=/container/sway-bar.conf
    WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman sway --unsupported-gpu -c "$conf" \
        > "$OUT/compositor-$variant.log" 2>&1 &
    wait_for 30 bash -c 'ls "$XDG_RUNTIME_DIR"/wayland-[0-9]* 2>/dev/null | grep -qv lock'
    export WAYLAND_DISPLAY=$(cd "$XDG_RUNTIME_DIR" && ls wayland-[0-9]* | grep -v lock | head -1)
    export SWAYSOCK=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.* 2>/dev/null | head -1)
    put COMPOSITOR "$(sway --version 2>&1 | head -1)"
    put DESKTOP "sway (wlroots, headless output)"
    EXPECT_SURFACE=layer-shell
    GRAB='grim'
    if [ "$variant" = host ]; then host_kind="swaybar tray (real StatusNotifierWatcher)"; tray_mode=none; fi
    ;;
x11)
    export XDG_CURRENT_DESKTOP=X-Cinnamon XDG_SESSION_DESKTOP=cinnamon XDG_SESSION_TYPE=x11 QT_QPA_PLATFORM=xcb
    # Cinnamon wants a system bus (locale1/logind) like gnome-shell does; logind runs seat-less on its own.
    mkdir -p /run/dbus; rm -f /run/dbus/pid; dbus-daemon --system --fork 2> /dev/null
    /lib/systemd/systemd-logind > "$OUT/logind-$variant.log" 2>&1 &
    sleep 1
    Xvfb :77 -screen 0 1920x1080x24 -nolisten tcp > "$OUT/compositor-$variant.log" 2>&1 &
    export DISPLAY=:77
    wait_for 20 xdpyinfo
    wm_ok() { xprop -root _NET_SUPPORTING_WM_CHECK 2> /dev/null | grep -q 'window id'; }
    put COMPOSITOR "muffin $(dpkg-query -W -f='${Version}' muffin), Xvfb $(dpkg-query -W -f='${Version}' xvfb)"
    EXPECT_SURFACE=window
    GRAB='import -window root'
    if [ "$variant" = host ]; then
        # the whole Cinnamon desktop: panel, systray + xapp-status applets, xapp-sn-watcher (the StatusNotifierWatcher)
        cinnamon --replace > "$OUT/wm-$variant.log" 2>&1 &
        wait_for 40 bash -c "busctl --user list | grep -q org.kde.StatusNotifierWatcher" || true
        sleep 4
        if wm_ok && busctl --user list | grep -q org.kde.StatusNotifierWatcher; then
            put DESKTOP "Cinnamon on Xvfb (cinnamon --replace: muffin + panel + xapp tray)"
            host_kind="Cinnamon panel with xapp-sn-watcher (real tray host, StatusNotifierWatcher + XApp status icons)"
            tray_mode=none
        else
            issue "$variant: cinnamon did not come up (see wm-$variant.log); using muffin alone and the mock tray watcher"
            put DESKTOP "X11 (Xvfb; Cinnamon failed, mock tray)"
            tray_mode=mock
        fi
    else
        # window manager only: no panel, no tray host in the session
        muffin --x11 > "$OUT/wm-$variant.log" 2>&1 &
        sleep 4
        if wm_ok; then
            put DESKTOP "X11 (Xvfb + muffin, Cinnamon's window manager, no panel)"
        else
            issue "$variant: muffin did not start as a window manager, fell back to openbox: $(tail -3 "$OUT/wm-$variant.log" | tr '\n' ' ')"
            openbox > "$OUT/wm-$variant.openbox.log" 2>&1 &
            sleep 2
            put DESKTOP "X11 (Xvfb + openbox fallback)"
        fi
    fi
    ;;
*) issue "unknown kind $kind"; exit 1 ;;
esac

put "${variant}_TRAY_HOST" "$host_kind"
case $kind in
    kde|gnome|sway) wayland_globals "$variant" ;;
esac
drive_app "$variant" "$tray_mode"
