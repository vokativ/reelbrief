# ReelBrief

**Show and tell for your screen. Private and free on your computer.**

Hit record. Click through your app and say what's wrong. Stop.

ReelBrief writes it up: one numbered note per thing you said, each with the screenshots that show it. Hand the folder to a developer, or paste one prompt into your AI assistant.

No typing. No manual screenshots. No uploads. No API fees.

---

## How It Works

1. **Talk.** Press **`⌘⇧9`** (**`Ctrl ⇧9`**) and talk through what you see
2. **Flag.** Something's wrong? Press **`⌘⇧8`** (**`Ctrl ⇧8`**), or just say "flag this"
3. **Stop.** Press **`⌘⇧9`** (**`Ctrl ⇧9`**) again. On macOS 26+ your notes are ready about a second later
4. **Paste.** Check the notes, then click **Save & Copy AI Prompt**

---

## How It Looks

### macOS

Everything lives in the menu bar: pick what to save, press **Record**, flag while you talk.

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

### Linux (Omarchy / Hyprland)

The same design. A small pill shows while you record: timer, flag shortcut, and a **Flag** button with a count. The pill stays out of the recording.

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

### Windows

Coming next: the same app as Linux. Screenshots once it has run on real machines. See [where it stands](docs/WINDOWS_HANDOFF.md).

---

## Why Not Just Send a Screen Recording?

A video makes someone else do the work. They have to watch all of it, scrub back, pause, and write down what you meant. An AI has it worse.

| | Screen recording (QuickTime, OBS, Loom) | ReelBrief |
| :--- | :--- | :--- |
| **What they get** | One long video | Numbered notes, each with a before/after screenshot |
| **Time to understand it** | As long as the video, or longer | A minute of reading |
| **For an AI** | Many coding assistants can't open video at all. Gemini, which can, reads 6,000–18,000 tokens per minute of video ([source](https://ai.google.dev/gemini-api/docs/tokens)) | Text and a few pictures. Any assistant can read it |
| **Short-lived things** (a toast, a flicker) | Easy to miss when scrubbing, or between the AI's 1-per-second frames | Caught and saved as their own before/after pair |
| **Your words** | Buried in the audio | Written out, where you said them |
| **Privacy** | Often uploaded to a cloud | Stays on your computer |

You still get a video when you want one: **Brief + Video** keeps it, and **Video** is a plain screen recorder.

---

## Install

- **macOS 15+ (Apple silicon)**: [ReelBrief 1.0.0](https://github.com/vokativ/reelbrief/releases/latest). Download `ReelBrief-1.0.0-macos.dmg`, open it, and drag ReelBrief to Applications. It is signed and notarized by Apple.
- **Windows**: the Microsoft Store, *coming*.
- **Arch Linux / Omarchy (x86_64, preview)**: [ReelBrief 1.0.0](https://github.com/vokativ/reelbrief/releases/tag/v1.0.0). Download `reelbrief-1.0.0-1-x86_64.pkg.tar.zst` and run `sudo pacman -U ./reelbrief-1.0.0-1-x86_64.pkg.tar.zst`, then open ReelBrief from the app launcher.
- **Other Linux distros**: packages for the major distros, aiming for their official repos, *on the way*.

Until then, Windows users and other Linux distros can build it themselves: see **Build it yourself** under [The Details](#the-details).

---

# The Details

<details open>
<summary><b>Features</b></summary>

- **Flagging.** Three ways: **`⌘⇧8`**, the **Flag** button on the recording pill, or saying "flag this". The shortcut is best: clicking the pill closes open menus and dropdowns first. Flagged moments always get a screenshot and go to the top of the AI's list.
- **Before/after shots.** When a popup opens, a toast flashes, or a layout shifts, ReelBrief saves the frame before and after, zoomed in on the change, plus a whole-screen view with the change outlined.
- **One note per thought.** Speech is split by topic and pauses, not mid-sentence.
- **Check your notes.** A review window after each recording: delete noise, fix words. Optionally sort notes into Bug / Idea / Question / Works well. On Macs with Apple Intelligence, the on-device model suggests types; the brief marks them *(suggested)* so your AI treats them as hints. Turn the window off with **Show my notes when it's done**.
- **Ready right after Stop.** On macOS 26+, speech and screen are processed *while* you record. A 6-minute recording is ready in under a second instead of ~20 s. When live speech can't run (unsupported language, Whisper), that part runs after Stop.
- **AI-safe prompt.** The brief tells your AI to look at the pictures, list the issues, and ask before changing code.
- **Clicks as steps (macOS, off by default).** **More settings & devices › Advanced.** Records when and where you clicked and which window was in front, so the AI can repeat your steps. Never records typing or reads text fields. "Name the buttons I click" (needs Accessibility) turns a position into "Clicked the Save button".
- **Record one app (macOS).** **More settings & devices › What to Record**: "Only Safari" keeps other windows and notifications out.
- **Phone & Simulator (macOS).** Plug in an Android phone or boot an iOS Simulator, then pick it under **More settings & devices › Screen or Device**. Phone screen, Mac mic and live device logs on one timeline.
- **Private.** On macOS 26+, speech uses Apple's on-device recognition and video is read with AVFoundation. On Linux and Windows, local whisper.cpp and ffmpeg do the same. Temporary videos are deleted unless you keep them.

</details>

<details>
<summary><b>Modes</b></summary>

Pick one in the menu bar window (or the Linux panel) before you record:

1. **Brief** *(default)*: notes, pictures, and one prompt for your AI. The video is deleted.
2. **Brief + Video**: the same brief, and the `.mp4` is kept.
3. **Video**: a plain `.mp4`, nothing else. On a Mac it saves to `~/Movies/ReelBrief/`.

To choose every time, turn on **Ask which mode to use** in **More settings & devices**.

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

- **Windows (`winget`)**: `winget install Gyan.FFmpeg Google.PlatformTools Genymobile.scrcpy`, plus `whisper-cli` from [whisper.cpp](https://github.com/ggml-org/whisper.cpp). The finished app will ship through the Microsoft Store ([details](docs/SIGNING_AND_DISTRIBUTION.md)).
- **Ubuntu / Debian / Mint**: `sudo apt install -y ffmpeg adb`, plus `sudo apt install whisper.cpp-tools` on Debian 14 testing / Ubuntu 26.10+ (otherwise [build whisper.cpp](https://github.com/ggml-org/whisper.cpp)). For Android add `sudo apt install -y scrcpy` on Ubuntu / Mint; Debian has no `scrcpy` package, so use [scrcpy releases](https://github.com/Genymobile/scrcpy/releases).
- **Fedora**: `sudo dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm && sudo dnf install -y ffmpeg android-tools --allowerasing` (RPM Fusion's full ffmpeg: Fedora's `ffmpeg-free` can't read the H.265 videos Macs make), then `sudo dnf copr enable -y zeno/scrcpy && sudo dnf install -y scrcpy`. Fedora has no ready-made `whisper-cli`: [build whisper.cpp](https://github.com/ggml-org/whisper.cpp).
- **Arch / Omarchy**: `sudo pacman -S --needed ffmpeg whisper-cpp android-tools scrcpy`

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
