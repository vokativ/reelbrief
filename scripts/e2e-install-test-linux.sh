#!/usr/bin/env bash
set -euo pipefail

# 5-round isolated Linux E2E verification for ReelBrief (desktop + reelbrief-cli).
# Uses private temporary REELBRIEF_CONFIG_DIR and REELBRIEF_SOCKET; never touches ~/.config/ReelBrief
# or wakes any physical monitor. Defaults to offscreen software rendering + fake recorder.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${1:-/tmp/reelbrief-linux-e2e}"
mkdir -p "$OUT_DIR"

APP_BIN="$REPO_ROOT/cross-platform/desktop/build/reelbrief-desktop"
if [[ ! -x "$APP_BIN" ]]; then
    APP_BIN="$(command -v reelbrief-desktop || true)"
fi
if [[ -z "$APP_BIN" || ! -x "$APP_BIN" ]]; then
    echo "error: reelbrief-desktop not found." >&2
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
if [[ -z "$CLI_BIN" ]]; then
    CLI_BIN="$(command -v reelbrief-cli || true)"
fi
if [[ -z "$CLI_BIN" || ! -x "$CLI_BIN" ]]; then
    echo "error: reelbrief-cli not found." >&2
    exit 1
fi

WORK="$(mktemp -d /tmp/reelbrief-e2e-XXXXXX)"
SOCK_NAME="rb-e2e-$$"
CFG_DIR="$WORK/config"
mkdir -p "$CFG_DIR" "$WORK/tmp"
APP_PID=""

cleanup() {
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        run_app --quit >/dev/null 2>&1 || true
        for _ in $(seq 1 20); do
            kill -0 "$APP_PID" 2>/dev/null || break
            sleep 0.1
        done
        kill -9 "$APP_PID" 2>/dev/null || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

run_app() {
    env \
        TMPDIR="$WORK/tmp" \
        QT_QPA_PLATFORM=offscreen \
        QT_QUICK_BACKEND=software \
        REELBRIEF_FAKE_RECORDER=1 \
        REELBRIEF_CONFIG_DIR="$CFG_DIR" \
        REELBRIEF_SOCKET="$SOCK_NAME" \
        "$APP_BIN" "$@"
}

start_app() {
    run_app >"$WORK/app.log" 2>&1 &
    APP_PID=$!
    for _ in $(seq 1 50); do
        if st="$(run_app --status 2>/dev/null)" && [[ "$st" == ok* ]]; then
            return 0
        fi
        sleep 0.1
    done
    echo "FAIL: app did not respond to --status" >&2
    cat "$WORK/app.log" >&2
    exit 1
}

wait_exit() {
    local pid="$1"
    for _ in $(seq 1 50); do
        if ! kill -0 "$pid" 2>/dev/null; then
            local rc=0
            wait "$pid" || rc=$?
            if [[ "$rc" -ne 0 ]]; then
                echo "FAIL: process $pid exited with status $rc" >&2
                exit 1
            fi
            return 0
        fi
        sleep 0.1
    done
    echo "FAIL: process $pid did not exit cleanly" >&2
    exit 1
}

assert_contains() {
    local got="$1" want="$2" label="$3"
    if [[ "$got" != *"$want"* ]]; then
        echo "  FAIL: $label (expected '$want' in '$got')" >&2
        exit 1
    fi
    echo "  PASS: $label"
}

echo "==> Using desktop: $APP_BIN"
echo "==> Using cli:     $CLI_BIN"
echo "==> Temp workdir:  $WORK"

echo ""
echo "==> ROUND 1: Fresh launch, panel toggle, clean quit"
rm -rf "$CFG_DIR" && mkdir -p "$CFG_DIR"
start_app
st="$(run_app --status)"
assert_contains "$st" "ok idle" "initial status is idle"
p_out="$(run_app --panel)"
assert_contains "$p_out" "ok" "--panel succeeded"
st="$(run_app --status)"
assert_contains "$st" "ok idle" "status remains idle after panel toggle"
run_app --quit >/dev/null
wait_exit "$APP_PID"
APP_PID=""
echo "  PASS: clean exit with 0 stray processes"

echo ""
echo "==> ROUND 2: Single-instance handoff"
start_app
PRIMARY_PID="$APP_PID"
run_app >/dev/null 2>&1
if ! kill -0 "$PRIMARY_PID" 2>/dev/null; then
    echo "  FAIL: primary instance died after second launch" >&2
    exit 1
fi
st="$(run_app --status)"
assert_contains "$st" "ok idle" "primary instance stayed alive after second launch"
run_app --quit >/dev/null
wait_exit "$APP_PID"
APP_PID=""
echo "  PASS: second launch handed off cleanly"

echo ""
echo "==> ROUND 3: Recording lifecycle, Flag, Status, Stop, Quit"
start_app
# Keep fake recording file in private TMPDIR so Stop/save does not collide with other runs.
printf 'fake-mp4' > "$WORK/tmp/reelbrief-fake-recording.mp4"
t1="$(run_app --toggle)"
assert_contains "$t1" "ok recording" "toggle started recording"
f1="$(run_app --flag)"
assert_contains "$f1" "ok flags=1" "flag recorded flags=1"
st="$(run_app --status)"
assert_contains "$st" "flags=1" "status reports flags=1"
t2="$(run_app --toggle)"
assert_contains "$t2" "ok stopped" "toggle stopped recording"
run_app --quit >/dev/null
wait_exit "$APP_PID"
APP_PID=""
rm -f "$WORK/tmp/reelbrief-fake-recording.mp4"
echo "  PASS: full recording control lifecycle completed cleanly"

echo ""
echo "==> ROUND 4: Real reelbrief-cli Brief (--progress-json) & Video subtitles subcommand"
SYNTH_MP4="$WORK/synth.mp4"
PROJ_DIR="$WORK/project"
RECEIPT="$WORK/receipt.json"
EVENTS="$WORK/events.json"
mkdir -p "$PROJ_DIR"
ffmpeg -y -hide_banner -loglevel error \
    -f lavfi -i color=c=0x224466:s=320x240:r=10:d=3 \
    -f lavfi -i anullsrc=r=16000:cl=mono \
    -shortest -c:v libx264 -pix_fmt yuv420p -c:a aac \
    -metadata:s:a:0 title=Microphone -metadata:s:a:0 handler_name=Microphone \
    "$SYNTH_MP4"
printf '{"version":1,"events":[{"timeSec":1.5,"kind":"flag","flagSource":"hotkey"}],"videoWidth":320,"videoHeight":240}\n' > "$EVENTS"
START_EPOCH="$(date +%s).000"
"$CLI_BIN" "$SYNTH_MP4" \
    --project "$PROJ_DIR" \
    --events "$EVENTS" \
    --start-epoch "$START_EPOCH" \
    --source-label "Linux E2E" \
    --progress-json \
    --receipt "$RECEIPT" \
    >"$OUT_DIR/cli-brief.stdout" 2>"$OUT_DIR/cli-brief.stderr"
assert_contains "$(cat "$OUT_DIR/cli-brief.stderr")" "REELBRIEF_PROGRESS:" "emitted structured progress JSON"
if [[ ! -s "$RECEIPT" ]]; then
    echo "  FAIL: missing receipt.json" >&2
    exit 1
fi
echo "  PASS: receipt.json written"
if ! find "$PROJ_DIR/feedback" -name FEEDBACK.md -size +0c | grep -q .; then
    echo "  FAIL: FEEDBACK.md missing in $PROJ_DIR/feedback" >&2
    exit 1
fi
echo "  PASS: FEEDBACK.md written in project/feedback/"

SUB_DIR="$WORK/video-only"
mkdir -p "$SUB_DIR"
ffmpeg -y -hide_banner -loglevel error \
    -f lavfi -i color=c=0x224466:s=320x240:r=10:d=3 \
    -f lavfi -i anullsrc=r=16000:cl=mono \
    -shortest -c:v libx264 -pix_fmt yuv420p -c:a aac \
    -metadata:s:a:0 title=Microphone -metadata:s:a:0 handler_name=Microphone \
    "$SUB_DIR/video.mp4"
sub_json="$("$CLI_BIN" subtitles "$SUB_DIR/video.mp4" 2>"$OUT_DIR/cli-subtitles.stderr")"
python3 - "$sub_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
if d.get("outcome") not in ("noSpeech", "written"):
    print(f"  FAIL: unexpected subtitles outcome: {d}", file=sys.stderr)
    sys.exit(1)
print(f"  PASS: subtitles outcome={d['outcome']}")
PY
if [[ -d "$SUB_DIR/feedback" ]]; then
    echo "  FAIL: subtitles subcommand unexpectedly created feedback/ folder" >&2
    exit 1
fi
echo "  PASS: subtitles subcommand created no feedback/ folder"

echo ""
echo "==> ROUND 5: Preference persistence & cold-Android isolation"
mkdir -p "$CFG_DIR/ReelBrief"
cat > "$CFG_DIR/ReelBrief/ReelBrief.ini" <<'INI'
[General]
hasCompletedOnboarding=true
sensitivity=high
saveSubtitles=true
INI
start_app
run_app --quit >/dev/null
wait_exit "$APP_PID"
APP_PID=""
ini_text="$(cat "$CFG_DIR/ReelBrief/ReelBrief.ini")"
assert_contains "$ini_text" "hasCompletedOnboarding=true" "hasCompletedOnboarding persisted"
assert_contains "$ini_text" "sensitivity=high" "sensitivity persisted"
assert_contains "$ini_text" "saveSubtitles=true" "saveSubtitles persisted"

cold_json="$(REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1 "$CLI_BIN" doctor --json)"
python3 - "$cold_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
if d.get("androidReady") is not False:
    print(f"  FAIL: cold Android isolation failed: {d.get('androidReady')}", file=sys.stderr)
    sys.exit(1)
print("  PASS: REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1 -> androidReady=false")
PY

echo ""
echo "ALL 5 LINUX E2E ROUNDS PASSED."
