# ReelBrief Cross-Platform Plan: 100% Local on Windows & Linux (Native GUI vs. Tauri Deep Dive)

> **Goal**: Bring **ReelBrief**'s exact zero-cloud, zero-API-fee workflow — screen + microphone + system audio recording, local speech-to-text, multi-offset (`t-6s / t-3s / t-1s / t`) visual diffing, side-by-side before/after PNG stitching, and AI-agent-ready `FEEDBACK.md` output — to **Windows 11** and **Linux (Wayland & X11)** while keeping the macOS native Swift app fast and first-class.

---

## 1. The Key Architectural Insight: ReelBrief's Real UI Surface

Before picking a cross-platform GUI stack, look closely at what **ReelBrief** actually renders:
- **95% of the time, ReelBrief has ZERO open windows.** It lives silently in the system tray / menu bar with a live status icon (`Idle`, `🔴 01:23`, `⏳ Processing…`) and a native right-click/click context menu.
- **5% of the time**, it opens **only two small, transient windows**:
  1. **Welcome / Setup Guide** (plain-English overview + permission/model status)
  2. **3-Option Recording Chooser** (select mode, save folder, capture source → Start)

**Why this changes the GUI decision dramatically:**
Shipping a browser engine (Electron) — or even a system WebView (Tauri v2's WebView2 / WebKitGTK) — for an app that spends 95% of its life with **no open window** introduces WebView memory overhead, Linux Wayland/NVIDIA rendering bugs, and a separate JS/TS/Vite frontend build pipeline just to render two tiny dialogs.

---

## 2. Deep Re-Evaluation: Native GUI Stacks vs. Tauri v2 (2026)

We evaluated **four concrete architectures** for Windows 11 and Linux, all sharing one OS-agnostic Rust post-processing engine (`reelbrief-core`):

| Dimension | 1. **100% Pure Rust (`reelbrief-core` + `iced` or `Slint` + Native OS Tray)** | 2. **Shared Rust `reelbrief-core` + Pure Native OS Shells** *(Win32/WinUI3 + GTK4/libadwaita)* | 3. **Tauri v2** *(WebView2 on Win / WebKitGTK on Linux)* | 4. **Qt 6 (C++/QML or `cxx-qt`) + `reelbrief-core` FFI** |
| :--- | :--- | :--- | :--- | :--- |
| **Idle RAM (Tray-Only, No Window)** | **~5 – 15 MB** *(window dropped when closed; only `tray-icon` / `ksni` resident)* | **Win32: ~3 – 10 MB** / **GTK4: ~15 – 25 MB** *(WinUI 3 is ~100–150 MB — avoid!)* | **~40 – 100 MB** *(WebView2/WebKitGTK runtime; lower only if WebView is destroyed on close, causing open lag)* | **~30 – 50 MB** |
| **App Binary Size (excl. `ffmpeg`)** | **~8 – 15 MB** single native executable | **Win32: ~1 – 4 MB** / **GTK4: ~5 – 10 MB** (uses system GTK4) | **~12 – 20 MB** *(depends on system WebView2 / WebKitGTK)* | **~15 – 30 MB** (bundled QtCore/Gui/Widgets DLLs) |
| **Linux Wayland & NVIDIA Reliability** | **High** (`iced` supports `wgpu` + `tiny-skia` software fallback; `Slint` uses FemtoVG/Skia/software — **zero WebKitGTK DMA-BUF crashes**) | **Best** (`gtk4-rs` / `relm4` + `libadwaita` is native Wayland + `xdg-desktop-portal` first-class) | **Pain Point**: WebKitGTK DMA-BUF renderer frequently causes blank windows or Wayland Error 71 crashes on NVIDIA unless forcing `WEBKIT_DISABLE_DMABUF_RENDERER=1` | **Good** (mature Wayland QPA plugin, occasional fractional-scaling quirks) |
| **Native Look & Feel** | **Very Good** (native OS tray menu via `tray-icon`/`ksni`; clean custom dark/light dialogs) | **100% Native** (authentic OS controls, fonts, DPI, accessibility) | Web-styled dialogs (easy CSS polish, feels slightly webby on Linux) | Good on KDE/Windows; feels slightly non-native on GNOME |
| **Codebase & Maintenance Cost** | **Lowest** — **1 language (Rust)**, 1 build system (`cargo`), 0 JS/Node, 0 CMake | **High** — 3 separate UI codebases (Swift/AppKit + Win32/C# + GTK4) | **Medium** — Rust backend + JS/TS/HTML/CSS (`npm`/`vite`) toolchain | **Medium-High** — Rust core + C++/QML UI + FFI boundary + CMake |
| **Licensing** | **`iced`: MIT** (100% permissive) · **`Slint`**: GPLv3 or Royalty-Free commercial (with attribution) | **MIT / Apache-2.0** (Win32 / `gtk4-rs` / `relm4`) | **MIT / Apache-2.0** | **LGPLv3** (must dynamically link Qt DLLs/SOs so users can swap them) |

### Key Platform-Specific Findings (2026)

1. **Why NOT WinUI 3 on Windows**: Even with Native AOT trimming, a WinUI 3 tray app consumes **100–150+ MB idle RAM** and **30–50+ MB** binary size because the XAML composition engine stays loaded. By contrast, a pure Win32 tray shell (`Shell_NotifyIconW` via `tray-icon` or `windows-rs`) uses **3–10 MB RAM** and starts in `< 0.1s`.
2. **Why Tauri v2 Hurts on Linux Wayland**: In 2025–2026, Tauri v2 apps on Linux Wayland + NVIDIA proprietary drivers still hit WebKitGTK DMA-BUF framebuffer failures (white/blank windows or Wayland Error 71 crashes), requiring `WEBKIT_DISABLE_DMABUF_RENDERER=1` workarounds. That's a poor trade-off when ReelBrief only has two small modal dialogs.
3. **Why Pure Rust (`iced` or `Slint` + `tray-icon` / `ksni`) Shines for ReelBrief**:
   - **Native tray menus** (`tray-icon` on Windows Win32 `Shell_NotifyIconW`, `ksni` D-Bus StatusNotifierItem on Linux Wayland/X11) give a **100% native OS context menu** where users spend 95% of their time.
   - The **two transient windows** (Setup Guide & 3-Option Recording Chooser) are spawned only when clicked and completely dropped when closed — keeping idle RAM around **~5–15 MB**!
   - **Zero WebView, zero Node/npm toolchain, zero C++/CMake FFI, zero LGPLv3 dynamic-linking headaches** (especially with `iced`, which is pure MIT).

---

## 3. Recommended Architecture: Shared Rust `reelbrief-core` + Pure Rust Tray App (GUI toolkit pending a spike)

Keep today's native macOS Swift/AppKit app (`ReelBrief.app`) shipping cleanly, while building a single **100% Rust workspace** for **Windows 11**, **Linux**, and the cross-platform CLI.

> **GUI toolkit: undecided.** `iced`, `Slint` and the native shells in §2 are all still candidates. The choice waits for a short spike ([LINUX_WINDOWS_FEASIBILITY.md](LINUX_WINDOWS_FEASIBILITY.md), decision 6). Wherever this document says `iced`, read "the toolkit the spike picks". The native tray (`tray-icon` on Windows, `ksni` on Linux) does not depend on that choice.

**What exists today vs. what is planned** (`cross-platform/`):

```text
cross-platform/
├── Cargo.toml                  # Rust workspace (zero JS/Node, zero WebView)
├── crates/
│   ├── reelbrief-core/         # EXISTS: OS-agnostic engine
│   │   ├── lib.rs
│   │   ├── media.rs            # ffmpeg: 16kHz WAV, thumbnail scan, frame extraction
│   │   ├── diff.rs             # visual diff on 160x90 thumbnails
│   │   ├── render.rs           # side-by-side before/after PNGs, built-in bitmap font
│   │   ├── whisper.rs          # external whisper-cli (embedded whisper-rs: PLANNED)
│   │   ├── models.rs           # voice model location
│   │   ├── deps.rs             # doctor: find ffmpeg / whisper-cli / adb / scrcpy
│   │   ├── planner.rs, segmenter.rs, timeline.rs, logs.rs, subtitles.rs
│   │   ├── report.rs           # FEEDBACK.md, transcript, session.json, latest pointer
│   │   └── capture.rs          # recorder command builders; nothing calls them yet
│   ├── reelbrief-cli/          # EXISTS: binary `reelbrief-cli` (Win/Linux/macOS)
│   ├── reelbrief-capture/      # PLANNED: backends that actually record
│   │   ├── windows.rs          # Windows.Graphics.Capture (WGC) + WASAPI loopback/mic
│   │   ├── linux_wayland.rs    # xdg-desktop-portal (ashpd 0.14.3) + PipeWire
│   │   └── linux_x11.rs        # x11grab + PipeWire/PulseAudio fallback
│   └── reelbrief-desktop/      # PLANNED: tray-first desktop app (Windows & Linux)
│       ├── tray.rs             # Native OS tray: `tray-icon` (Win32) / `ksni` (Linux SNI)
│       ├── hotkey.rs           # Win32 RegisterHotKey / Linux Portal GlobalShortcuts
│       └── windows/            # On-demand dialogs (toolkit TBD; dropped when closed)
│           ├── welcome.rs      # Plain-English Setup & How-to-Use window
│           └── chooser.rs      # 3-Mode Recording Chooser (Desktop default)
```

> **Alternative if Ultra-Native GNOME/Win11 Fidelity Becomes Priority #1 Later**: Because `reelbrief-core` and the capture code are decoupled from the UI, you can use thin OS-native shells (`relm4`/`gtk4-rs` + `libadwaita` on Linux, pure Win32 on Windows) at any point without touching capture or processing code.

---

## 4. Screen + Mic + System Audio Capture per OS

### Windows 11 (and Windows 10 1903+)

| Layer | Primary Native Approach | Fallback Approach |
| :--- | :--- | :--- |
| **Screen Video** | **Windows.Graphics.Capture (WGC)** via `windows-capture` / `windows` crate (hardware-accelerated DXGI, per-monitor + cursor, no yellow border on Win11 22H2+ via `IsBorderRequired = false`) | `ffmpeg` `-f lavfi -i ddagrab=output_idx=0:framerate=30` (DXGI Desktop Duplication) or `gdigrab` |
| **System Audio** | **WASAPI Loopback** (`AUDCLNT_STREAMFLAGS_LOOPBACK` via `wasapi` / `cpal`) | `ffmpeg` `-f wasapi` / `dshow` loopback |
| **Microphone** | **WASAPI Capture** (`cpal` default input device) | `ffmpeg` `-f dshow -i audio="<Mic Name>"` |
| **Muxing** | Hardware H.264 (`Media Foundation` or piped to bundled `ffmpeg` `-c:v h264_mf` / `libx264 -preset ultrafast`) + AAC audio into temp `.mp4` | Direct `ffmpeg` single-process capture + mux |

- **Dual-stream audio tip**: Recording mic on audio track 0 and system audio on track 1 lets `reelbrief-core` feed **only the speaker's mic** to Whisper for cleaner transcription while preserving system audio in the kept `.mp4`.
- **Permissions & Hotkeys**: Works in standard user space (no admin/UAC prompt). Global shortcut (`Ctrl+Shift+9`) uses Win32 `RegisterHotKey` (`global-hotkey` crate).

### Linux (Wayland Primary + X11 Fallback)

| Environment | Screen Capture | Audio Capture (Mic + System) | Notes |
| :--- | :--- | :--- | :--- |
| **Wayland** (`$XDG_SESSION_TYPE == "wayland"`) | **`xdg-desktop-portal` ScreenCast** via **`ashpd` (`0.14.3`)** → PipeWire node ID, recorded via GStreamer (`pipewiresrc ! videoconvert ! x264enc/vaapih264enc ! mp4mux`) or `ffmpeg` | **PipeWire** (default mic + default sink `.monitor` for system audio) | Pass `persist_mode = PersistMode::ExplicitlyRevoked` so the user approves screen access once, not every take. |
| **X11** (`$XDG_SESSION_TYPE == "x11"`) | **`ffmpeg` `x11grab`** (`-f x11grab -framerate 30 -video_size WxH -i :0.0+X,Y`) | **PipeWire-Pulse / PulseAudio** (`-f pulse -i default` + `<sink>.monitor`) | Detect monitor geometry via `xrandr --listmonitors`. |

- **Linux Global Hotkey**: Use **`xdg-desktop-portal` GlobalShortcuts** via `ashpd::desktop::global_shortcuts` (KDE Plasma 5.27+/6, Hyprland, GNOME 48+), falling back to X11 `XGrabKey` (`global-hotkey` crate) plus a CLI trigger (`reelbrief-desktop --toggle`) bindable in any desktop environment's keyboard settings.
- **Linux System Tray**: **`ksni`** (pure Rust D-Bus StatusNotifierItem) works reliably across GNOME (with AppIndicator), KDE Plasma, Sway/Waybar, and XFCE without pulling in GTK3/WebKitGTK.

---

## 5. 100% Local Transcription & Hardware Acceleration

Today `reelbrief-core` runs the external **`whisper-cli`** (`whisper.rs`). The plan is to embed **`whisper-rs` (`0.15.1`)** (direct Rust bindings to `whisper.cpp`) to remove the install step, keeping `whisper-cli` as a fallback for power users. The table below is the target for the embedded build.

| OS | Primary GPU Backend | Fallback Backend | Expected Speed (`ggml-base.en.bin`, 60s audio) |
| :--- | :--- | :--- | :--- |
| **macOS (Apple Silicon)** | **Metal** (built-in) | Accelerate / CPU NEON | ~1.5 – 3s |
| **Windows 11** | **Vulkan** *(works out-of-the-box on NVIDIA, AMD, and Intel Arc/iGPU — zero CUDA toolkit needed)* | **CUDA** (optional build) → **CPU AVX2/OpenMP** | ~2 – 4s (Vulkan/CUDA), ~8 – 15s (CPU) |
| **Linux** | **Vulkan** *(universal across AMD RADV, Intel ANV, NVIDIA)* | **CUDA** / **ROCm** → **CPU AVX2** | ~2 – 4s (Vulkan/CUDA), ~8 – 15s (CPU) |

### Model Storage Locations (`directories` crate)
- **Windows**: `%LOCALAPPDATA%\ReelBrief\models\ggml-base.en.bin`
- **Linux**: `$XDG_DATA_HOME/reelbrief/models/ggml-base.en.bin` (`~/.local/share/reelbrief/models/`)
- **macOS**: `~/Library/Application Support/ReelBrief/models/ggml-base.en.bin`

---

## 6. Cross-Platform Visual Diff & Side-by-Side Stitching

`reelbrief-core` does this today in pure Rust, with ffmpeg doing the video decoding:
- **Frame & Audio Extraction** (system `ffmpeg`; a bundled LGPL sidecar is planned):
  - Audio: `ffmpeg -y -i <input.mp4> -vn -acodec pcm_s16le -ar 16000 -ac 1 <audio.wav>`
  - Thumbnail scan: one ffmpeg pass (`fps` + `scale` filters) decodes the video once and keeps a **160×90** RGB thumbnail every fraction of a second (`media.rs`).
  - Full-size frames for the before/after shots are pulled with `ffmpeg -y -ss <sec> -i <input.mp4> -frames:v 1 -c:v png <frame.png>`.
- **Visual Diff** (`diff.rs`, no image crate):
  - Each 160×90 thumbnail is turned into brightness + colorfulness values and compared in a grid, so the changed screen area can be boxed. Taskbar/menu-bar strips are ignored so clock ticks never trigger a change. Mirrors the macOS `ImageDiff`.
- **Side-by-Side Before/After PNG** (`render.rs`):
  - Labels (`BEFORE · 00:08` | `AFTER · 00:14`) are drawn with a small **built-in 5×7 bitmap font** (uppercase only, no font file needed). Bundling a small open font is a planned polish item (see [PLATFORM_PARITY.md](PLATFORM_PARITY.md) 4.6).
- **Cross-Platform `feedback/latest` Pointer**:
  - **Linux / macOS**: Atomic symlink `feedback/latest -> <session-folder>`.
  - **Windows**: **Directory Junction** (`junction` crate — works with **zero Admin or Developer Mode privileges**, unlike Windows symlinks!) plus a `feedback/LATEST.txt` fallback.

---

## 7. Packaging, Signing & Phased Implementation Roadmap

### Distribution Format
- **Windows**: **Microsoft Store MSIX only** (decision 2026-12-07, see [SIGNING_AND_DISTRIBUTION.md](SIGNING_AND_DISTRIBUTION.md)), bundling `reelbrief.exe` + the CLI; the Store signs it.
- **Linux**: native `.deb` / `.rpm` / AUR, plus `.AppImage` — no Flatpak (decision in [LINUX_PACKAGING.md](LINUX_PACKAGING.md)).

### Phased Rollout

| Phase | Deliverable | Scope & Verification |
| :--- | :--- | :--- |
| **Phase 1: Shared `reelbrief-core` + CLI** *(1–2 weeks)* | Cross-platform `reelbrief-cli` binary (Rust) | `ffmpeg` WAV/frame extraction, external `whisper-cli` (embedded `whisper-rs` with Vulkan/CPU is planned, not built), pure-Rust visual diff + side-by-side PNG stitcher, `FEEDBACK.md` / `session.json` writer, and unit tests matching macOS `FeedbackCoreTests`. Usable immediately on Windows & Linux with any `.mp4`. |
| **Phase 2: Windows 11 Native Tray App** *(2 weeks)* | Microsoft Store MSIX | Native WGC screen capture + WASAPI loopback & mic, Win32 tray icon (`tray-icon`, ~5–15 MB idle RAM), `Ctrl+Shift+9` hotkey, on-demand Welcome & 3-Mode Chooser windows (toolkit decided by the spike), auto-download `ggml-base.en.bin`, Directory Junction for `feedback/latest`. |
| **Phase 3: Linux Wayland + X11 Tray App** *(2 weeks)* | Native `.deb` / `.rpm` / AUR packages (+ `.AppImage`), no Flatpak | `ashpd` (`xdg-desktop-portal` ScreenCast + PipeWire) on Wayland, `x11grab` + PulseAudio/PipeWire fallback on X11, `ksni` native SNI tray, dialogs in the toolkit chosen by the spike (see §3) tested on Ubuntu GNOME & Fedora KDE Plasma (including NVIDIA Wayland). |
| **Phase 4: Unified CI Releases** *(1 week)* | GitHub Actions release matrix | Tagged builds producing macOS `.dmg` (Swift), Windows `.msix` for Store submission (Rust), and Linux `.AppImage` / `.deb` (Rust) with SHA-256 checksums. |
