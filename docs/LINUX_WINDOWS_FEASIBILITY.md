# Linux & Windows Feasibility

*Analysis 2026-12-07, branch `feature/linux-windows-port` (from `feature/issue-first-briefs`).
Targets: Omarchy (Arch + Hyprland), Ubuntu LTS, Linux Mint, Fedora, vanilla Arch; Windows later.
**[local]** = checked on an Omarchy machine (Hyprland 0.57.2, updated from 0.56.2 by the 2026-12-07 restart; PipeWire 1.6.12, GStreamer 1.28.9, ffmpeg 9.1, Intel Panther Lake).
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
| 6 | GUI toolkit | **Qt Quick (decided 2026-12-07)** for Linux and Windows. The app lives in `cross-platform/desktop/`; the three Omarchy prototypes are compared in §4. Other distros are tested in containers and nested compositors, not installs (§4) |
| 7 | Validation | Rust 1.100.1 installed via user-local rustup. Ran the Omarchy recorder and toolkit experiments, fixed six issues in §6, and smoke-tested the Linux CLI packages in Fedora 44, Tumbleweed and Arch containers |
| 8 | Android phone mode on Linux | **First release** |
| 9 | Windows distribution | **Microsoft Store (MSIX) only.** Publisher is an individual outside US/Canada (no Azure Artifact Signing); the Store signs for free, no SmartScreen warnings, and MSIX gives toasts an AUMID. No direct `.msi`/`.exe` for now |

### Built-in recorders on the other distros (decision 5 research, 2026-12-07; not tested here)

Omarchy is the only target where we verified a preinstalled recorder with a CLI, hardware encoding, and mic
and system audio. The other built-in recorders have audio or automation limits; none is a confirmed drop-in.

| Distro | Built-in recorder | Can ReelBrief drive it? | Audio | gpu-screen-recorder |
|---|---|---|---|---|
| Ubuntu 24.04 / 26.04, Fedora 43/44 (GNOME) | GNOME Shell screencast (`org.gnome.Shell.Screencast` D-Bus) | **Yes, no picker**: `Screencast` / `ScreencastArea` / `StopScreencast`; no caller allowlist (the GNOME 41 restriction covers `Screenshot`, not `Screencast`). Stops if our process exits. The `pipeline` option takes a custom GStreamer string | **None** in the built-in pipeline; add `pulsesrc` branches via `pipeline`, or record audio separately and mux | Ubuntu: only 26.10+ (`gpu-screen-recorder-cli`, universe); Fedora: COPR. Flathub everywhere |
| Fedora KDE / Arch KDE (Plasma 6) | Spectacle | Partly: `spectacle -b -R s -o file.mp4`; no clean headless stop | None before Plasma 6.8; 6.8 adds mic/system audio (CLI flag unconfirmed) | Arch: `extra`; Fedora: COPR/Flathub |
| Mint 22 Cinnamon (X11) | Cinnamon recorder (Ctrl+Alt+Shift+R, VP8 WebM) | **No**: keybinding only, no D-Bus or CLI | None by default | Not in Mint/Ubuntu 24.04 repos; Flathub |
| Vanilla Arch | None | — | — | `extra` |
| Omarchy | gpu-screen-recorder **[local]** | Yes, CLI | Mic + sink monitor | Installed by default |

**What this means for the recorder backends:**
1. **gpu-screen-recorder when installed** (Omarchy, Arch users who have it).
2. **GNOME:** the Shell recorder is a candidate, not a supported backend. Verify its private D-Bus API and separate audio capture on a clean install. Keep the ScreenCast portal as the standard path.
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
| **Pill hidden from video** | ✅ **[local]** `no_screen_share` with **portal** capture (pill becomes a black box); ❌ with gpu-screen-recorder's no-prompt monitor (KMS) capture, which ignores it | ✅ Plasma 6.6+ `exclude_from_capture` (verify) | ❌ | ❌ | ❌ |
| **Screen capture** | gpu-screen-recorder (portal or monitor mode) or portal → GStreamer **[local]** | Portal (xdp-kde) | X11 grab, no prompt | Portal (xdp-gnome) | Portal (xdp-gnome) |
| **Approve screen once** | ✅ **[local]** `restore_token`: picker on first use only, ~0.25–0.6 s start after that | ✅ (verify) | n/a | ✅ (verify) | ✅ |
| **Global shortcuts** | ✅ **[local]** portal, once the app registers its app-id (`Registry.Register` + installed `.desktop`); xdph ignores the suggested keys, so the **user** binds them in `bindings.lua` | ✅ portal, app proposes keys | ✅ XGrabKey | ❌ GNOME 46 has no portal → user adds a custom shortcut running `reelbrief toggle` | ✅ portal (GNOME 48+; on xdp ≥ 1.20 the app must `Registry.Register` its app-id) |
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

### Recommended pipeline (updated after the Omarchy recorder spike)

```mermaid
flowchart LR
  A[ReelBrief] --> Q{gpu-screen-recorder installed?}
  Q -->|yes| GP[gsr -w portal + restore token<br/>HW H.264, pill hidden]
  GP -.->|opt-in monitor capture| GK[gsr monitor mode<br/>pill visible]
  GP -->|backend unavailable| P[portal → PipeWire → GStreamer]
  Q -->|no, Wayland| P
  P --> E{H.264 encoder?}
  E -->|yes| M[MP4]
  E -->|no| W[VP8 WebM, 1920 px, 15 fps]
  Q -->|no, X11| X[ffmpeg x11grab + pulse]
```

- **Omarchy / Arch with gpu-screen-recorder:** default to its **portal mode with a saved restore token**. The share picker appears once; after that recording starts in ~0.6 s with no prompt, uses ~15 % of one core (hardware H.264), and the pill is hidden (black box). Record to `.mkv` and remux to `.mp4` after a clean stop: a crash loses less of an `.mkv`. `-write-first-frame-ts yes` gives the exact start time. Microphone and computer sound go on two separate tracks (see the sound decision below).
- **Optional: gpu-screen-recorder monitor mode.** It starts without a picker but includes the pill in the video. On this machine it produced a black recording when launched with `no_new_privs`, and sometimes couldn't find the monitor on the first attempt. Don't switch to monitor capture after the user cancels or denies the portal picker.
- **Our own path (no gpu-screen-recorder):** portal → PipeWire → GStreamer works end to end with a stable restore token. Software VP8 costs ~1.5 cores at the native 2880×1800 / 30 fps and lags 2–3 s at Stop, so default to **1920 px wide, 15 fps** (~1 core, 0.2 s), plenty for a brief. Use the system clock for an exact start time and store the audio/video start offset in a sidecar file (WebM drops it). Portal frames only arrive when the screen changes: an idle screen sends none, so don't treat "no first frame yet" as a failure.
- **Every path:** hold an `org.freedesktop.ScreenSaver` inhibit while recording (Omarchy starts its screensaver after 150 s idle and locks after 300 s).
- **X11 (Mint):** ffmpeg `x11grab` with the chosen monitor's geometry + `pulse` mic/monitor (not spiked yet).
- **Sound (decision 2026-12-08, all three platforms):** two settings, **Microphone** and **Computer sound**, both on by default and locked while recording. They are recorded as **separate tracks** titled `Microphone` (first, default) and `Computer sound`, never mixed. Notes, transcript and subtitles use **only the Microphone track**; a kept video keeps both so either can be played. Microphone = default source, computer sound = `<default sink>.monitor`. Our own chimes can land on the computer-sound track on Linux (no per-process exclusion); harmless because that track is never transcribed.
- **Shortcuts on Omarchy:** the user's line in `~/.config/hypr/bindings.lua` (what Setup will offer to add, decision 4): `o.bind("CTRL + SHIFT + 9", "ReelBrief: toggle recording", hl.dsp.global("<app-id>:toggle"))`, same for `:flag` on `CTRL + SHIFT + 8`. Both keys are free in Omarchy's defaults.

Full numbers, commands and the GStreamer pipeline: [`spikes/linux-recorder/README.md`](../spikes/linux-recorder/README.md) (re-runnable on GNOME/KDE/Mint VMs: `/usr/bin/python3 spikes/linux-recorder/recorder_spike.py all`).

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

### GUI toolkit: three working prototypes on Omarchy

Each prototype exercises the tray, mode panel and recording pill with simulated state. None records video.
The Linux numbers are indicative: rendering backends differ, and Slint's measurements used a nested session.

| Prototype | Tray → registered | Tray-only RSS | Pill RSS | Pulsing CPU (% of one core) | Shell and accessibility |
|---|---:|---:|---:|---:|---|
| [iced + tiny-skia](../spikes/toolkit-iced/README.md) | 28 ms | 10.6 MiB | 17.9 MiB | 1.3% | One layer-shell runtime for both windows. Panel didn't take focus on opening; final rendering and AT-SPI unverified |
| [Slint + FemtoVG](../spikes/toolkit-slint/README.md) | 69 ms | 16.1 MiB | 70.2 MiB | 2.4% | Standard Wayland windows need Hyprland rules for placement; not a true overlay. AccessKit present, screen reader untested |
| [Qt Quick + LayerShellQt](../cross-platform/desktop/README.md) (now the app) | 24–29 ms | 36.9 MB | 100.8 MB | 3.3–4.0% | Anchored panel and non-focusing overlay, sharp at 1.6×. Panel keyboard interaction and AT-SPI roles verified |

**Decision: Qt Quick** for the Linux and Windows shell. It is the only prototype that demonstrated both the compositor-native pill and an accessible, keyboard-operable panel. It uses the same stack as Omarchy apps and can share UI code with Windows. Keep that shell separate from the Rust engine: invoke a packaged worker with a small, versioned progress/result protocol, rather than coupling the engine to Qt via FFI.

The cost is a second build toolchain and Qt runtime dependencies. The 783 KB Qt binary excludes those libraries, so it is not an installer-size comparison. The software Qt renderer brought the pulsing pill down to 56.9 MB RSS in the spike; check visual quality and the review window before choosing it. Qt won't style the app for each desktop by itself: use platform fonts and palette, with custom color only for recording, flags and readiness.

**Design language:** the app's QML `Theme` carries the Mac app's tokens (`Theme.swift`): the same meaning colours, graphite pill, condensed timer and mono labels. The pill matches the Mac pill, including the `PRESS Ctrl ⇧ 8` keycaps above FLAG and a count badge. Every element has a fixed size, so nothing moves as the timer or count changes (tested from 00:00 to 99:59:59 and 0 to 999 flags).

### Testing other distros and desktops without installing them

[`cross-platform/desktop/tests/distro/run.sh`](../cross-platform/desktop/tests/distro/README.md) builds and drives the app in Docker on this machine:

| Check | What runs | Result (2026-12-08) |
|---|---|---|
| Build + tests with each distro's own Qt | Arch (6.12), Fedora 44 (6.11), Ubuntu 24.04 (6.4), Ubuntu 26.04 (6.10), Debian 13 (6.8), Tumbleweed (6.12), Linux Mint 22.3 (6.4) | All build, 4/4 tests pass, screenshots rendered |
| KDE | Real KWin 6.8 (`--virtual`) | Layer-shell pill; every command works |
| GNOME | Real gnome-shell 50 (headless) | Plain window (no layer-shell); every command works; mutter centres the pill and the panel can cover it |
| wlroots | sway 1.10 headless + swaybar | Layer-shell pill; tray drawn by swaybar |
| Mint X11 | Xvfb + Cinnamon (muffin, panel, `xapp-sn-watcher`) | Always-on-top pill; tray drawn by the Cinnamon panel |
| No tray host | Every desktop above, run again without one | App starts; panel and commands still work |

It can't prove how a real tray looks or handles clicks (Plasma's and GNOME's panels aren't run), real GPUs, GNOME extensions or real keyboard focus. Those need a person on a real install once, before a release.

### Windows readiness

`.github/workflows/desktop.yml` builds and tests the same code on every pull request and push to `main`: Arch (current Qt), Ubuntu 24.04 (Qt 6.4 floor) and **Windows (MSVC, Qt 6.8)**. On Windows all four tests pass, `--screenshot` renders the same images as Linux, and `windeployqt` produces a runnable folder (artifact `reelbrief-desktop-windows-x64`) for the later MSIX package. Not yet tested on a real Windows desktop: the tray, the pill's capture exclusion (`WDA_EXCLUDEFROMCAPTURE`) and hotkeys.

## 5. Speech and install

- **Bundle Whisper** via `whisper-rs` (static whisper.cpp, CPU default; Vulkan optional). Removes the `whisper-cli` install step on every distro. Today: Arch has `whisper-cpp` in **extra**, Debian 14 / Ubuntu 26.10+ have `whisper.cpp-tools`, Fedora's `whisper-cpp` has no command-line tool, older Ubuntu/Mint have nothing.
- **Model downloader** (port of `ModelDownloader.swift`): `ggml-base.en` 142 MB, or `base` (multilingual) — the `.en` model forces English (`whisper.rs` `language_arg`).
- **Runtime deps per distro:** ffmpeg (Fedora: `ffmpeg-free`), GStreamer good + pipewire plugin, the desktop's portal backend. All present on stock desktops **except** possibly `gstreamer1.0-pipewire` on older Ubuntu (verify).
- **Packaging:** keep the native `.deb`/`.rpm`/AUR decision. Omarchy = AUR (`omarchy pkg aur add reelbrief`). The `.desktop` must stop being `Terminal=true` and needs a reverse-DNS app-id matching the portal registration.

## 6. Bugs found in existing cross-platform code

| # | Where | Problem | Status |
|---|---|---|---|
| 1 | `capture.rs` Wayland plan | No portal session → captures nothing (see §3) | Open: to be replaced by the recorder in §3 (spike done, Rust code not written) |
| 2 | `capture.rs` Windows plan | ffmpeg `-f wasapi` / `-loopback 1` are not mainline ffmpeg input options (verify); `ddagrab` outputs D3D11 frames, needs `hwdownload` | Open: the Windows recorder is planned as WGC + WASAPI (§7) |
| 3 | `packaging/windows/build-msix.ps1` | `-replace 'Version="[^"]+"'` (case-insensitive) also rewrote `MinVersion="10.0.19041.0"` **and** the `<?xml version="1.0"?>` declaration | ✅ Fixed; CI-built MSIX manifest checked |
| 4 | `deps.rs` vs `whisper.rs` / `media.rs` | `doctor` searched `~/.local/bin` etc., the engine only `PATH` → "ready" but the tool isn't found; `doctor` never checked the voice model | ✅ Fixed: one lookup for whisper-cli/ffmpeg/ffprobe; `doctor` checks the model and prints the download command. Portal/GStreamer checks wait for the recorder |
| 5 | `deps.rs` install commands | Arch: `whisper.cpp` isn't a package (it's `whisper-cpp`, in **extra**, ships `whisper-cli`); Fedora: plain `ffmpeg` and `scrcpy` aren't in Fedora's repos | ✅ Fixed: `whisper-cpp`; `ffmpeg-free` + scrcpy from COPR `zeno/scrcpy`; apt/dnf Whisper notes |
| 6 | `reelbrief-cli/Cargo.toml`, `reelbrief.spec` | rpm `requires ffmpeg-free` broke openSUSE and users with RPM Fusion `ffmpeg` | ✅ Fixed: requires `/usr/bin/ffmpeg` + `/usr/bin/ffprobe`. CI-built `.rpm` installed and made a brief in **Fedora 44** and **openSUSE Tumbleweed** containers (local Docker), no `--nodeps` |
| 7 | `cross-platform.yml` | Release packages built on `ubuntu-latest`, not the `ubuntu-22.04` glibc floor | ✅ Fixed; metadata validation moved to its own job on current Ubuntu (22.04's AppStream 0.15 rejects AppStream 1.0 tags) |
| 8 | Docs | Flathub still recommended; `CROSS_PLATFORM_PLAN.md` described crates and `whisper-rs` as built; metainfo said "8x6 visual diffing"; install commands wrong for Arch/Fedora | ✅ Fixed |
| 9 | `cross-platform.yml` AppImage step | CI built the AppImage, but the `.AppImage.zsync` file was absent from the uploaded artifact | Open |
| 10 | `cross-platform/Cargo.lock` | Pins two yanked crates (`pin-project-lite 0.2.17`, `spin 0.9.8`); cargo warns | Open |
| 11 | `linux-distros.yml` | Can't be started by hand until it's on `main` (GitHub only dispatches workflows from the default branch), so the install check above ran in local Docker instead | Open (resolves on merge) |

## 7. Windows (later)

| Item | Approach | Risk |
|---|---|---|
| Screen capture | Windows.Graphics.Capture (`windows-capture` crate), monitor or one window ("Only this app") | Low |
| Yellow border | Optional: `IsBorderRequired=false` needs a consent prompt + MSIX capability (Win11) | Low (cosmetic) |
| Microphone + computer sound | WASAPI mic + loopback as **two tracks** titled `Microphone` / `Computer sound` (same contract as Linux and Mac); process-exclusion loopback keeps our sounds out (Win10 2004+) | Medium |
| Pill hidden from video | `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)` | Low |
| Hotkeys | `RegisterHotKey` Ctrl+Shift+9/8; show a rebind option if taken | Low |
| Tray + flyout | `Shell_NotifyIcon` + `Shell_NotifyIconGetRect` to place the panel; Win11 hides new icons in overflow | Medium |
| Toasts | Needs an AUMID: installer shortcut, or free with MSIX | Low |
| Whisper | Static CPU build x64 + ARM64; Vulkan optional on x64 | Medium (ARM64 CPU only) |
| N editions | Detect missing Media Foundation, point to Media Feature Pack | Low |
| `feedback/latest` | Directory junction (no admin) | Low |
| Signing / distribution | **Microsoft Store MSIX only.** CI builds an unsigned CLI package and the manifest version check passes (§6 #3). Store submission still needs the desktop app, tile assets and certification | Store submission untested |

Windows is a cleaner port than Linux: every hard Linux item (on-top pill, hidden pill, hotkeys, tray position) has a direct Win32 API.

## 8. Suggested order

1. **Engine zero-install:** bundled Whisper, model downloader, `doctor` that checks what recording really needs. (Linux + Windows)
2. **Linux recorder:** implement gpu-screen-recorder portal mode and the PipeWire/GStreamer fallback behind one recorder interface. Test the real path on KDE/GNOME and Mint, including no-tray operation and cancelled capture consent.
3. **Desktop shell:** validate the Qt Quick recommendation on the other desktops; then wire the selected shell to recorder/brief progress, settings and Android mode.
4. **Shortcuts and recording controls:** connect the tray or launcher, `toggle`/`flag` and the pill to real recorder state.
5. **Setup + review windows.**
6. **Packaging:** GUI `.desktop`, AUR, `.deb`, `.rpm`; extend the distro check with portal/GStreamer probes.
7. **Windows:** recorder (WGC + WASAPI), pill with capture exclusion, tray, installer.
