# ReelBrief

**Show and tell for your screen. Private and free on your computer.**

Hit record. Click through your app and say what's wrong. Stop.

ReelBrief writes it up: one numbered note per thing you said, each with the screenshots that show it. Hand the folder to a developer, or paste one prompt into your AI assistant.

No typing. No manual screenshots. No uploads. No API fees.

**Get ReelBrief** · [Windows (Microsoft Store)](https://apps.microsoft.com/detail/9n6x3zpkld3q) · [macOS (Apple silicon)](https://github.com/vokativ/reelbrief/releases/download/v1.0.0/ReelBrief-1.0.0-macos.dmg) · [Arch Linux (preview)](#install)

<p align="center">
  <img src="docs/screenshots/windows/notes.png" width="760" alt="Check Your Notes window: three numbered notes, each with its screenshots, and the Save & Copy AI Prompt button">
</p>
<p align="center"><sub>What you get after a recording, shown on Windows. macOS and Linux have the same window.</sub></p>

---

## How It Works

1. **Talk.** Press **`⌘⇧9`** on a Mac or **`Ctrl+Shift+9`** on Windows, and talk through what you see
2. **Flag.** Something's wrong? Press **`⌘⇧8`** or **`Ctrl+Shift+8`**, or just say "flag this"
3. **Stop.** Press the first shortcut again. On macOS 26+ your notes are ready about a second later; on Windows and Linux it takes a few seconds
4. **Paste.** Check the notes, then click **Save & Copy AI Prompt**

On Linux, use the **Record** and **Flag** buttons, or bind the shortcuts in your desktop's keyboard settings. Setup shows how.

---

## How It Looks

The same design everywhere. Open a system to see its recorder.

<details>
<summary><b>macOS</b>: lives in the menu bar</summary>

Pick what to save, press **Record**, flag while you talk.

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

The first launch opens **Setup & How to Use**: permissions, modes and where briefs go, in one window.

<p align="center">
  <img src="docs/screenshots/macos/setup.png" width="600" alt="Setup window: talk, flag, paste; permissions granted; Brief mode chosen; save folder">
</p>

</details>

<details>
<summary><b>Windows</b>: a tray icon and a panel</summary>

Click the tray icon to open the panel. Pick a mode and a screen, or a plugged-in Android phone. Press **Record** or **`Ctrl+Shift+9`**.

<table>
  <tr>
    <td><img src="docs/screenshots/windows/panel-ready.png" width="300" alt="Panel by the tray: Brief, Brief + Video and Video modes, the screen and phone list, and the Record button"></td>
    <td><img src="docs/screenshots/windows/pill.png" width="460" alt="Recording pill over an app: timer, two flags, and the Flag button"></td>
  </tr>
  <tr>
    <td align="center">Ready</td>
    <td align="center">Recording, two flags</td>
  </tr>
</table>

The pill stays out of the recording. When you stop, **Check Your Notes** opens.

</details>

<details>
<summary><b>Linux</b> (Omarchy / Hyprland): the same app as Windows</summary>

A small pill shows while you record: timer, flag shortcut, and a **Flag** button with a count. On Hyprland the recording shows a black patch where the pill sits, so park it in a corner you don't need. Other desktops may show the pill itself.

<p align="center">
  <img src="docs/screenshots/linux/pill-flagged-dark.png" width="380" alt="Recording pill: 00:05, two flags">
  <img src="docs/screenshots/linux/pill-flagged-lit-dark.png" width="380" alt="Recording pill right after the flag shortcut: the key caps and Flag button light up">
</p>

The panel opens from the tray. It follows your light or dark setting.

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

</details>

---

## Why Not Just Send a Screen Recording?

Most of a recording is not the problem: mouse travel, loading, pauses. The few seconds that matter are somewhere inside it.

A person has to watch all of it, scrub back, and write down what you meant. An AI has to take in every second too. That is slow, and you pay for every second in tokens, including the ones where nothing happens. Many coding assistants can't open video at all.

ReelBrief keeps only what matters: what you said, and the screenshots that show it.

| | Screen recording (QuickTime, OBS, Loom) | ReelBrief |
| :--- | :--- | :--- |
| **What they get** | One long video | Numbered notes, each with a before/after screenshot |
| **Time to understand it** | As long as the video, or longer | A minute of reading |
| **Sending it to an AI** | Many coding assistants can't open video. Gemini can, and counts about 6,000 tokens per minute of video, or 18,000 at high resolution ([source](https://ai.google.dev/gemini-api/docs/tokens)) | Text and a few pictures. Its size depends on how many notes you made, not on how long you recorded |
| **Short-lived things** (a toast, a flicker) | Easy to miss when scrubbing, or between the AI's 1-per-second frames | Caught and saved as their own before/after pair |
| **Your words** | Buried in the audio | Written out, where you said them |
| **Privacy** | Often uploaded to a cloud | Stays on your computer |

<p align="center">
  <img src="docs/screenshots/windows/before-after.png" width="760" alt="A toast that was on screen for a moment: the before picture, the after picture, and the whole screen with the change outlined">
</p>
<p align="center"><sub>A toast that flashed by, saved as its own before/after pair.</sub></p>

You still get a video when you want one: **Brief + Video** keeps it, and **Video** is a plain screen recorder.

---

## Install

- **macOS 15+ (Apple silicon)** — [Download the signed and notarized disk image](https://github.com/vokativ/reelbrief/releases/download/v1.0.0/ReelBrief-1.0.0-macos.dmg), open it, and drag ReelBrief to Applications.
- **Windows 10 (version 2004 or later) and 11, x64** — [Install ReelBrief for free from the Microsoft Store](https://apps.microsoft.com/detail/9n6x3zpkld3q). The app includes the screen recorder and English speech model.
- **Arch Linux / Omarchy (x86_64, preview)** — [Download the Arch package](https://github.com/vokativ/reelbrief/releases/download/v1.1.0/reelbrief-1.1.0-1-x86_64.pkg.tar.zst). Update your system first (`sudo pacman -Syu`), then from your download folder run `sudo pacman -U ./reelbrief-1.1.0-1-x86_64.pkg.tar.zst` and open ReelBrief from the app launcher. For spoken notes, open Setup and press **Download English speech file** (148 MB, once): it turns your voice into text on your computer. See the [release notes](https://github.com/vokativ/reelbrief/releases/tag/v1.1.0) for shortcuts and known limitations.
- **Other Linux distros**: packages for the major distros, aiming for their official repos, *on the way*.

To build from source on Windows or Linux, see **Build it yourself** under [The Details](#the-details).

---

# The Details

<details open>
<summary><b>Features</b></summary>

- **Flagging.** Three ways: the shortcut (**`⌘⇧8`**, or **`Ctrl+Shift+8`** on Windows), the **Flag** button on the recording pill, or saying "flag this". The shortcut is best: clicking the pill closes open menus and dropdowns first. Flagged moments always get a screenshot and go to the top of the AI's list.
- **Before/after shots.** When a popup opens, a toast flashes, or a layout shifts, ReelBrief saves the frame before and after, zoomed in on the change, plus a whole-screen view with the change outlined.
- **One note per thought.** Speech is split by topic and pauses, not mid-sentence.
- **Check your notes.** A review window after each recording: delete noise, fix words. Optionally sort notes into Bug / Idea / Question / Works well; ReelBrief suggests a type (on Macs with Apple Intelligence, the on-device model does). The brief marks suggestions *(suggested)* so your AI treats them as hints. Turn the window off with **Show my notes when it's done** (macOS) or **Check notes after each recording** (Windows, Linux).
- **Ready right after Stop.** On macOS 26+, speech and screen are processed *while* you record. A 6-minute recording is ready in under a second instead of ~20 s. When live speech can't run (unsupported language, Whisper), that part runs after Stop. On Windows and Linux, notes are made after Stop.
- **AI-safe prompt.** The brief tells your AI to look at the pictures, list the issues, and ask before changing code.
- **Clicks as steps (macOS and Windows, off by default).** macOS: **More settings & devices › Advanced**. Windows: **Settings › Advanced › Add my clicks as steps**. Records when and where you clicked and which window was in front, so the AI can repeat your steps. Never records typing or reads text fields. "Name the buttons I click" turns a position into "Clicked the Save button" (macOS needs Accessibility for it).
- **Record one app (macOS and Windows).** macOS: **More settings & devices › What to Record**, e.g. "Only Safari". Windows: **Settings › What to record**. Other windows and notifications stay out.
- **Phone & Simulator.** Plug in an Android phone (USB or Wi-Fi) or an iPhone (USB cable only — wireless iPhone capture is not supported). On a Mac you can also boot an iOS Simulator. Phone screen, your microphone and live device logs on one timeline. On macOS, ReelBrief uses your existing `adb`/`scrcpy` (including Android Studio) or offers a one-click ~13 MB Android helper download in Settings.
- **Private.** On macOS 26+, speech uses Apple's on-device recognition and video is read with AVFoundation. On Linux and Windows, local whisper.cpp and ffmpeg do the same; the Windows Store app includes both. Temporary videos are deleted unless you keep them.

</details>

<details>
<summary><b>Modes</b></summary>

Pick one in the menu bar window (macOS) or the panel (Windows, Linux) before you record:

1. **Brief** *(default)*: notes, pictures, and one prompt for your AI. The video is deleted.
2. **Brief + Video**: the same brief, and the `.mp4` is kept.
3. **Video**: a plain `.mp4`, nothing else. On a Mac it saves to `~/Movies/ReelBrief/`; on Windows and Linux, to `Videos/ReelBrief`.

To choose every time, turn on **Ask which mode to use** in **More settings & devices** (macOS) or **Settings** (Windows, Linux).

</details>

<details>
<summary><b>What gets saved</b></summary>

Each brief goes into `<your-folder>/feedback/latest/`:

- **`FEEDBACK.md`**: instructions for the AI, a "notes at a glance" table, then one section per note: what you said, where (app/window), the steps you clicked, its screenshots, and collapsible device logs for phone/simulator recordings.
- **`screenshots/`**: `01a-before.png` / `01a-after.png` (zoomed in when the change is small), `01a-context.png` (whole screen, change outlined in red), or a single `01a.png`. Each image has a time label. Clicks show as a ring.
- **`transcript.md`**: the full timestamped transcript with 🚩 flags.
- **`session.json`** / **`events.json`**: structured data (notes, words, clicks, flags).

`feedback/` gets its own `.gitignore` (`*`), so recordings never end up in your repo.

</details>

<details>
<summary><b>What to install, by mode</b></summary>

Everything is free and runs locally. Full commands per OS: [docs/REQUIREMENTS_AND_SETUP.md](docs/REQUIREMENTS_AND_SETUP.md).

| Mode | macOS |
| :--- | :--- |
| **Video** | Nothing. Uses ScreenCaptureKit (screen, mic, system audio). |
| **Brief / Brief + Video** | macOS 26+: nothing. macOS 15: `brew install whisper-cpp` (the ~148 MB voice model downloads on its own). |
| **Android phone** | `brew install android-platform-tools scrcpy` |
| **iOS Simulator** | Xcode (provides `xcrun simctl`) |

- **Windows (Store app)**: nothing for briefs or video: ffmpeg, whisper and the English voice model are in the app. Android phone mode needs `winget install Google.PlatformTools Genymobile.scrcpy`. Building from source also needs `winget install Gyan.FFmpeg` and `whisper-cli` from [whisper.cpp](https://github.com/ggml-org/whisper.cpp).
- **Ubuntu / Debian / Mint**: `sudo apt install -y ffmpeg adb`, plus `sudo apt install whisper.cpp-tools` on Debian 14 testing / Ubuntu 26.10+ (otherwise [build whisper.cpp](https://github.com/ggml-org/whisper.cpp)). For Android add `sudo apt install -y scrcpy` on Ubuntu / Mint; Debian has no `scrcpy` package, so use [scrcpy releases](https://github.com/Genymobile/scrcpy/releases).
- **Fedora**: `sudo dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm && sudo dnf install -y ffmpeg android-tools --allowerasing` (RPM Fusion's full ffmpeg: Fedora's `ffmpeg-free` can't read the H.265 videos Macs make), then `sudo dnf copr enable -y zeno/scrcpy && sudo dnf install -y scrcpy`. Fedora has no ready-made `whisper-cli`: [build whisper.cpp](https://github.com/ggml-org/whisper.cpp).
- **Arch / Omarchy**: the ReelBrief package installs everything for briefs except the voice model, which you download in Setup. For Android phones add `sudo pacman -S --needed android-tools scrcpy`

Don't want to run commands? Paste this into your AI coding assistant:
*"Check my OS and install the free local tools needed for ReelBrief (desktop briefs / Android / iOS Simulator) using my system package manager."*

</details>

<details>
<summary><b>Build it yourself</b></summary>

**macOS** (15 or later; Apple Silicon recommended). Building needs Xcode 26 (the macOS 26 SDK, for the Speech code); the app still runs on macOS 15.

```bash
git clone https://github.com/vokativ/reelbrief.git
cd reelbrief
./scripts/build-app.sh
open ~/Applications/ReelBrief.app
```

- `build-app.sh` builds `~/Applications/ReelBrief.app` and installs the `reelbrief-process` CLI. On macOS 15 it also downloads the Whisper voice model (~148 MB) and a small silence detector (<1 MB) that keeps word timing accurate.
- Follow the setup window. Pick your project folder as the save folder, so your AI finds the brief.
- Menu bar icon hidden behind the MacBook notch? Open `ReelBrief.app` again from Spotlight. It opens **Setup & How to Use**.

**Linux and Windows**: build the desktop app from [`cross-platform/desktop/`](cross-platform/desktop/README.md). It needs Qt 6 and the Rust engine in [`cross-platform/`](cross-platform/README.md).

</details>

<details>
<summary><b>CLI and tests</b></summary>

```bash
reelbrief-process /path/to/recording.mp4 \
  --project /path/to/your/repo \
  --sensitivity medium
```

- `--events <events.json>`: flags/clicks recorded alongside the video
- `--engine auto|apple|whisper`: speech engine (auto = Apple on macOS 26+, else Whisper)
- `--language <id>`: spoken language, e.g. `en-US`, `de-DE` (default: the Mac's language)
- `--model <path>`: custom `whisper.cpp` GGML model (Whisper only)
- `--keep-video`: keep the `.mp4` after processing
- `--download-model`: download `ggml-base.en.bin` if missing
- `--audio <wav>`: separate microphone audio (phone/simulator)
- `--logs <file>`: device log file (`--log-format android|ios`, `--start-epoch <sec>`)

```bash
swift build && swift test               # macOS app
cd cross-platform && cargo test         # shared Rust engine
```

Linux screenshots come from the running app via `cross-platform/desktop/tools/live-shots.sh` (records nothing, leaves your settings alone).

</details>

<details>
<summary><b>Plans and design docs</b></summary>

- [System tools & dependencies](docs/REQUIREMENTS_AND_SETUP.md): per-mode install commands for macOS, Windows, Linux.
- [Windows & Linux parity](docs/PLATFORM_PARITY.md): what the Mac app does that Windows/Linux doesn't yet.
- [Linux & Windows feasibility](docs/LINUX_WINDOWS_FEASIBILITY.md): per-desktop integration, recorder plan, Windows risks.
- [Can Windows & Linux be "nothing to install"?](docs/NATIVE_TOOLS_RESEARCH.md): built-in OS tools per setup and hardware.
- [Linux packaging](docs/LINUX_PACKAGING.md): .deb/.rpm/AUR, pinned tools, CI budget.
- [Design lessons](docs/DESIGN_LESSONS.md): what we take from Not Boring's apps.
- [Signing & distribution](docs/SIGNING_AND_DISTRIBUTION.md): Developer ID notarization, Microsoft Store (MSIX), Linux packages.
- [Cross-platform Rust engine](cross-platform/README.md): `reelbrief-core` + `reelbrief-cli`.
- [UX & communication plan](docs/UX_COMMUNICATION_PLAN.md): plain-English messaging, progressive disclosure.
- [Cross-platform plan](docs/CROSS_PLATFORM_PLAN.md): native GUI vs. Tauri, tray roadmap.
- [Mobile device mode](docs/MOBILE_DEVICE_MODE_PLAN.md): phone screen + voice + device logs.
- [NPU acceleration](docs/NPU_ACCELERATION_PLAN.md): local hardware acceleration per platform.
- [Windows handoff](docs/WINDOWS_HANDOFF.md): what was checked, and the first run on Windows.

</details>

---

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

Privacy: everything stays on your computer. See [PRIVACY.md](PRIVACY.md).

"ReelBrief" and its icon are not covered by the license grant for use as the name or branding of modified versions (Apache-2.0 §6). If you fork it, please rename your version.
