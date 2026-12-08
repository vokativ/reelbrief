# Windows handoff

For whoever (person or agent) picks this up on a Windows machine. State of branch `chore/linux-verify-windows-prep`,
2026-12-08. Nothing here has run on Windows yet; everything below says what was checked where.

## What was checked, and where

| Check | Where | Result |
|---|---|---|
| `cargo test --workspace --locked` (119 tests) | Linux | pass |
| `cargo check --workspace --all-targets --locked --target x86_64-pc-windows-gnu` | Linux (compile only, no run) | clean after the `unused_mut` fix in `reelbrief-core/src/lib.rs` |
| Qt shell: `bin/test` (ui, control, screenshot, recorder, brief, qmllint) | Linux, Qt 6.12 | 6/6 pass |
| Full app flow with a stand-in `gpu-screen-recorder` (record, flag, stop, remux, `reelbrief-cli`, whisper, receipt, kept video, temp recording deleted) | Linux, Hyprland, layer-shell pill | works |
| Brief from a video with real whisper.cpp (Vulkan) | Linux | works |
| Qt shell build and tests | **Windows** | **not run** (CI `desktop.yml` `windows` job is the first run) |
| `stage-windows.ps1`, `build-msix.ps1` | **Windows** | **not run**, not even PowerShell-parsed |
| `.rc` icon resource in the exe | **Windows** | **not run** |

## First run on the Windows machine, in this order

Needs: Rust (rustup), Visual Studio Build Tools (C++), CMake, Ninja, Qt 6.8 MSVC kit (`QT_ROOT_DIR` set), `ffmpeg`
on `PATH` (`winget install Gyan.FFmpeg`), Windows 10/11 SDK for `makeappx.exe`.

```powershell
# 1. Rust engine
cd cross-platform
cargo test --workspace --locked
cargo run --release -p reelbrief-cli -- doctor

# 2. Qt shell: build, ctest (offscreen), screenshots
cd desktop
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release "-DCMAKE_PREFIX_PATH=$env:QT_ROOT_DIR"
cmake --build build
$env:QT_QPA_PLATFORM = "offscreen"; ctest --test-dir build --output-on-failure --no-tests=error; Remove-Item Env:QT_QPA_PLATFORM
.\build\reelbrief-desktop.exe --screenshot shots      # six PNGs

# 3. Stage (windeployqt + licences), the folder the MSIX packs
.\tools\stage-windows.ps1 -BuildDir build -OutDir stage
.\stage\reelbrief-desktop.exe --version

# 4. MSIX
cd ..
.\packaging\windows\build-msix.ps1 -DesktopStage desktop\stage -Publisher "CN=<Partner Center id>"
```

Then by hand: install the MSIX (needs a signing cert for sideloading, or run `stage\reelbrief-desktop.exe` directly),
check the tray icon, left-click the panel, the About window, `reelbrief-desktop --toggle` /
`--status` from a console (the GUI exe attaches to the parent console).

Anything that fails in the C++ `#ifdef Q_OS_WIN` code was written without running it: `platform.cpp`
(`SetWindowDisplayAffinity` on the pill), `control.cpp` (named pipe `reelbrief`), `main.cpp` (`AttachConsole`),
`briefrunner.cpp` (kill the CLI at once on Windows), and the `tests/*` Windows branches.

## What changed in this branch for Windows

- `desktop/tools/stage-windows.ps1`: the staging steps that used to be inline in `desktop.yml`, now one script that CI and packaging share.
- `packaging/windows/build-msix.ps1` takes `-DesktopStage` (required); the MSIX now starts `reelbrief-desktop.exe` and carries `reelbrief-cli.exe` next to it (the app looks next to itself first). Before, the package held only the CLI.
- `cross-platform.yml` `package-windows` builds Qt + the app before packing (runs on release tags / manual runs only).
- `packaging/windows/Assets/*.png`: Store tiles at their real sizes (50, 44, 150, 310x150) from `Resources/AppIcon.png`. Before, the 1024 px icon was copied into every slot, which Store validation can reject.
- `desktop/assets/reelbrief.ico` + `.rc`, linked into the exe (Explorer, taskbar, Task Manager icon).

## Not done: decisions and gaps

1. **No Windows recorder.** `Recording isn't available on Windows yet.` Rust `capture.rs` has ffmpeg `ddagrab` + WASAPI command builders that nothing calls; the Qt shell needs a `Recorder` subclass that produces the file contract in `desktop/README.md` ("Recording and sound": two audio tracks titled `Microphone` / `Computer sound`, first-frame wall-clock time). Also missing: global hotkeys (`RegisterHotKey`), click events. See `docs/PLATFORM_PARITY.md` §1–3.
2. **ffmpeg, ffprobe, whisper-cli and the voice model are not in the package.** The Rust engine finds tools on `PATH`, in `%LOCALAPPDATA%\Microsoft\WinGet\Links` and `C:\Program Files\ffmpeg\bin`, not next to the exe. Bundling means: copy them into the MSIX, teach `deps.rs` to look next to `current_exe()`, and check the licences (use an LGPL ffmpeg build, or add the GPL text and source offer to `NOTICE`). The model (~148 MB) is better downloaded on first run. MSIX also redirects writes under `%LOCALAPPDATA%`, so models the app downloads are not visible to other tools.
3. **Placeholders:** `AppxManifest.xml` has `Publisher="CN=REPLACE_WITH_PARTNER_CENTER_PUBLISHER_ID"`, `Identity Name="Vokativ.ReelBrief"` and `PublisherDisplayName` "Vokativ". The licence names Nemanja Grujicic / Vulcanus Holdings Inc.; Partner Center decides the real values.
4. **No command-line alias.** `reelbrief-cli` is in the package but not on the user's `PATH`. A `uap3:AppExecutionAlias` extension in the manifest would fix that.
5. **Signing:** the Store signs the MSIX; local test installs need your own certificate.
