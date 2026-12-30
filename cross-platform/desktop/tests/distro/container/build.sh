#!/bin/bash
# Build matrix, inside one distro container: configure, build, ctest offscreen, --screenshot, compare with docs/shots.
set -u
source /container/lib.sh
: > "$SUMMARY"
put KIND build
put ID "${ID:-?}"
put DESKTOP "none (offscreen)"
put DATE "$(date -u +%FT%TZ)"
put OS "$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-$NAME}")"
setup_runtime_dir

if ! build_app ON; then
    put TESTS skipped
    put SHOTS skipped
    exit 0
fi
put PLATFORM_PLUGINS "$(qt_platforms)"
put MISSING_LIBS "$(missing_libs)"
put VERSION_OUTPUT "$("$APP" --version 2>&1 | head -1)"

# ctest: all four tests offscreen, exactly as bin/test does
QT_QPA_PLATFORM=offscreen timeout 900 ctest --test-dir "$BUILD" --output-on-failure --no-tests=error > "$OUT/ctest.log" 2>&1
rc=$?
tests=$(sed -n -E 's/^ *[0-9]+\/[0-9]+ Test +#[0-9]+: ([a-z0-9_]+) \.+ +(Passed|\*\*\*[A-Za-z]+|\*\*\*[A-Za-z ]+).*/\1:\2/p' "$OUT/ctest.log" \
    | sed 's/Passed/pass/; s/\*\*\*.*/FAIL/' | tr '\n' ' ')
put TESTS "$([ $rc -eq 0 ] && echo pass || echo FAIL)"
put TEST_DETAIL "$tests"
if [ $rc -ne 0 ]; then
    { grep -m6 -E 'FAIL!|Warning|error|Error' "$OUT/ctest.log" || true; } | cut -c1-300 | tr '\n' '|' | { read -r e; put TEST_ERRORS "$e"; }
fi

# --screenshot into the results directory
rm -rf "$OUT/shots"; mkdir -p "$OUT/shots"
timeout 120 "$APP" --screenshot "$OUT/shots" > "$OUT/screenshot.log" 2>&1
src=$?
n=$(ls "$OUT/shots"/*.png 2>/dev/null | wc -l)
same=0
for f in "$OUT/shots"/*.png; do
    [ -f "$f" ] && cmp -s "$f" "/src/docs/shots/$(basename "$f")" && same=$((same + 1))
done
put SHOTS "$([ $src -eq 0 ] && [ "$n" -eq 6 ] && echo pass || echo "FAIL(rc=$src,files=$n)")"
put SHOTS_IDENTICAL_TO_DOCS "$same/6"
exit 0
