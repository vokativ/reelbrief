# Linux Automated Testing

ReelBrief uses a 5-layer testing stack on Linux so engine, desktop UI, shortcut safety, Android Wi-Fi, and compositor behavior can be verified reliably — including headless CI and hosts whose monitor is asleep.

## Layer 1: Rust Engine & Qt 6 Desktop Unit Suites

```bash
# Rust engine & CLI (locked dependencies)
cargo test --manifest-path cross-platform/Cargo.toml --workspace --locked

# Qt 6 desktop app (11 ctest suites including qmllint)
JOBS=2 cross-platform/desktop/bin/test
```

Coverage:
- **`reelbrief-core` & `reelbrief-cli`**: distinct flag splitting (`0.5s` first-tap window), two-pass flags-first `ShotPlanner`, Android/Pixel `LogSlicer` filtering, delayed-audio `aresample=async=1:first_pts=0`, atomic non-replacing `.srt` writes, `generate_subtitles` (strict `Microphone` check, video identity check, no-download check), static Android tail flags, `--progress-json`, and `REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1`.
- **Desktop `ctest` suites**: `ui`, `control`, `screenshot`, `recorder`, `brief`, `android`, `review`, `inputlog`, `setup_launch_router_tests`, `hotkeys`, and `qmllint`.

## Layer 2: Headless Offscreen UI Snapshot Verification

Renders the 6 unchanged baseline PNGs (`--screenshot`) plus 8 extended v1.2.0 state PNGs (`--screenshot-all`):

```bash
./scripts/verify-linux-ui.sh /tmp/reelbrief-linux-ui-verify
```

Checks PNG existence, byte size, IHDR pixel dimensions (stdlib `python3`), and cold-install Android isolation (`REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1 reelbrief-cli doctor --json`). Does not touch user settings or physical displays.

Extended states include `pill-processing-step2.png`, `pill-processing-step3.png`, `panel-multi-device-dark.png`, `panel-missing-phone-dark.png`, `setup-dark.png`, `settings-dark.png`, `android-connect-dark.png`, and `review-multishot-dark.png`.

## Layer 3: Read-Only Host & Tool Readiness Smoke Check

Reports session type, installed binaries (`gpu-screen-recorder`, `ffmpeg`, `ffprobe`, `whisper-cli`, `adb`, `scrcpy`, `hyprctl`, `busctl`/`gdbus`), `reelbrief-cli doctor --json`, XDG `GlobalShortcuts` version, AT-SPI2 availability (`/usr/bin/python3` fallback), `adb devices -l`, and `adb mdns services`:

```bash
./scripts/smoke-test-linux.sh
```

Never records, modifies settings, wakes monitors, or runs `adb kill-server` / `adb disconnect`.

## Layer 4: Isolated 5-Round Linux E2E

Runs against a private `REELBRIEF_CONFIG_DIR`, `REELBRIEF_SOCKET`, and `TMPDIR` (never modifying `~/.config/ReelBrief` or `/tmp` fixtures):

```bash
./scripts/e2e-install-test-linux.sh /tmp/reelbrief-linux-e2e
```

Rounds:
1. Fresh launch, `--panel`, clean `--quit` (exit status verified, 0 stray processes).
2. Single-instance handoff on plain second launch.
3. Recording lifecycle (`--toggle`, `--flag`, `--status`, stop, clean `--quit`).
4. Real `reelbrief-cli` Brief (`--progress-json`, `receipt.json`, `FEEDBACK.md`) and standalone `reelbrief-cli subtitles` (no `feedback/` folder created).
5. Preference persistence across restart and cold-Android isolation.

## Layer 5: Live Wireless Android & Docker Multi-Distro / Compositor Matrix

```bash
# Real wireless Android phone recording (2 rounds: video duration, WAV, epoch logcat)
REELBRIEF_LIVE_PHONE="<adb-serial>" ./cross-platform/desktop/build/test_android livePhoneRecording

# Multi-distro build matrix (Qt 6.4 floor on Ubuntu 24.04 + Arch Qt 6.12+)
JOBS=2 cross-platform/desktop/tests/distro/run.sh build ubuntu2404 arch

# Headless Wayland compositors (tray-less nohost + host variants)
JOBS=2 cross-platform/desktop/tests/distro/run.sh compositors gnome sway
```

`tests/distro/run.sh` mounts `cross-platform/fixtures` read-only at `/fixtures` so `ReviewTests` runs cleanly inside containers alongside all other `ctest` suites.
