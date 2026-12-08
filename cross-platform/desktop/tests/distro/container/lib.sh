# Shared helpers, sourced inside the containers. Not meant to run on the host.
# Contract: /src is the read-only source tree, /out the results directory of this run (rw), /tmp/build the build dir.

OUT=${OUT:-/out}
BUILD=${BUILD:-/tmp/build}
APP=$BUILD/reelbrief-desktop
SUMMARY=$OUT/summary.env
JOBS=${JOBS:-2}

mkdir -p "$OUT"

# key=value lines the host turns into the report table. Values are one line, no quotes needed.
put() { printf '%s=%s\n' "$1" "$2" >> "$SUMMARY"; }

# A session-like environment that works as root in a bare container.
setup_runtime_dir() {
    export XDG_RUNTIME_DIR=/tmp/xdg-runtime
    rm -rf "$XDG_RUNTIME_DIR"; mkdir -p "$XDG_RUNTIME_DIR"; chmod 700 "$XDG_RUNTIME_DIR"
    export HOME=/tmp/home; mkdir -p "$HOME"
    export QT_FORCE_STDERR_LOGGING=1
}

# Configure and build; sets BUILD_RESULT (pass|fail|configure-failed), QT_VERSION, LAYER_SHELL, DBUS.
# $1 = ON|OFF: build the ctest suite too.
build_app() {
    local tests=${1:-OFF}
    rm -rf "$BUILD"
    BUILD_RESULT=fail
    if ! timeout 600 cmake -S /src -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release \
            -DREELBRIEF_BUILD_TESTS="$tests" > "$OUT/configure.log" 2>&1; then
        BUILD_RESULT=configure-failed
    fi
    QT_VERSION=$(sed -n 's/.*reelbrief-desktop: Qt \([^,]*\),.*/\1/p' "$OUT/configure.log" | head -1)
    if [ -z "$QT_VERSION" ]; then
        # configure stopped before the app's own status line: ask Qt directly
        QT_VERSION=$( (qmake6 -query QT_VERSION || qtpaths6 --qt-version) 2>/dev/null | head -1)
        [ -n "$QT_VERSION" ] || QT_VERSION=$(sed -n 's/.*Qt6 \([0-9][0-9.]*\).*/\1/p' "$OUT/configure.log" | head -1)
    fi
    DBUS=$(sed -n 's/.*D-Bus portal: \([A-Z]*\).*/\1/p' "$OUT/configure.log" | head -1)
    LAYER_SHELL=$(sed -n 's/.*layer-shell: \([A-Z]*\).*/\1/p' "$OUT/configure.log" | head -1)
    put QT_VERSION "${QT_VERSION:-unknown}"
    put DBUS "${DBUS:-unknown}"
    put LAYER_SHELL "${LAYER_SHELL:-unknown}"
    if [ "$BUILD_RESULT" != configure-failed ]; then
        if timeout 1800 cmake --build "$BUILD" -j"$JOBS" > "$OUT/build.log" 2>&1; then
            BUILD_RESULT=pass
        fi
    fi
    put BUILD "$BUILD_RESULT"
    if [ "$BUILD_RESULT" != pass ]; then
        # the first compiler/cmake errors are what the report quotes
        { grep -h -m6 -E 'error:|CMake Error|Could not find|undefined reference' "$OUT/configure.log" "$OUT/build.log" 2>/dev/null || true; } \
            | cut -c1-300 | tr '\n' '|' | { read -r e; put BUILD_ERRORS "$e"; }
    fi
    [ "$BUILD_RESULT" = pass ]
}

# Which Qt platform plugins the image ships (what an X11 or Wayland session can load).
qt_platforms() {
    local p
    p=$(find / -xdev \( -name 'libqxcb.so' -o -name 'libqwayland*.so' \) 2>/dev/null \
        | sed 's#.*/lib\(q[a-z-]*\)\.so#\1#' | sort -u | tr '\n' ' ')
    echo "${p:-none}"
}

# Libraries the binary cannot resolve (a runtime-dependency gap the build does not show).
missing_libs() { ldd "$APP" 2>/dev/null | awk '/not found/{print $1}' | tr '\n' ' '; }
