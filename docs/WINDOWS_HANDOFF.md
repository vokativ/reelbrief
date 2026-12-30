# Windows handoff

For whoever (person or agent) picks up the Windows app. State of branch `feature/windows-app`, 2026-12-10. What
the Windows app does and does not do compared with the Mac is in [PLATFORM_PARITY.md](PLATFORM_PARITY.md); how to
sign and submit it is in [SIGNING_AND_DISTRIBUTION.md](SIGNING_AND_DISTRIBUTION.md).

## What was checked, and where

| Check | Where | Result |
|---|---|---|
| Desktop shell: full ctest suite (`ui`, `control`, `screenshot`, `recorder`, `brief`, `android`, `review`, `inputlog`, `winrecorder`, `qmllint`) | Windows 11, MSVC 2022, Qt 6.8.3 | pass |
| `cargo test` (reelbrief-core, reelbrief-cli) | Windows 11 | pass |
| Live capture tests (`winrecorder`: screen, microphone, computer sound, Only this app) | Windows 11, real desktop | pass |
| Signed sideload MSIX: install, record, Stop, brief (`FEEDBACK.md`) | Windows 11 | works end to end |
| Phone mode on Windows (scrcpy video + live logcat + host microphone → brief) | Windows 11 | works: brief with phone screenshots and per-note logcat slices (OPPO CPH2179, Android 11, installed MSIX) |
| Linux: Qt shell tests and the full app flow with a stand-in `gpu-screen-recorder`; brief from a video with real whisper.cpp (Vulkan) | Linux, Hyprland | worked on 2026-12-08, before phase 2 |

Not verified on real hardware: which way a portrait (rotated) monitor is turned back upright.

## Build and run on a Windows machine

Needs: Rust (rustup), Visual Studio Build Tools (C++ workload), CMake, Ninja, Qt 6.8 MSVC kit **with the Qt Multimedia
module** (`QT_ROOT_DIR` set), Windows 10/11 SDK (`makeappx`, `makepri`, `signtool`). Running the app straight from the
build folder also needs `ffmpeg` and `ffprobe` on `PATH` (`winget install Gyan.FFmpeg`) or in a `tools` folder next to
the exe; the MSIX carries them. Phone mode needs `adb` and `scrcpy` from you in both cases
(`winget install -e --id Genymobile.scrcpy`, `winget install Google.PlatformTools`).

```powershell
# 1. Rust engine
cd cross-platform
cargo test --workspace --locked
cargo run --release -p reelbrief-cli -- doctor

# 2. Qt shell: build, ctest (offscreen), screenshots
cd desktop
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release "-DCMAKE_PREFIX_PATH=$env:QT_ROOT_DIR"
cmake --build build
ctest --test-dir build --output-on-failure --no-tests=error
.\build\reelbrief-desktop.exe --screenshot shots      # six PNGs

# 3. Stage (windeployqt, Visual C++ runtime, licences), the folder the MSIX packs
.\tools\stage-windows.ps1 -BuildDir build -OutDir stage

# 4. Bundled tools (FFmpeg LGPL, whisper.cpp, base.en and Silero VAD models) -> target\bundled-tools
cd ..
.\packaging\windows\fetch-tools.ps1

# 5. Local test install: one dev certificate (one UAC prompt), then pack, sign and install
.\packaging\windows\make-dev-cert.ps1 -Trust
.\packaging\windows\build-msix.ps1 -DesktopStage desktop\stage -ToolsDir target\bundled-tools `
    -SignPfx target\dev-cert\dev.pfx -SignPassword reelbrief-dev -Install
```

The ctest tests set `QT_QPA_PLATFORM=offscreen` themselves. `reelbrief-desktop --toggle` / `--flag` / `--status` work
from a console (the GUI exe attaches to the parent console). After an MSIX install, `reelbrief-cli` is on
`PATH` through an app execution alias (the Store allows one alias per app; `reelbrief-desktop` commands run from the build folder).

The Windows-only C++ is under `#ifdef Q_OS_WIN`: `winrecorder.*` and `winmedia.*` (capture), `hotkeys.*`,
`inputlog.*` (clicks, app switches, UI Automation names), `appwindows.*` (the "Only this app" list),
`platform.cpp` (`SetWindowDisplayAffinity` on the pill), `control.cpp` (named pipe `reelbrief`), `main.cpp`
(`AttachConsole`), `briefrunner.cpp` (kills the CLI at once on Windows).

## What is in the package

`reelbrief-desktop.exe` and its Qt DLLs, `reelbrief-cli.exe`, `tools\` (`ffmpeg.exe`, `ffprobe.exe` from the BtbN
**LGPL** shared build, CPU `whisper-cli.exe` from whisper.cpp b5907 and their DLLs), `models\` (`ggml-base.en.bin`,
`ggml-silero-v5.1.2.bin`) and `licenses\`. The engine looks next to itself and in `tools\` first. The bundled speech
model is English only, so Settings shows English as the only language there. `adb` and `scrcpy` are not bundled.

## What is left

1. **Store submission.** The Partner Center product exists (`NemanjaG.ReelBrief`, Store ID `9N6X3ZPKLD3Q`, reserved
   2026-12-10); the first submission is due within three months or the reservation lapses. Needs: a privacy policy
   URL, the `runFullTrust` note, the Windows App Certification Kit, store listing and screenshots. Steps in
   [SIGNING_AND_DISTRIBUTION.md](SIGNING_AND_DISTRIBUTION.md).
2. **GPU speech on Windows.** The bundled whisper.cpp is the CPU build. The engine uses Vulkan only when the
   `whisper-cli` next to it has `ggml-vulkan.dll`; there is no DirectML path.
3. **Other languages.** Needs a multilingual model, which is a larger package.
4. **Gaps against the Mac app** that are not Windows-specific: no click rings in the video, "Only this app" blacks out
   everything else instead of capturing just that app. See PLATFORM_PARITY.md.

## Preparing Windows 1.2.0 (completed 2026-12-30)

**Implemented and verified on Windows 11 (`10.0.26200`, MSVC 2022, Qt 6.8.3, `3840×2160` @ 125% DPI):**
- **Win32 Job Object process-tree cleanup:** Added `winjob.h/.cpp` (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`) wired into
  `BriefRunner` and `SubtitleRunner` (`m_winJob`) with `CREATE_NO_WINDOW` and retry cleanup of `m_workTmp`, verified by
  Windows unit tests where a grandchild holding an open `audio_16k.wav` handle is terminated and the private temp dir is
  removed cleanly on `cancel()`.
- **Verified on-demand Android helper download (macOS 1.2.0 parity):** Added `androidtoolsdownload.h/.cpp` pinning
  `Genymobile/scrcpy` `v5.2` (`scrcpy-win64-v5.2.zip`, `11573683` bytes, SHA-256 verified; `winarm64` also pinned),
  extracted via built-in `System32\tar.exe` with atomic backup-and-swap into MSIX-unvirtualized
  `LocalCache\Local\ReelBrief\tools\android` (or `%LOCALAPPDATA%\ReelBrief\tools\android` unpackaged). Aligned
  `androidrecorder.cpp` and `reelbrief-core/src/deps.rs` discovery order, wired `SetupWindow.qml` &
  `AndroidConnectWindow.qml` (also replacing the Linux-only `plugdev`/udev note with a Windows USB driver hint), and
  updated `.github/workflows/check-android-tools.yml`. Verified live download from GitHub (`REELBRIEF_LIVE_ANDROID_DOWNLOAD=1`).
- **Windows polish & test hygiene:** Added `CREATE_NO_WINDOW` to `SetupCheck`, `AndroidWifiManager`,
  `AndroidDeviceScanner`, `AndroidRecorder` (`logcat`/`ffmpeg`/`probe`), and `Controller` (`m_mux`); fixed `ctest`
  `ENVIRONMENT_MODIFICATION` to prepend Qt's `bin` dir on Windows; fixed `android_tests.cpp` placing v1.2.0 slots after
  `private:` so all 27 unit slots now execute; bumped `AppxManifest.xml` and `build-msix.ps1` to `1.2.0.0`.
- **Full verification results (2026-12-30):**
  - Rust: `cargo test --workspace --locked` passed (`7` CLI + `156` core tests).
  - Qt: `ctest` passed **12/12** (`ui`, `control`, `screenshot`, `recorder`, `brief`, `android`, `review`, `inputlog`,
    `setup_launch_router_tests`, `hotkeys`, `winrecorder`, `qmllint`).
  - Live desktop capture: `test_winrecorder.exe` (`REELBRIEF_LIVE_CAPTURE=1`) passed **39/39** (`liveCapture`,
    `liveOnlyThisApp`), plus live `SetWindowDisplayAffinity` pill-exclusion check on `3840×2160` H.264 MP4 with dual
    `Microphone` and `Computer sound` tracks.
  - Subtitles (`#14`), Brief + Keep Video, Review: installed `reelbrief-cli 1.2.0` wrote accurate `.srt` on UTF-8 path
    (`Test čü clip.mp4`), returned `alreadyExists` without replacing on re-run, auto-loaded in Windows VLC, emitted all
    4 `REELBRIEF_PROGRESS` JSON steps, and produced `review --suggest` output.
  - Live Android (all 3 devices passed `livePhoneRecording`): **OPPO A15s** (USB, Android 11, `720×1600`), **Google Pixel
    Tablet** (USB, Android 17, `1600×2560`), and **Google Pixel 7** (Wi-Fi mDNS, Android 17, `1080×2400`). Full Brief +
    Video + `logcat` + `.srt` verified on both OPPO A15s (USB) and Pixel 7 (Wi-Fi).
  - Live MSIX E2E (`scripts/e2e-install-test-windows.ps1`): real `1.1.0.0 -> 1.2.0.0` in-place upgrade, repeat reinstall,
    `reelbrief-cli` execution alias (`1.2.0`, `doctor ready=true`, `androidReady=true`), second-instance launch IPC, and
    true first-run `UserPromptRequired` mic consent probe on throwaway `NemanjaG.ReelBriefPermTest` all passed.
  - Packages built: signed sideload `cross-platform/dist/ReelBrief-1.2.0.0-x64.msix` (installed) and unsigned Partner
    Center package `cross-platform/dist-store/ReelBrief-1.2.0.0-x64.msix` (254 MB, `NemanjaG.ReelBrief` / `1.2.0.0`,
    `tls/qschannelbackend.dll` included, all `Assets/*.png < 204800` bytes).

**Remaining user steps for Microsoft Store submission:**
1. Run Windows App Certification Kit (`appcert.exe`, requires UAC/admin) against `dist-store/ReelBrief-1.2.0.0-x64.msix`.
2. Upload `dist-store/ReelBrief-1.2.0.0-x64.msix` to Partner Center (`9N6X3ZPKLD3Q`).
3. Note: the initial E2E draft removed/reinstalled the real `NemanjaG.ReelBrief` package, which reset its Windows mic
   permission to `Deny`; toggle Microphone back **On** for ReelBrief in Windows Settings → Privacy & security → Microphone.
   The updated `scripts/e2e-install-test-windows.ps1` now runs all destructive fresh-install checks only against a throwaway
   `-IdentitySuffix PermTest` package.
