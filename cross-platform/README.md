# ReelBrief Cross-Platform Engine (Windows, Linux & macOS)

One local Rust engine. Zero cloud uploads. Zero WebView overhead.

Turn any screen or phone recording into timestamped feedback notes, side-by-side **BEFORE | AFTER** screenshots, and synced mobile device logs.

---

## What You Need

1. **Rust toolchain** (`cargo` and `rustc` 1.78+): [rustup.rs](https://rustup.rs)
2. **`ffmpeg` and `ffprobe`** in your `PATH`:
   - **Windows**: `winget install Gyan.FFmpeg`
   - **Ubuntu / Debian**: `sudo apt install ffmpeg`
   - **Fedora**: `sudo dnf install ffmpeg`
3. **Local `whisper-cli`** (`whisper.cpp`) and a GGML model (`ggml-base.en.bin`, ~148 MB):
   - **Windows**: Download `whisper-cli.exe` (Vulkan or CPU build) from [whisper.cpp releases](https://github.com/ggml-org/whisper.cpp/releases) and place `ggml-base.en.bin` in `%LOCALAPPDATA%\ReelBrief\models\`.
   - **Linux**: Build or install `whisper-cli` (Vulkan, OpenVINO, or CPU) and place `ggml-base.en.bin` in `~/.local/share/reelbrief/models/`.

---

## Build & Test

```bash
cd cross-platform
cargo test
cargo build --release
```

Your binary is ready at `target/release/reelbrief-cli` (`reelbrief-cli.exe` on Windows).

---

## Run

### Check Your Setup (`doctor`)

```bash
reelbrief-cli doctor
```

Shows which local tools are installed, which are missing, the exact command for your OS, and a ready-to-paste AI agent prompt.

### Desktop Recording

```bash
reelbrief-cli recording.mp4 --project /path/to/your/repo
```

### Mobile Recording (Separate Mic + Synced Logs)

```bash
reelbrief-cli phone.mp4 \
  --project /path/to/your/repo \
  --audio mic.wav \
  --logs logcat.txt \
  --sensitivity medium \
  --keep-video
```

### Flags

| Flag | What it does |
| :--- | :--- |
| `--project <dir>` | Target repo where `feedback/<session>/` and `feedback/latest` are saved. |
| `--audio <wav>` | Use a separate microphone track for speech-to-text. |
| `--logs <file>` | Attach synced Android (`adb logcat -v epoch,usec`) or iOS (`ndjson`) logs. |
| `--log-format android\|ios` | Override automatic log format detection. |
| `--start-epoch <sec>` | Recording start time (Unix epoch seconds) for exact log alignment. |
| `--sensitivity low\|medium\|high` | Visual diff threshold for before/after stitching (default: `medium`). |
| `--keep-video` | Copy the video to `feedback/<session>/recording.mp4`. |
| `--model <path>` | Use a custom `whisper.cpp` GGML model file. |

---

## Hardware Acceleration

`reelbrief-core` picks the best local backend automatically:

- **Windows**: OpenVINO (if `OPENVINO_DIR` is set) → Vulkan → DirectML → CPU.
- **Linux**: OpenVINO (if `OPENVINO_DIR` is set) → Vulkan (`/dev/dri`) → CPU.
- **macOS**: CoreML / Metal.

Override anytime with `REELBRIEF_WHISPER_BACKEND=vulkan|openvino|directml|coreml|cpu`.

---

## Packaging for Distribution

### Windows (Microsoft Store MSIX)

1. Put your Partner Center Publisher ID in `packaging/windows/AppxManifest.xml` (or pass `-Publisher`).
2. Run PowerShell from `cross-platform/`:
   ```powershell
   .\packaging\windows\build-msix.ps1 -Version "0.1.0.0" -Publisher "CN=YOUR-PUBLISHER-ID"
   ```
3. Upload `dist/ReelBrief-0.1.0.0-x64.msix` to Microsoft Partner Center.

### Linux (`.deb`, `.rpm`, `.AppImage` + `zsync`, AUR & COPR)

- **Debian / Ubuntu (`.deb`)**:
  ```bash
  cargo install cargo-deb
  cargo deb -p reelbrief-cli
  ```
- **Fedora / RHEL / openSUSE (`.rpm`)**:
  ```bash
  cargo install cargo-generate-rpm
  cargo build --release -p reelbrief-cli
  cargo generate-rpm -p crates/reelbrief-cli
  ```
  A full Fedora/COPR spec is also ready at `packaging/linux/reelbrief.spec`.
- **Portable AppImage with `zsync` delta updates**:
  ```bash
  ./packaging/linux/build-appimage.sh
  ```
  This outputs both `ReelBrief-<ver>-x86_64.AppImage` and `ReelBrief-<ver>-x86_64.AppImage.zsync` wired to GitHub Releases (`gh-releases-zsync`).
- **Arch Linux (AUR)**: Build from `packaging/linux/PKGBUILD` (`makepkg -si`).
- **Software Centers**: `packaging/linux/com.reelbrief.app.desktop` and `packaging/linux/com.reelbrief.app.metainfo.xml` provide AppStream metadata for GNOME Software, KDE Discover, Flathub, and AppImageHub.

---

## Workspace Layout

- `crates/reelbrief-core` — Pure-Rust visual diffing (`diff.rs`), local Whisper runner (`whisper.rs`), mobile log slicer (`logs.rs`), Hemingway-style report writer (`report.rs`), and OS capture backends (`capture.rs`).
- `crates/reelbrief-cli` — Cross-platform command-line binary (`reelbrief-cli`) with `cargo-deb` and `cargo-generate-rpm` metadata.
- `packaging/windows/` — Microsoft Store MSIX manifest and `build-msix.ps1`.
- `packaging/linux/` — `.desktop`, AppStream `metainfo.xml`, `build-appimage.sh` (`zsync`), `PKGBUILD`, and `reelbrief.spec`.
