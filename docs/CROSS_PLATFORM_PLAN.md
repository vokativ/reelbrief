# ReelBrief Cross-Platform Plan: 100% Local on Windows & Linux

> **Goal**: Bring **ReelBrief**'s exact zero-cloud, zero-API-fee workflow — screen + microphone + system audio recording, local speech-to-text, multi-offset (`t-6s / t-3s / t-1s / t`) visual diffing, side-by-side before/after PNG stitching, and AI-agent-ready `FEEDBACK.md` output — to **Windows 11** and **Linux (Wayland & X11)** while keeping the macOS native Swift app fast and first-class.

---

## 1. Architecture Comparison & Recommendation

| Option | Binary Size & RAM | Native OS Capture Access | Shared Processing Engine | Tray / Hotkey UX | Verdict |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Tauri v2 + Shared Rust `reelbrief-core`** | ~12–20 MB app, low idle RAM (~25–40 MB) | Direct Rust FFI to WinRT (`windows-capture`), Linux portals (`ashpd` + PipeWire), and `whisper-rs` | **Yes** — single Rust library powers CLI + Windows + Linux (and optionally macOS) | Native system tray (`tauri::tray`) + `tauri-plugin-global-shortcut` | **Recommended** |
| **Electron + Node/C++ addons** | ~150–200 MB app, high idle RAM (~150+ MB) | Requires fragile native N-API bindings or shelling out to `ffmpeg` for everything | Harder to share cleanly with native CLI | Mature tray, heavy runtime footprint | Too heavy for an always-on tray utility |
| **Python (PySide6 / Qt + CLI)** | ~80–120 MB bundled (PyInstaller/Nuitka) | Good CLI wrapping, weaker native WGC/PipeWire integration | Easy prototyping, slower image diffing without NumPy/Pillow bloat | Acceptable tray, awkward signing/notarization | Good for prototypes only |

### Recommended Architecture: Workspace with Shared `reelbrief-core` (Rust)

Keep today's native macOS Swift app (`ReelBrief.app`) shipping cleanly, while introducing a Rust workspace that powers **Windows**, **Linux**, and a unified cross-platform CLI (`reelbrief-process`):

```text
reelbrief-cross/
├── Cargo.toml                  # Rust workspace
├── crates/
│   ├── reelbrief-core/         # 100% OS-agnostic post-processing engine
│   │   ├── whisper.rs          # whisper-rs (0.15.1) OR managed whisper-cli fallback
│   │   ├── frames.rs           # Bundled/system ffmpeg frame + 16kHz WAV extractor
│   │   ├── diff_stitch.rs      # Pure-Rust downsampled grid diff + side-by-side PNG stitcher
│   │   ├── report.rs           # FEEDBACK.md, transcript.md, session.json, latest pointer
│   │   └── models.rs           # ggml-base.en.bin downloader + SHA256 verifier
│   ├── reelbrief-capture/      # OS-specific screen + mic + system audio backends
│   │   ├── windows.rs          # Windows.Graphics.Capture (WGC) + WASAPI loopback/mic
│   │   ├── linux_wayland.rs    # xdg-desktop-portal (ashpd 0.14.3) + PipeWire
│   │   └── linux_x11.rs        # x11grab + PipeWire/PulseAudio fallback
│   └── reelbrief-cli/          # Standalone `reelbrief-process` binary (Win/Linux/macOS)
└── apps/
    └── desktop-tauri/          # Tauri v2 (2.x) tray-first app (Windows & Linux)
        ├── src-tauri/          # Tray menu, global shortcut, recording state machine
        └── src/                # Lightweight HTML/TS modal for Welcome, Mode Picker & Settings
```

**Why this works cleanly:**
- **Zero duplicated business logic**: Moment coalescing, `t-6s / t-3s / t-1s / t` frame selection, visual diff thresholds (`low` / `medium` / `high`), side-by-side PNG headers, and `FEEDBACK.md` schema live in one tested crate (`reelbrief-core`) that produces byte-compatible output with macOS `FeedbackCore`.
- **Optional future macOS unification**: macOS can keep its ultra-lightweight Swift/AppKit shell (`ScreenCaptureKit` + `NSStatusItem`) indefinitely, or optionally call `reelbrief-core` via UniFFI / CLI later without touching the UI.

---

## 2. Screen + Mic + System Audio Capture per OS

### Windows 11 (and Windows 10 1903+)

| Layer | Primary Native Approach | Fallback Approach |
| :--- | :--- | :--- |
| **Screen Video** | **Windows.Graphics.Capture (WGC)** via `windows-capture` / `windows` Rust crate (hardware-accelerated DXGI, supports per-monitor & cursor capture, zero yellow border on Win11 22H2+ via `IsBorderRequired = false`) | `ffmpeg` with `-f lavfi -i ddagrab=output_idx=0:framerate=30` (DXGI Desktop Duplication, GPU-accelerated) or `gdigrab` |
| **System Audio** | **WASAPI Loopback** (`AUDCLNT_STREAMFLAGS_LOOPBACK` via `wasapi` / `cpal` crate) | `ffmpeg` `-f wasapi` (or `dshow` loopback) |
| **Microphone** | **WASAPI Capture** (`cpal` default input device) | `ffmpeg` `-f dshow -i audio="<Mic Name>"` |
| **Muxing** | Encode H.264 (`Media Foundation` hardware encoder or piped to bundled `ffmpeg` `-c:v h264_mf` / `libx264 -preset ultrafast`) + AAC audio mix into temp `.mp4` | Direct `ffmpeg` single-process capture + mux |

**Key Windows Details:**
- **Dual-track or mixed audio**: Mix mic + system audio into a clean stereo/mono AAC track in the `.mp4` (or keep mic on track 0 so Whisper transcribes the speaker cleanly even when system audio is playing!).
  - *Pro tip*: Recording mic as a dedicated audio stream (`-map 0:v -map 1:a -map 2:a`) lets `reelbrief-core` feed **only the mic stream** to Whisper for cleaner transcription while preserving system audio in the kept `.mp4`!
- **Permissions**: No scary elevation/UAC needed; WGC and WASAPI work in standard user space.
- **Global Hotkey**: `tauri-plugin-global-shortcut` wraps Win32 `RegisterHotKey` (`Ctrl+Shift+9` default on Windows/Linux, matching `Cmd+Shift+9` on macOS).

### Linux (Wayland Primary + X11 Fallback)

Linux display servers split cleanly into **Wayland** (default on Ubuntu, Fedora, GNOME, KDE Plasma 6) and **X11**:

| Environment | Screen Capture | Audio Capture (Mic + System) | Notes |
| :--- | :--- | :--- | :--- |
| **Wayland** (`$XDG_SESSION_TYPE == "wayland"`) | **`xdg-desktop-portal` ScreenCast** via **`ashpd` (`0.14.3`)** → yields a **PipeWire** node ID, recorded via GStreamer (`pipewiresrc ! videoconvert ! x264enc/vaapih264enc ! mp4mux`) or `ffmpeg` | **PipeWire** (`pw-record` / GStreamer `pipewiresrc` targeting default mic + default sink `.monitor` for system audio) | Portal shows the native OS monitor/window picker once; pass `persist_mode = PersistMode::ExplicitlyRevoked` so the user doesn't re-approve every recording! |
| **X11** (`$XDG_SESSION_TYPE == "x11"`) | **`ffmpeg` `x11grab`** (`-f x11grab -framerate 30 -video_size WxH -i :0.0+X,Y`) | **PipeWire-Pulse / PulseAudio** (`-f pulse -i default` for mic + `-f pulse -i <sink>.monitor` for system audio) | Detect monitor geometry via `xrandr --listmonitors` |

**Linux Global Hotkey Caveat (Wayland):**
- Wayland intentionally restricts arbitrary background keylogging. Use **`xdg-desktop-portal` GlobalShortcuts** via `ashpd::desktop::global_shortcuts` (supported on KDE Plasma 5.27+/6, Hyprland, GNOME 48+) with a clean fallback to X11 `XGrabKey` (via `tauri-plugin-global-shortcut`) and a CLI trigger (`reelbrief-cli toggle-recording`) that users can bind in any DE's keyboard settings.

**Linux System Tray:**
- Tauri v2 uses `libayatana-appindicator3` / StatusNotifierItem (SNI), which works across GNOME (with AppIndicator extension), KDE Plasma, Sway/Waybar, and XFCE.

---

## 3. 100% Local Transcription & Hardware Acceleration

`reelbrief-core` embeds **`whisper-rs` (`0.15.1`)** (direct Rust bindings to `whisper.cpp`), eliminating external `whisper-cli` install friction while keeping a `whisper-cli` fallback option for power users.

### GPU Acceleration Matrix

| OS | Primary GPU Backend | Fallback Backend | Expected Speed (`ggml-base.en.bin`, 60s audio) |
| :--- | :--- | :--- | :--- |
| **macOS (Apple Silicon)** | **Metal** (built-in) | Accelerate / CPU NEON | ~1.5–3s |
| **Windows 11** | **Vulkan** (works on NVIDIA, AMD, and Intel Arc/iGPU with zero CUDA toolkit install!) | **CUDA** (optional build for NVIDIA) → **CPU AVX2/OpenMP** | ~2–4s (Vulkan/CUDA), ~8–15s (CPU) |
| **Linux** | **Vulkan** (universal across AMD RADV, Intel ANV, NVIDIA) | **CUDA** / **ROCm** → **CPU AVX2** | ~2–4s (Vulkan/CUDA), ~8–15s (CPU) |

**Why Vulkan is the #1 default for Windows & Linux builds:**
- Unlike CUDA (which requires gigabytes of NVIDIA runtime DLLs and only works on NVIDIA cards), `whisper.cpp`'s **Vulkan** backend runs locally on almost every modern Windows/Linux GPU (NVIDIA, AMD, Intel integrated) out of the box, and gracefully falls back to multi-threaded AVX2 CPU if no Vulkan ICD is present.

### Model Management & First-Run UX
- **Default model**: `ggml-base.en.bin` (~141 MB, downloaded on first run from Hugging Face with progress bar + SHA-256 verification).
- **Model directory** (using `directories` crate):
  - **Windows**: `%LOCALAPPDATA%\ReelBrief\models\`
  - **Linux**: `$XDG_DATA_HOME/reelbrief/models/` (default `~/.local/share/reelbrief/models/`)
  - **macOS**: `~/Library/Application Support/ReelBrief/models/`
- **Optional model switcher** (future): Allow choosing `tiny.en` (75 MB, ultra-fast CPU), `base.en` (141 MB, default), or `small.en` / `large-v3-turbo` for multilingual or noisy-room accuracy.

---

## 4. Cross-Platform Visual Diff & Side-by-Side Stitching

Replace macOS-only `CoreGraphics` in `reelbrief-core` with 100% pure Rust crates (zero OS graphics dependencies):

- **Frame Extraction**: Call bundled or system `ffmpeg`:
  - Audio: `ffmpeg -y -i <input.mp4> -vn -acodec pcm_s16le -ar 16000 -ac 1 <audio.wav>`
  - Candidate frames (`t-6s`, `t-3s`, `t-1s`, `t`, clamped to `[0, duration - 0.05]`):
    `ffmpeg -y -ss <sec> -i <input.mp4> -frames:v 1 -c:v png <frame.png>`
- **Visual Diff (`image` crate)**:
  - Downsample candidate PNGs to `320×180` grayscale/luma (`image::imageops::resize(..., FilterType::Triangle)`).
  - Divide into an `8×6` (or `16×9`) tile grid; compute both **overall mean absolute pixel diff** and **peak tile diff** (ignoring top/bottom OS taskbar/menu-bar strips by 5% if needed so clock ticks don't false-trigger).
  - Apply identical sensitivity presets (`Low`, `Medium`, `High`) so behavior matches macOS.
  - Deduplicate static consecutive moments against the previous saved frame.
- **Side-by-Side Before/After PNG Stitcher (`image` + `imageproc` + `ab_glyph`)**:
  - Allocate canvas `(before.width + after.width + divider_px) × (max_height + header_bar_px)`.
  - Draw dark charcoal header bar (`#18181B`) with crisp embedded sans-serif font (`Inter` or `JetBrains Mono` bundled via `include_bytes!`) rendering `BEFORE · 00:08 (t-6s)` and `AFTER · 00:14 (t)`.
  - Blit both full-resolution frames side-by-side and encode lossless PNG.
- **Cross-Platform `latest` Pointer**:
  - **Linux / macOS**: Atomic symlink `feedback/latest -> <session-folder>`.
  - **Windows**: Prefer a **Directory Junction** (`junction` crate — requires **no Developer Mode or Admin privileges**, unlike Windows symlinks!) plus a `feedback/LATEST.txt` fallback file containing the folder name.

---

## 5. Packaging, Signing & Phased Implementation Roadmap

### Bundled Dependencies & Distribution
- **Bundled `ffmpeg` sidecar**: Tauri v2's `externalBin` bundles a static LGPL-compatible `ffmpeg` + `ffprobe` binary per platform (or auto-detects system `ffmpeg` on Linux) so non-technical users never touch a terminal.
- **Packaging**:
  - **Windows**: `.msi` / NSIS `.exe` installer via `tauri build` (Authenticode code signing via Azure Trusted Signing or EV cert when publicly distributed).
  - **Linux**: `.AppImage` (universal), `.deb` (Ubuntu/Debian), and `.rpm` / Flatpak (with `org.freedesktop.portal.ScreenCast` permission).

### Phased Implementation Roadmap

| Phase | Deliverable | Scope & Verification |
| :--- | :--- | :--- |
| **Phase 1: Shared `reelbrief-core` + CLI** *(1–2 weeks)* | Cross-platform `reelbrief-process` binary (Rust) | Implements `ffmpeg` WAV/frame extraction, `whisper-rs` (Vulkan/CPU), pure-Rust visual diff + side-by-side PNG stitcher, `FEEDBACK.md` / `session.json` writer, and unit tests matching macOS `FeedbackCoreTests`. Usable immediately on Windows & Linux with any `.mp4`! |
| **Phase 2: Windows 11 Tray App** *(2 weeks)* | Tauri v2 `.msi` / `.exe` installer | Native WGC screen capture + WASAPI loopback & mic, system tray icon states (`Idle` / `Recording 00:42` / `Processing`), `Ctrl+Shift+9` hotkey, Welcome & 3-mode picker UI, auto-download `ggml-base.en.bin`, Directory Junction for `feedback/latest`. |
| **Phase 3: Linux Wayland + X11 Tray App** *(2 weeks)* | `.AppImage` + `.deb` packages | `ashpd` (`xdg-desktop-portal` ScreenCast + PipeWire) for Wayland, `x11grab` + PulseAudio/PipeWire fallback for X11, GlobalShortcuts portal + CLI toggle, tested on Ubuntu GNOME & Fedora KDE Plasma. |
| **Phase 4: Unified Releases & Auto-Updater** *(1 week)* | GitHub Actions CI matrix | Automated builds for macOS (Swift `.dmg`), Windows (`.msi`), and Linux (`.AppImage` / `.deb`) on tagged releases, plus Tauri updater manifest. |
