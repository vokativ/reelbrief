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
4. **Gaps against the Mac app** that are not Windows-specific: Video Only writes no subtitles, no click rings in the
   video, "Only this app" blacks out everything else instead of capturing just that app. See PLATFORM_PARITY.md.
