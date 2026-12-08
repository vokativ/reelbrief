#!/bin/bash
# Desktop/compositor check, inside one container: build the app, then for each tray variant start a fresh D-Bus
# session + compositor (variant.sh), drive the app, and tear everything down.
set -u
source /container/lib.sh
: > "$SUMMARY"
put KIND compositor
put ID "${ID:?}"
put DATE "$(date -u +%FT%TZ)"
put OS "$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-$NAME}")"
setup_runtime_dir
dbus-uuidgen --ensure 2> /dev/null

if ! build_app OFF; then
    put SURFACE n/a
    exit 0
fi
put PLATFORM_PLUGINS "$(qt_platforms)"
put MISSING_LIBS "$(missing_libs)"

# nohost: nothing in the session implements a tray host (what a bare compositor or stock GNOME looks like).
# host:   a tray host is present (real where the container can run one, else the mock watcher).
for variant in nohost host; do
    dbus-run-session -- timeout -k 10 300 bash /container/variant.sh "$ID" "$variant" > "$OUT/variant-$variant.log" 2>&1
    rc=$?
    [ $rc -eq 0 ] || { put "${variant}_VARIANT_RC" "$rc"; issue "variant $variant exited $rc (124 = timeout)"; }
done
exit 0
