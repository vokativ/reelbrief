# Linux & Windows Feasibility

*Analysis 2026-12-07, branch `feature/linux-windows-port` (from `feature/issue-first-briefs`).
Targets: Omarchy (Arch + Hyprland), Ubuntu LTS, Linux Mint, Fedora, vanilla Arch; Windows later.
**[local]** = checked on an Omarchy machine (Hyprland 0.56.2, PipeWire 1.6.12, GStreamer 1.28.9, ffmpeg 9.1, Intel Panther Lake).
**(verify)** = from docs or search, not tested here.*

## Verdict

| | Feasible? | Hard part |
|---|---|---|
| Brief engine (video → FEEDBACK.md) | **Yes, done.** Rust port of the Swift pipeline, CI-tested on Ubuntu and Windows | Model download and bundled Whisper are missing |
| Recording on Linux | **Yes**, but nothing that works exists yet | Wayland needs the ScreenCast portal; H.264 encoders differ per distro |
| Linux app (tray, pill, hotkeys, review) | **Yes on Omarchy, KDE, Mint. Degraded on GNOME** (Ubuntu, Fedora Workstation) | GNOME can't keep the pill on top or hide it from the video |
| Windows app | **Yes, lower risk than Linux.** Every macOS behaviour has a Win32 equivalent | Code signing, WASAPI mic + system-audio mixing |

Linux is not blocked by anything technical. It is a **"same app, three integration levels"** problem:

1. **Full:** Omarchy/Hyprland, KDE Plasma 6. Tray, layer-shell pill, pill hidden from the video, global shortcuts.
2. **Good:** Mint Cinnamon (X11). Tray, always-on-top pill, X11 hotkeys. The pill shows in the video.
3. **Reduced:** GNOME (Ubuntu, Fedora Workstation). The tray needs an extension. The pill is a normal window and shows in the video. Hotkeys need GNOME 48+, else a user-bound shortcut.

## Decisions (2026-12-07)

| # | Question | Decision |
|---|---|---|
| 1 | Which Linux desktop first | **Omarchy/Hyprland**, then KDE, Mint, GNOME |
| 2 | GNOME pill | **Keep the pill** as a normal small window the user places (may show in the video); tray + notification + hotkeys still work |
| 3 | Default shortcuts | **Ctrl+Shift+9 / Ctrl+Shift+8** (same as the Windows plan) |
| 4 | Omarchy shortcut setup | Setup offers a button that **adds the bind to `~/.config/hypr/bindings.lua`** (backup first) |
| 5 | Recorder / video format | **Use the desktop's own fast recorder when it's there**: gpu-screen-recorder on Omarchy (installed by default **[local]**, hardware H.264). Find the equivalent on the other big distros (least hassle for the user, fast). Otherwise portal → GStreamer, **WebM (VP8/VP9) fallback** when no H.264 encoder |
| 6 | GUI toolkit | **Undecided — spike.** Build the tray + pill in competing toolkits on this machine over the next days and compare. Criteria: looks at home on each desktop, easy to maintain |
| 7 | Next steps approved | Recorder spike here · fix the bugs in §6 · commit this doc. **Rust gets installed later** (rustup, user-local, pinned 1.100.1); the spikes wait for it |
| 8 | Android phone mode on Linux | **First release** |
| 9 | Windows distribution | **Microsoft Store (MSIX) only.** Publisher is an individual outside US/Canada (no Azure Artifact Signing); the Store signs for free, no SmartScreen warnings, and MSIX gives toasts an AUMID. No direct `.msi`/`.exe` for now |

### Built-in recorders on the other distros (decision 5 research, 2026-12-07; not tested here)

Only Omarchy ships something like gpu-screen-recorder: one command, mic and system audio, hardware H.264.
The other desktops' built-in recorders save video only, with no sound, or can't be controlled by another app.

| Distro | Built-in recorder | Can ReelBrief drive it? | Audio | gpu-screen-recorder |
|---|---|---|---|---|
| Ubuntu 24.04 / 26.04, Fedora 43/44 (GNOME) | GNOME Shell screencast (`org.gnome.Shell.Screencast` D-Bus) | **Yes, no picker**: `Screencast` / `ScreencastArea` / `StopScreencast`; no caller allowlist (the GNOME 41 restriction covers `Screenshot`, not `Screencast`). Stops if our process exits. The `pipeline` option takes a custom GStreamer string | **None** in the built-in pipeline; add `pulsesrc` branches via `pipeline`, or record audio separately and mux | Ubuntu: only 26.10+ (`gpu-screen-recorder-cli`, universe); Fedora: COPR. Flathub everywhere |
| Fedora KDE / Arch KDE (Plasma 6) | Spectacle | Partly: `spectacle -b -R s -o file.mp4`; no clean headless stop | None before Plasma 6.8; 6.8 adds mic/system audio (CLI flag unconfirmed) | Arch: `extra`; Fedora: COPR/Flathub |
| Mint 22 Cinnamon (X11) | Cinnamon recorder (Ctrl+Alt+Shift+R, VP8 WebM) | **No**: keybinding only, no D-Bus or CLI | None by default | Not in Mint/Ubuntu 24.04 repos; Flathub |
| Vanilla Arch | None | — | — | `extra` |
| Omarchy | gpu-screen-recorder **[local]** | Yes, CLI | Mic + sink monitor | Installed by default |

**What this means for the recorder backends:**
1. **gpu-screen-recorder when installed** (Omarchy, Arch users who have it).
2. **GNOME:** the Shell screencast service gives approve-free video. Audio comes from a `pipeline` with `pulsesrc` branches, or a separate mic/monitor recording muxed afterwards. Spike this before choosing it over the portal path.
3. **KDE and everything else on Wayland:** our own portal → PipeWire → GStreamer path (Spectacle has no audio before 6.8 and no clean stop).
4. **Mint (X11):** our own `x11grab`/`ximagesrc` path; Cinnamon's recorder can't be driven.
5. We don't install or bundle gpu-screen-recorder on other distros. It isn't in their main repos, and pulling in Flathub contradicts the native-package decision.

---

## 1. What exists today vs. what's missing

| Piece | State | Evidence |
|---|---|---|
| Notes, flags, shot planning, diff, render, FEEDBACK.md, subtitles, logs | Ported, ~90–100% parity, ~70 Rust tests | `cross-platform/crates/reelbrief-core/src/*.rs` |
| `reelbrief-cli` (process a video) | Works; `doctor` subcommand | `reelbrief-cli/src/main.rs` |
| Whisper | External `whisper-cli` binary; **no model downloader** → first run fails `ModelNotFound` | `whisper.rs`; no `download` code anywhere in `cross-platform/` |
| Recorder | **None.** `capture.rs` only builds command lines; nothing runs them | `capture.rs`; only `pub mod capture;` references it |
| Tray app, pill, hotkeys, setup, review UI | **None.** No GUI crate, no `iced`/`ksni`/`ashpd` dependency | `cross-platform/Cargo.toml` |
| Live analysis (brief ready at Stop) | macOS only | `LiveSessionAnalyzer.swift` has no Rust counterpart |
| Packaging | `.deb`/`.rpm`/PKGBUILD/AppImage/MSIX of the **CLI only** (`.desktop` has `Terminal=true`) | `cross-platform/packaging/` |
| Distro CI | Install test in containers, never run on GitHub; no desktop session | `.github/workflows/linux-distros.yml`, `docs/LINUX_PACKAGING.md` |

## 2. Linux integration matrix

| | Omarchy (Hyprland) | KDE Plasma 6 (Fedora KDE, Arch) | Mint 22 Cinnamon (X11) | Ubuntu 24.04 (GNOME 46) | Ubuntu 26.04 / Fedora 43–44 (GNOME 49–50) |
|---|---|---|---|---|---|
| **Tray (SNI)** | ✅ **[local]** shell hosts `StatusNotifierWatcher` | ✅ native | ✅ native (XApp) | ✅ Ubuntu AppIndicator extension on by default | ⚠️ Ubuntu 26.04: extension reported broken on GNOME 50 ([#628](https://github.com/ubuntu/gnome-shell-extension-appindicator/issues/628)); Fedora: extension not installed by default |
| **Popover anchored to tray** | ❌ no tray coordinates on Wayland → panel via layer-shell (top-right) | ❌ same → layer-shell | 🟡 position near pointer (X11) | ❌ centred window | ❌ centred window |
| **Pill always on top** | ✅ layer-shell, or window rules `float`+`pin` | ✅ layer-shell | ✅ `_NET_WM_STATE_ABOVE` | ❌ no API | ❌ no API |
| **Pill hidden from video** | ✅ `no_screen_share` rule **[local]** (Omarchy already uses it for 1Password/Bitwarden) | ✅ Plasma 6.6+ `exclude_from_capture` (verify) | ❌ | ❌ | ❌ |
| **Screen capture** | Portal (xdph) or gpu-screen-recorder **[local]** | Portal (xdp-kde) | X11 grab, no prompt | Portal (xdp-gnome) | Portal (xdp-gnome) |
| **Approve screen once** | `restore_token` (xdph, verify) | ✅ (verify) | n/a | ✅ (verify) | ✅ |
| **Global shortcuts** | xdph portal, but the **user** binds the key in Hyprland config; or a `bind` that runs `reelbrief toggle` | ✅ portal, app proposes keys | ✅ XGrabKey | ❌ GNOME 46 has no portal → user adds a custom shortcut running `reelbrief toggle` | ✅ portal (GNOME 48+; on xdp ≥ 1.20 the app must `Registry.Register` its app-id) |
| **Notifications** | ✅ **[local]** Omarchy shell owns `org.freedesktop.Notifications` | ✅ | ✅ | ✅ | ✅ |
| **Click logging** | ➖ not planned (existing decision, `PLATFORM_PARITY.md` §3) | ➖ | ➖ | ➖ | ➖ |

Vanilla Arch = whichever desktop it runs (rows above). Sway/niri (`xdg-desktop-portal-wlr`) have no GlobalShortcuts portal → `reelbrief toggle` bind.

## 3. Recording on Linux

### What's wrong with today's plan (`capture.rs`)
- Wayland: `gst-launch-1.0 pipewiresrc ! … x264enc ! mp4mux` with **no portal session** → no node/fd → captures nothing (or a webcam). No consent dialog, no restore token.
- `x264enc` is not installed on Omarchy (**[local]**: `gst-plugins-ugly` absent) or Fedora (patents). Same for `pw-record` (mic only, no `--target`, system audio ignored).
- X11: `x11grab` without `-video_size`/offset → whole virtual screen; `display_index` ignored; odd sizes break `yuv420p`.
- `mp4mux` dies without EOS on a hard kill → unplayable file. Fragmented MP4 or Matroska is safer.

### Encoders available out of the box **[local, Omarchy]**

| | H.264 | VP8/VP9 | Muxers |
|---|---|---|---|
| GStreamer | ❌ none (`x264enc`, `openh264enc`, `vah264enc`, `nvh264enc` all missing) | ✅ `vp8enc`, `vp9enc` | `mp4mux`, `webmmux`, `matroskamux` |
| ffmpeg | ✅ `libx264`, `h264_vaapi`, `h264_nvenc` | ✅ `libvpx`, `libvpx-vp9` | all |
| gpu-screen-recorder 6.2 | ✅ VAAPI/NVENC, own portal session, mic + sink monitor | | mp4/mkv |

Other distros (verify on clean installs): Ubuntu/Mint ffmpeg has `libx264`; Fedora's default `ffmpeg-free` has **no** software H.264 encoder (OpenH264 via the Cisco repo, full ffmpeg via RPM Fusion). VP8/VP9 is free everywhere.

### Recommended pipeline

```mermaid
flowchart LR
  A[ReelBrief app] -->|ashpd ScreenCast<br/>persist_mode=2| P[xdg-desktop-portal]
  P -->|PipeWire fd + node| G[GStreamer pipewiresrc]
  G --> E{encoder probe}
  E -->|HW H.264 found| M[MP4 / fragmented]
  E -->|none| W[VP8/VP9 WebM]
  A -->|X11 session| X[ffmpeg x11grab / ximagesrc]
  A -.->|optional backend| GSR[gpu-screen-recorder -w portal]
  MIC[PipeWire mic + default-sink monitor] --> G
```

- **Wayland:** portal → PipeWire → GStreamer in-process; encoder chosen at run time: `vah264enc`/`nvh264enc` → `x264enc`/`openh264enc` → **`vp8enc` WebM** (always present). The brief only needs PNGs, so codec doesn't matter for Feedback mode; it matters for *Keep video* / *Video only*.
- **Omarchy shortcut:** gpu-screen-recorder is installed by default and does hardware H.264 with its own portal session. Use it when present, behind the same recorder interface.
- **X11 (Mint):** ffmpeg `x11grab` with the chosen monitor's geometry + `pulse` mic/monitor.
- **Audio:** mic = default source, system audio = `<default sink>.monitor`, mixed (`audiomixer`) or 2 tracks. Our own sounds leak into the monitor source on Linux (no per-process exclusion) → play them before/after the capture window or accept it.
- **Start time:** take the first buffer's timestamp (the Mac app does the same so flags line up).

## 4. App shell on Linux

| macOS behaviour | Linux plan |
|---|---|
| Menu-bar icon with live title `🔴 00:42` | SNI icon swap + tooltip (SNI has no text on the bar). Timer lives in the pill |
| Popover (mode, Record, Brief ready, Copy AI Prompt) | Small panel window. Hyprland/KDE: layer-shell anchored top-right. Elsewhere: normal window, closes on focus loss. Plus a right-click SNI menu (Record, Copy AI Prompt, Open folder, Setup, Quit) |
| Pill (timer, Flag, Stop), hidden from video | Hyprland/KDE: layer-shell + capture exclusion. Mint: always-on-top window (visible in video). GNOME: see question 2 |
| ⌘⇧9 / ⌘⇧8 | Portal where it exists; else `reelbrief toggle` / `reelbrief flag` (talks to the running app over D-Bus or a socket) that users bind. Flag only acts while recording |
| Setup window (permissions) | No TCC on Linux. Becomes: screen access (portal test), mic level check, tray/extension check, shortcut check, voice model download |
| Notifications | `org.freedesktop.Notifications` |
| Copy to clipboard | Toolkit clipboard (needs focus on Wayland) or `wl-copy`/`xclip` |
| Show in Finder | `org.freedesktop.FileManager1.ShowItems`, fallback `xdg-open` |
| Folders `~/Documents/ReelBrief`, `~/Movies/ReelBrief` | XDG user dirs (`Documents`, `Videos`) |
| Settings (`UserDefaults`) | `$XDG_CONFIG_HOME/reelbrief/settings.toml` |
| Apple Intelligence note types | Drop ("Pick types yourself") |
| iOS Simulator mode | Drop (macOS-only). Android works with adb/scrcpy |
| Wording | "this computer" (rule in `PLATFORM_PARITY.md`) |

### GUI toolkit
`CROSS_PLATFORM_PLAN.md` picked **iced + native tray**. That still holds, with two findings:
- The tray must be **`ksni`** (pure D-Bus). `tray-icon` on Linux pulls GTK3/libappindicator.
- A pill on top needs **layer-shell** on Hyprland/KDE. `iced_layershell` replaces iced's window runtime, so the pill is simplest as its **own small process** (`reelbrief-pill`) talking to the app over a socket; it then uses layer-shell where available and a plain window elsewhere.

| | iced (current plan) | Slint | GTK4 + libadwaita | Qt Quick (Omarchy's own apps) |
|---|---|---|---|---|
| Linux Wayland | good | good | best | very good |
| Layer-shell pill | `iced_layershell` (separate runtime) | none → window rules | `gtk4-layer-shell` | `LayerShellQt` |
| Accessibility (screen readers) | weak (verify) | AccessKit | best | very good |
| Windows look | custom | Fluent style built in | poor | good |
| One codebase Linux + Windows | ✅ | ✅ | ❌ (Windows painful) | ✅ (C++/FFI, LGPL bundling) |
| Licence | MIT | royalty-free w/ attribution, or GPLv3 | MIT/LGPL | LGPL |

## 5. Speech and install

- **Bundle Whisper** via `whisper-rs` (static whisper.cpp, CPU default; Vulkan optional). Removes the `whisper-cli` install step on every distro; Arch has `whisper.cpp` only in the AUR, Ubuntu/Fedora not at all.
- **Model downloader** (port of `ModelDownloader.swift`): `ggml-base.en` 142 MB, or `base` (multilingual) — the `.en` model forces English (`whisper.rs` `language_arg`).
- **Runtime deps per distro:** ffmpeg (Fedora: `ffmpeg-free`), GStreamer good + pipewire plugin, the desktop's portal backend. All present on stock desktops **except** possibly `gstreamer1.0-pipewire` on older Ubuntu (verify).
- **Packaging:** keep the native `.deb`/`.rpm`/AUR decision. Omarchy = AUR (`omarchy pkg aur add reelbrief`). The `.desktop` must stop being `Terminal=true` and needs a reverse-DNS app-id matching the portal registration.

## 6. Bugs found in existing cross-platform code

| # | Where | Problem |
|---|---|---|
| 1 | `capture.rs` Wayland plan | No portal session → captures nothing (see §3) |
| 2 | `capture.rs` Windows plan | ffmpeg `-f wasapi` / `-loopback 1` are not mainline ffmpeg input options (verify); `ddagrab` outputs D3D11 frames, needs `hwdownload` |
| 3 | `packaging/windows/build-msix.ps1:61` | `-replace 'Version="[^"]+"'` also rewrites `MinVersion="10.0.19041.0"` → package version (e.g. `0.1.0.0`) |
| 4 | `deps.rs` vs `whisper.rs` | `doctor` searches `~/.local/bin`, `resolve_whisper_binary` doesn't → "ready" but `BinaryNotFound`; `doctor` never checks portals, GStreamer plugins or the model |
| 5 | `deps.rs` pacman command | `pacman -S whisper.cpp` fails: it's AUR-only (verify) |
| 6 | `reelbrief-cli/Cargo.toml` | rpm `requires ffmpeg-free` breaks openSUSE and users with RPM Fusion `ffmpeg` |
| 7 | `cross-platform.yml` | Release packages build on `ubuntu-latest`; `LINUX_PACKAGING.md` says `ubuntu-22.04` for the glibc floor |
| 8 | Docs | `SIGNING_AND_DISTRIBUTION.md` still recommends Flathub; `CROSS_PLATFORM_PLAN.md` describes crates (`reelbrief-capture`, `reelbrief-desktop`, `whisper-rs`) that don't exist; metainfo says "8x6 visual diffing" |

## 7. Windows (later)

| Item | Approach | Risk |
|---|---|---|
| Screen capture | Windows.Graphics.Capture (`windows-capture` crate), monitor or one window ("Only this app") | Low |
| Yellow border | Optional: `IsBorderRequired=false` needs a consent prompt + MSIX capability (Win11) | Low (cosmetic) |
| Mic + system audio | WASAPI mic + loopback, mixed to one AAC track; process-exclusion loopback keeps our sounds out (Win10 2004+) | Medium |
| Pill hidden from video | `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)` | Low |
| Hotkeys | `RegisterHotKey` Ctrl+Shift+9/8; show a rebind option if taken | Low |
| Tray + flyout | `Shell_NotifyIcon` + `Shell_NotifyIconGetRect` to place the panel; Win11 hides new icons in overflow | Medium |
| Toasts | Needs an AUMID: installer shortcut, or free with MSIX | Low |
| Whisper | Static CPU build x64 + ARM64; Vulkan optional on x64 | Medium (ARM64 CPU only) |
| N editions | Detect missing Media Foundation, point to Media Feature Pack | Low |
| `feedback/latest` | Directory junction (no admin) | Low |
| Signing / distribution | **Decided: Microsoft Store MSIX only** (Store signs for free, no SmartScreen). Needs `runFullTrust` approval and correct tile assets; fix the `build-msix.ps1` MinVersion bug (§6 #3) first | Low |

Windows is a cleaner port than Linux: every hard Linux item (on-top pill, hidden pill, hotkeys, tray position) has a direct Win32 API.

## 8. Suggested order

1. **Engine zero-install:** bundled Whisper, model downloader, `doctor` that checks what recording really needs. (Linux + Windows)
2. **Linux recorder spike on this Omarchy machine:** gpu-screen-recorder backend first (decision 5), then portal → PipeWire → GStreamer with encoder probe and WebM fallback, mic + monitor, restore token. Survey each big distro's preinstalled recorder. Then GNOME and Mint VMs.
3. **Toolkit spike (decision 6):** tray + pill in competing toolkits on this machine; pick by native look per desktop and maintenance cost.
4. **`reelbrief` app skeleton:** tray (`ksni`), `toggle`/`flag` IPC, pill, notifications, settings file, Android mode. Omarchy first, then KDE, Mint, GNOME.
5. **Setup + review windows.**
6. **Packaging:** GUI `.desktop`, AUR, `.deb`, `.rpm`; extend the distro check with portal/GStreamer probes.
7. **Windows:** recorder (WGC + WASAPI), pill with capture exclusion, tray, installer.
