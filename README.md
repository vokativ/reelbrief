# ReelBrief

**Show and tell for your screen. Private and free on your computer.**

Record your screen while you talk. ReelBrief turns what you say into numbered notes, each with the screenshots that show it: a **BEFORE** and **AFTER** pair (zoomed in on what changed) when the screen changed, or one clean shot when it didn't.

Hand the folder to a teammate or paste one prompt into your AI assistant. No typing long bug reports. No manual screenshots. No cloud uploads. No API fees.

| Platform | Status |
| :--- | :--- |
| **macOS** | Native app (Swift). Where ReelBrief started; the most complete version. |
| **Linux** | Desktop app (Qt) on the shared Rust engine. Records and makes briefs; tested on Arch / Omarchy, Debian, Fedora, Mint, Ubuntu, openSUSE, on GNOME, KDE, Sway and Hyprland. |
| **Windows** | Same desktop app and engine, built in CI. Hands-on testing is next; it will ship through the Microsoft Store. |

---

## How It Looks

### macOS

Everything lives in the menu bar: pick what to save, press **Record** (or **`⌘⇧9`** from any app), and flag problems with **`⌘⇧8`** while you talk.

<table>
  <tr>
    <td><img src="docs/screenshots/macos/menu-ready.png" width="400" alt="Menu bar window: Brief, Brief + Video and Video modes, the Record button and the flag shortcut"></td>
    <td><img src="docs/screenshots/macos/menu-recording.png" width="400" alt="Menu bar window while recording: REC 00:42 and the Stop button"></td>
  </tr>
  <tr>
    <td align="center">Ready</td>
    <td align="center">Recording</td>
  </tr>
</table>

The first launch opens **Setup & How to Use**: permissions, the three modes and where briefs are saved, in one window.

<p align="center">
  <img src="docs/screenshots/macos/setup.png" width="600" alt="Setup window: talk, flag, paste; permissions granted; Brief mode chosen; save folder">
</p>

### Linux (Omarchy / Hyprland)

The same design on Linux. The recording pill sits at the bottom of the screen while you record: timer, the flag shortcut (**`Ctrl ⇧ 8`**) and a **Flag** button with a count. Its keys light up when you flag with the shortcut. The pill is kept out of the recording.

<p align="center">
  <img src="docs/screenshots/linux/pill-flagged-dark.png" width="380" alt="Recording pill: 00:05, two flags">
  <img src="docs/screenshots/linux/pill-flagged-lit-dark.png" width="380" alt="Recording pill right after the flag shortcut: the key caps and Flag button light up">
</p>

The panel opens from the tray: pick a mode, switch the microphone and computer sound, record, and copy the AI prompt. It follows the desktop's light or dark setting.

<table>
  <tr>
    <td><img src="docs/screenshots/linux/panel-idle-dark.png" width="272" alt="Panel, dark, ready to record"></td>
    <td><img src="docs/screenshots/linux/panel-recording-dark.png" width="272" alt="Panel, dark, recording"></td>
    <td><img src="docs/screenshots/linux/panel-idle-light.png" width="272" alt="Panel, light, ready to record"></td>
  </tr>
  <tr>
    <td align="center">Ready</td>
    <td align="center">Recording</td>
    <td align="center">Light theme</td>
  </tr>
</table>

Captured from the running app with `cross-platform/desktop/tools/live-shots.sh` (it records nothing and leaves your settings alone).

### Windows

Coming next: the same desktop app as Linux, with a tray icon and the recording pill. Screenshots once it has run on real Windows machines. See [docs/WINDOWS_HANDOFF.md](docs/WINDOWS_HANDOFF.md) for where it stands.

---

## Why Use ReelBrief

- **Talk, don't type.** Point at bugs and ideas while speaking naturally.
- **Flag the moment.** Press **`⌘⇧8`** (**`Ctrl ⇧ 8`** on Linux and Windows), click **Flag** on the recording pill, or just say **“flag this”**. The shortcut is the best way: it keeps open menus and dropdowns on screen. Flagged moments always get a screenshot and go to the top of the AI's list. Everything else is automatic.
- **Automatic before/after shots.** When a popup opens, a toast flashes, or a layout shifts, ReelBrief saves the frame before and after as separate images, zoomed in on the change, plus a whole-screen view with the change outlined.
- **One note per thought.** Your speech is split into notes by topic and pauses, not cut mid-sentence. The **Check your notes** window lets you delete noise and fix words. Sorting notes into Bug / Idea / Question / Works well is an optional switch there; on Macs with Apple Intelligence, the on-device model suggests the types, and the brief marks those as *(suggested)* so your AI treats them as hints, not as your words.
- **Ready right after Stop.** On macOS 26+ your voice is transcribed and the screen is scanned *while* you record, so a 6-minute recording is ready in well under a second after Stop instead of ~20 s. If live speech can't run (unsupported language, Whisper), that part simply happens after recording as before.
- **Advanced: clicks as steps (off by default, macOS).** Turn it on in **More settings & devices › Advanced** and ReelBrief writes down *when and where* you clicked and which app/window was in front, so the AI can repeat your steps. It **never records typing** and never reads text fields. “Name the buttons I click” (needs Accessibility) turns a position into “Clicked the Save button”.
- **Nothing leaves your computer.** On macOS 26+, speech-to-text uses Apple's on-device speech recognition and video is read with AVFoundation, so a brief needs **nothing installed**. On Linux and Windows, the free, local whisper.cpp and ffmpeg do the same job. Temporary videos delete automatically unless you keep them.
- **AI-safe by default.** The brief tells your AI to look at the pictures, list the issues, and ask before changing code. A `feedback/.gitignore` keeps recordings out of git.
- **Video mode.** Need a plain `.mp4` screen recording that *never* turns into a screenshot by accident? Pick **Video** and it saves straight to `~/Movies/ReelBrief/` on a Mac.
- **Record one app (macOS).** In **More settings & devices › What to Record**, pick “Only Safari” (or any app) so other windows and notifications stay out of the brief.
- **Phone & Simulator mode (macOS).** Plug in an Android phone or boot an iOS Simulator and pick it under **More settings & devices › Screen or Device**. ReelBrief captures the phone screen, your Mac mic, and live device logs on one timeline.

---

## Three Modes

Pick one in the menu bar window (or the Linux panel) before you press **Record**:

1. **Brief** *(default)*: notes of what you said, with pictures, and one prompt for your AI. The video is deleted.
2. **Brief + Video**: the same brief, and the `.mp4` is kept.
3. **Video**: a plain `.mp4`, no notes or pictures. On a Mac it saves to `~/Movies/ReelBrief/`.

Want to choose every time? Turn on **Ask which mode to use** in **More settings & devices**, and **`⌘⇧9`** asks before it starts.

---

## What You Need Installed (By Mode)

You only need the tools for the modes you use. Everything is free and runs locally. *(See [docs/REQUIREMENTS_AND_SETUP.md](docs/REQUIREMENTS_AND_SETUP.md) for Windows & Linux commands.)*

| Mode | What You Need on Mac |
| :--- | :--- |
| **Video** *(plain screen recorder)* | **Nothing extra!** Uses built-in macOS ScreenCaptureKit (screen + mic + system audio). |
| **Brief / Brief + Video** *(desktop)* | **macOS 26+: nothing extra** (built-in Apple speech + AVFoundation). macOS 15: `brew install whisper-cpp` *(+ offline ~148 MB voice model, auto-downloaded)* |
| **Android phone** *(screen + voice + logs)* | `brew install android-platform-tools scrcpy` |
| **iOS Simulator** *(screen + voice + logs)* | **Xcode** *(provides `xcrun simctl`)* |

**Windows & Linux quick commands**:
- **Windows (`winget`)**: `winget install Gyan.FFmpeg Google.PlatformTools Genymobile.scrcpy` *(+ `whisper-cli` from `ggml-org/whisper.cpp`)*. The finished Windows app will ship through the Microsoft Store ([details](docs/SIGNING_AND_DISTRIBUTION.md)).
- **Ubuntu / Debian / Mint**: `sudo apt install -y ffmpeg adb` *(+ `sudo apt install whisper.cpp-tools` on Debian 14 testing / Ubuntu 26.10+; otherwise [build whisper.cpp](https://github.com/ggml-org/whisper.cpp))*. For Android Mobile Mode add `sudo apt install -y scrcpy` on Ubuntu / Mint (Debian's main archive has no `scrcpy` package; get it from [scrcpy releases](https://github.com/Genymobile/scrcpy/releases)).
- **Fedora**: `sudo dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm && sudo dnf install -y ffmpeg android-tools --allowerasing` (the full ffmpeg from RPM Fusion: Fedora's own `ffmpeg-free` cannot read the H.265 recordings Macs make), then `sudo dnf copr enable -y zeno/scrcpy && sudo dnf install -y scrcpy` *(Fedora has no ready-made `whisper-cli`: [build whisper.cpp](https://github.com/ggml-org/whisper.cpp))*
- **Arch / Omarchy**: `sudo pacman -S --needed ffmpeg whisper-cpp android-tools scrcpy`

> **Beginner Shortcut:** Don't want to run terminal commands? Paste this into your AI coding assistant:
> *"Check my OS and install the free local tools needed for ReelBrief (desktop briefs / Android / iOS Simulator) using my system package manager."*

---

## Quick Start (macOS)

### 1. Prerequisites

- **macOS 15+** (Apple Silicon recommended)
- macOS 26+: nothing else. macOS 15 only: [Homebrew](https://brew.sh) + `brew install whisper-cpp` (for Feedback modes)
- To build from source: Xcode 26 (the macOS 26 SDK; the Speech code needs it). The built app still runs on macOS 15 and later.

### 2. Build & Install

```bash
git clone https://github.com/vokativ/reelbrief.git
cd reelbrief
./scripts/build-app.sh
```

This builds `~/Applications/ReelBrief.app`, installs the `reelbrief-process` CLI, and, on macOS 15 only, downloads the offline Whisper voice model (~148 MB) plus a small silence detector file (<1 MB) that keeps word timing accurate.

### 3. Open & Record

```bash
open ~/Applications/ReelBrief.app
```

1. The **Setup & How to Use** window opens: allow Screen Recording and the Microphone, pick a mode, and pick your save folder (your project folder, so your AI finds the brief). You can open it again from **Setup & Guide…** in the menu.
2. Press **`⌘⇧9`** from any app (or **Record** in the menu bar) to start. Talk through what you see.
3. When something is wrong, press **`⌘⇧8`** (or click **Flag**, or say “flag this”).
4. Press **`⌘⇧9`** again to stop.
5. The **Check your notes** window opens: remove anything that isn't feedback, fix words, and optionally sort notes into Bug / Idea / Question / Works well. (Optional: turn off **Show my notes when it's done** to skip it.)
6. Click **Save & Copy AI Prompt** and paste it into your AI assistant (Antigravity, Claude Code, Cursor, Lovable, v0, Bolt, Codex). The prompt asks the AI to list the issues and check with you before changing code.

On Linux, build and run the desktop app from [`cross-platform/desktop/`](cross-platform/desktop/README.md); the shortcuts are **`Ctrl ⇧ 9`** and **`Ctrl ⇧ 8`**.

*(MacBook notch tip: if the menu bar icon is hidden behind the notch, open `ReelBrief.app` again from Spotlight or Applications; it opens **Setup & How to Use**, where you can check everything and start.)*

---

## What Gets Saved

Every feedback session saves into `<your-folder>/feedback/latest/`:

- **`FEEDBACK.md`** — Instructions for the AI, a “notes at a glance” table, then one section per note: what you said, where (app/window), the steps you clicked, and its screenshots (plus collapsible device logs for phone/simulator recordings).
- **`screenshots/`** — `01a-before.png` / `01a-after.png` (zoomed in when the change is small), `01a-context.png` (whole screen with the change outlined in red), or a single `01a.png`. Every image has a label bar with its time. Clicks show as a ring.
- **`transcript.md`** — Full timestamped transcript with 🚩 flags.
- **`session.json`** / **`events.json`** — Structured data (notes, words, clicks, flags).

`feedback/` gets its own `.gitignore` (`*`), so recordings and screenshots never end up in your repo.

---

## Plans & Cross-Platform Engine

- **[System Tools & Dependencies Guide](docs/REQUIREMENTS_AND_SETUP.md)** — Exact per-mode install commands for macOS, Windows, and Linux.
- **[Windows & Linux Parity Checklist](docs/PLATFORM_PARITY.md)** — Everything the macOS app does that Windows/Linux doesn't yet.
- **[Linux & Windows Feasibility](docs/LINUX_WINDOWS_FEASIBILITY.md)** — Per-desktop integration matrix (Omarchy, KDE, Mint, GNOME), recorder plan, Windows risks and decisions.
- **[Can Windows & Linux Be "Nothing to Install"?](docs/NATIVE_TOOLS_RESEARCH.md)** — Which built-in OS tools we can use, per setup and hardware.
- **[Linux Packaging Plan](docs/LINUX_PACKAGING.md)** — Native .deb/.rpm/AUR, pinned tools, change-driven install check and CI budget.
- **[Design Lessons](docs/DESIGN_LESSONS.md)** — What we take from Not Boring's apps for macOS, Windows and Linux.
- **[Signing & Distribution Guide](docs/SIGNING_AND_DISTRIBUTION.md)** — macOS Developer ID notarization, Windows Microsoft Store (MSIX), and Linux packaging.
- **[Cross-Platform Rust Engine (`cross-platform/`)](cross-platform/README.md)** — Shared pure-Rust core and CLI (`reelbrief-core` + `reelbrief-cli`) for Windows, Linux, and macOS.
- **[UX & Communication Plan](docs/UX_COMMUNICATION_PLAN.md)** — Plain-English messaging and 3-tier progressive disclosure.
- **[Cross-Platform Plan (Windows & Linux)](docs/CROSS_PLATFORM_PLAN.md)** — Native GUI vs. Tauri analysis and Rust `iced` + native tray roadmap.
- **[Mobile Device Mode Plan (iOS & Android)](docs/MOBILE_DEVICE_MODE_PLAN.md)** — Synchronized phone screen + voice + device logs.
- **[Native NPU & Chipset Acceleration Guide](docs/NPU_ACCELERATION_PLAN.md)** — Local hardware acceleration across Apple Silicon, Windows NPU/GPU, and Linux.

---

<details>
<summary>For Developers & CLI Usage</summary>

### Standalone CLI (`reelbrief-process`)

```bash
reelbrief-process /path/to/recording.mp4 \
  --project /path/to/your/repo \
  --sensitivity medium
```

Optional flags:
- `--events <events.json>` — Flags/clicks recorded alongside the video
- `--engine auto|apple|whisper` — Speech engine (auto = Apple on macOS 26+, else Whisper)
- `--language <id>` — Spoken language, e.g. `en-US`, `de-DE` (default: the Mac's language)
- `--model <path>` — Custom `whisper.cpp` GGML model path (Whisper engine only)
- `--keep-video` — Keep the `.mp4` after processing
- `--download-model` — Download `ggml-base.en.bin` if missing
- `--audio <wav>` — Separate microphone audio file (Mobile Device Mode)
- `--logs <file>` — Device log file (`--log-format android|ios`, `--start-epoch <sec>`)

### Build & Test (macOS Swift)

```bash
swift build
swift test
```

### Build & Test (Cross-Platform Rust)

```bash
cd cross-platform
cargo test
```

</details>

---

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

"ReelBrief" and its icon are not covered by the license grant for use as the name or branding of modified versions (Apache-2.0 §6). If you fork it, please rename your version.
