# ReelBrief

**Show and tell for your screen. Private and free on your Mac.**

Record your screen while you talk. ReelBrief turns what you say into numbered notes, each with the screenshots that show it: a **BEFORE** and **AFTER** pair (zoomed in on what changed) when the screen changed, or one clean shot when it didn't.

Hand the folder to a teammate or paste one prompt into your AI assistant. No typing long bug reports. No manual screenshots. No cloud uploads. No API fees.

---

## How It Looks

### Linux (Omarchy / Hyprland)

The recording pill sits at the bottom of the screen while you record: timer, the flag shortcut and a **Flag** button with a count. Its keys light up when you flag with the shortcut. The pill is kept out of the recording.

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

---

## Why Use ReelBrief

- **Talk, don't type.** Point at bugs and ideas while speaking naturally.
- **Flag the moment.** Press **`⌘⇧8`**, click **Flag** on the recording pill, or just say **“flag this”**. Flagged moments always get a screenshot and go to the top of the AI's list. Everything else is automatic.
- **Automatic before/after shots.** When a popup opens, a toast flashes, or a layout shifts, ReelBrief saves the frame before and after as separate images, zoomed in on the change, plus a whole-screen view with the change outlined.
- **One note per thought.** Your speech is split into notes by topic and pauses, not cut mid-sentence. A quick review window lets you delete noise and fix words. Sorting notes into Bug / Idea / Question / Works well is an optional switch there; **Suggest Types** lets Apple's on-device model (Apple Intelligence) guess them, and the brief marks those as *(suggested)* so your AI treats them as hints, not as your words.
- **Ready right after Stop.** On macOS 26+ your voice is transcribed and the screen is scanned *while* you record, so a 6-minute recording is ready in well under a second after Stop instead of ~20 s. If live speech can't run (unsupported language, Whisper), that part simply happens after recording as before.
- **Advanced: clicks as steps (off by default).** Turn it on in **More › Advanced** and ReelBrief writes down *when and where* you clicked and which app/window was in front, so the AI can repeat your steps. It **never records typing** and never reads text fields. “Name the buttons I click” (needs Accessibility) turns a position into “Clicked the Save button”.
- **Built into macOS.** On macOS 26+, speech-to-text uses Apple's on-device speech recognition and video is read with AVFoundation, so Feedback mode needs **nothing installed**. Nothing leaves your Mac. Temporary videos delete automatically unless you keep them.
- **AI-safe by default.** The brief tells your AI to look at the pictures, list the issues, and ask before changing code. A `feedback/.gitignore` keeps recordings out of git.
- **Video Only mode.** Need a plain `.mp4` screen recording that *never* turns into a screenshot by accident? Pick **Video Only** and it saves straight to `~/Movies/ReelBrief/`.
- **Record one app.** In **More › What to Record**, pick “Only Safari” (or any app) so other windows and notifications stay out of the brief.
- **Phone & Simulator mode.** Plug in an Android phone or boot an iOS Simulator. ReelBrief captures the phone screen, your Mac mic, and live device logs on one timeline.

---

## Three Recording Modes

Press **`⌘⇧9`** (or click **Start Recording** in the menu bar) and pick one:

1. **Feedback Notes & Screenshots** *(default)* — Writes your notes, grabs before/after screenshots, and deletes the video.
2. **Feedback Notes + Keep Video** — Writes your notes, grabs screenshots, and keeps the `.mp4`.
3. **Video Only** — Saves a plain `.mp4` to `~/Movies/ReelBrief/`. No notes or screenshots.

Check **"Don't ask next time"** to skip the prompt and start right away.

---

## What You Need Installed (By Mode)

You only need the tools for the modes you use. Everything is free and runs locally. *(See [docs/REQUIREMENTS_AND_SETUP.md](docs/REQUIREMENTS_AND_SETUP.md) for Windows & Linux commands.)*

| Mode | What You Need on Mac |
| :--- | :--- |
| **Video Only** *(Plain Screen Recorder)* | **Nothing extra!** Uses built-in macOS ScreenCaptureKit (screen + mic + system audio). |
| **Feedback Notes & Screenshots** *(Desktop)* | **macOS 26+: nothing extra** (built-in Apple speech + AVFoundation). macOS 15: `brew install whisper-cpp` *(+ offline ~141 MB voice model, auto-downloaded)* |
| **Android Mobile Mode** *(Screen + Voice + Logs)* | `brew install android-platform-tools scrcpy` |
| **iOS Simulator Mode** *(Screen + Voice + Logs)* | **Xcode** *(provides `xcrun simctl`)* |

**Windows & Linux quick commands**:
- **Windows (`winget`)**: `winget install Gyan.FFmpeg Google.PlatformTools Genymobile.scrcpy` *(+ `whisper-cli` from `ggml-org/whisper.cpp`)*. The finished Windows app will ship through the Microsoft Store ([details](docs/SIGNING_AND_DISTRIBUTION.md)).
- **Ubuntu / Debian / Mint**: `sudo apt install -y ffmpeg adb` *(+ `sudo apt install whisper.cpp-tools` on Debian 14 testing / Ubuntu 26.10+; otherwise [build whisper.cpp](https://github.com/ggml-org/whisper.cpp))*. For Android Mobile Mode add `sudo apt install -y scrcpy` on Ubuntu / Mint (Debian's main archive has no `scrcpy` package; get it from [scrcpy releases](https://github.com/Genymobile/scrcpy/releases)).
- **Fedora**: `sudo dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm && sudo dnf install -y ffmpeg android-tools --allowerasing` (the full ffmpeg from RPM Fusion: Fedora's own `ffmpeg-free` cannot read the H.265 recordings Macs make), then `sudo dnf copr enable -y zeno/scrcpy && sudo dnf install -y scrcpy` *(Fedora has no ready-made `whisper-cli`: [build whisper.cpp](https://github.com/ggml-org/whisper.cpp))*
- **Arch / Omarchy**: `sudo pacman -S --needed ffmpeg whisper-cpp android-tools scrcpy`

> **Beginner Shortcut:** Don't want to run terminal commands? Paste this into your AI coding assistant:
> *"Check my OS and install the free local tools needed for ReelBrief (Desktop Feedback / Android / iOS mode) using my system package manager."*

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

1. Follow the short **Welcome & Setup** checklist to allow Screen Recording, allow Microphone, and pick your Save Folder.
2. Press **`⌘⇧9`** from any app to start. Talk through what you see.
3. When something is wrong, press **`⌘⇧8`** (or click **Flag**, or say “flag this”).
4. Press **`⌘⇧9`** again to stop.
5. The **Check Your Notes** window opens: remove anything that isn't feedback, fix words, mark Bug / Idea / Question / Works well. (Optional — you can turn this window off.)
6. Click **Save & Copy AI Prompt** and paste it into your AI assistant (Antigravity, Claude Code, Cursor, Lovable, v0, Bolt, Codex). The prompt asks the AI to list the issues and check with you before changing code.

*(MacBook notch tip: if your menu bar is crowded, open `ReelBrief.app` again from Spotlight or Applications to pop the menu open at your cursor.)*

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
- **[Market Positioning (2026)](docs/MARKET_POSITIONING.md)** — Honest comparison with Loom, OBS, CleanShot X, Screen Studio, and Jam.dev.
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
