# ReelBrief

## Say it while you see it.

Trying out an app you built with AI? Press **Record** and use it as you normally would. Say what you like, what feels wrong, and what you wish would happen.

> “I like these switches. Keep them. But when I hit Save, the message disappears before I can read it. Did it work?”

ReelBrief records your screen and voice. When you stop, you get numbered notes with screenshots. You don't have to pause to take pictures or explain it all again later.

**Free. No account.** ReelBrief makes the notes on your computer and uploads nothing.

[Get it from the Microsoft Store](https://apps.microsoft.com/detail/9n6x3zpkld3q) · [Download for Mac](https://github.com/vokativ/reelbrief/releases/download/v1.2.0/ReelBrief-1.2.0-macos.dmg) · [Arch Linux preview](#install)

The Mac download is signed by the developer and notarized by Apple. [Check which Macs and PCs it runs on](#install).

<p align="center">
  <img src="docs/screenshots/windows/notes.png" width="760" alt="Check Your Notes window: three numbered notes, each with its screenshots, and the Save & Copy AI Prompt button">
</p>
<p align="center"><sub>Check your notes, fix a word, or mark something you want to keep as “Works well.”</sub></p>

## What did that message say?

By the time you reach for a screenshot, it's gone. ReelBrief can show you what was on screen just before the message appeared and while it was visible.

<p align="center">
  <img src="docs/screenshots/windows/before-after.png" width="760" alt="The same screen before and after a green Settings saved message appears. The full view shows where it appeared.">
</p>
<p align="center"><sub>It said “Settings saved.” Now you can show exactly which message should stay on screen longer.</sub></p>

## Try it on your own app

1. **Choose what to save.** Leave **Brief** selected for notes and pictures. Choose **Brief + Video** to keep the recording too. Press **Record**.
2. **Think out loud.** Try a real task, like changing your settings. Say what you expected and what happened instead.
3. **Say “flag this”** when you want to mark a moment as important. You can also press **Flag**.
4. **Press Stop.** Read through the notes. Fix any words ReelBrief misheard or remove a comment you don't need.

**Trying a phone app?** Choose your phone in ReelBrief and talk into your computer's microphone while you use the app. Connect an Android phone by cable or Wi-Fi. On a Mac, you can also connect an iPhone by cable.

## Use your feedback

- **With an AI assistant on your computer** — Click **Save & Copy AI Prompt** and paste it into your assistant. The message tells it where to find the notes and pictures. It needs access to that folder.
- **In a web chat or with another person** — Click **Open Folder**. Save any edits, then open `FEEDBACK.md` in that folder. Copy the comments you want and attach the matching pictures from `screenshots`. The copied prompt alone won't give a web chat your files.

Check what you share. The full folder can still contain the original transcript and pictures from notes you removed.

## Find the controls

| Action | Mac | Windows |
| --- | --- | --- |
| Start or stop recording | `⌘ Shift 9` | `Ctrl+Shift+9` |
| Flag a moment | `⌘ Shift 8` | `Ctrl+Shift+8` |

On Linux, open **Setup** to check which shortcuts your desktop supports.

<details>
<summary><b>Mac</b> · Open ReelBrief from the menu bar</summary>

Click the ReelBrief icon at the top of your screen. Choose what to save and press **Record**.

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

The first time you open ReelBrief, **Setup & How to Use** helps you allow access to your screen and microphone and choose where to save your notes.

<p align="center">
  <img src="docs/screenshots/macos/setup.png" width="600" alt="Setup window: talk, flag, paste; permissions granted; Brief mode chosen; save folder">
</p>

</details>

<details>
<summary><b>Windows</b> · Look for ReelBrief near the clock</summary>

Click the ReelBrief icon near the clock. Choose a screen or an Android phone and press **Record**.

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

The timer and **Flag** button stay out of the recording. When you stop, **Check Your Notes** opens.

</details>

<details>
<summary><b>Linux</b> · Arch and Omarchy preview</summary>

The floating bar shows the timer and how many moments you've flagged. On Hyprland it can leave a black patch in the recording. Move it to a spare corner or hide it in Settings.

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

## Install

**Windows 10 or 11** · [Get ReelBrief from the Microsoft Store](https://apps.microsoft.com/detail/9n6x3zpkld3q). It includes everything you need to record your screen and take notes in English. Requires a 64-bit Intel or AMD PC with Windows 10 version 2004 or later.

**Mac with Apple silicon** · [Download ReelBrief for macOS 15 or later](https://github.com/vokativ/reelbrief/releases/download/v1.2.0/ReelBrief-1.2.0-macos.dmg). Open the download and drag ReelBrief into Applications. On macOS 26 or later, speech recognition is built in. On macOS 15, [set up speech recognition](docs/REQUIREMENTS_AND_SETUP.md#mode-2-feedback-notes--screenshots-desktop) first.

<details>
<summary><b>Arch Linux and Omarchy</b> · Preview for x86_64</summary>

[Download the Arch package](https://github.com/vokativ/reelbrief/releases/download/v1.2.0/reelbrief-1.2.0-1-x86_64.pkg.tar.zst). Update your system with `sudo pacman -Syu`, then run `sudo pacman -U ./reelbrief-1.2.0-1-x86_64.pkg.tar.zst` from your download folder.

Open ReelBrief from the app launcher. In **Setup**, select **Download English speech file**. This one-time download (148 MB) lets ReelBrief turn speech into text on your computer. See the [release notes](https://github.com/vokativ/reelbrief/releases/tag/v1.2.0) for shortcuts and known limitations.

</details>

## Tips for your first recording

- **Keep a menu open.** Say “flag this” or use the keyboard shortcut. Clicking the **Flag** button can close the menu you want to show.
- **Start a new note.** Pause for a few seconds between thoughts. If two things matter, flag each one as you go.
- **Keep other apps out of view.** On Mac or Windows, choose one app under **What to record**. On Linux with Wayland, choose **One window**.
- **Sort your notes.** In **Check Your Notes**, you can label a comment **Bug**, **Idea**, **Question**, or **Works well**. You can change any label ReelBrief suggests.

<details>
<summary><b>What happens to my recording?</b></summary>

- **Brief** is the default. ReelBrief saves your notes and pictures, then deletes the temporary video.
- **Brief + Video** keeps the video with your notes and pictures.
- **Video** records a video without making notes. Find it in Movies/ReelBrief on a Mac or Videos/ReelBrief on Windows and Linux.

ReelBrief turns your speech into text on your computer. What you send to an AI assistant or another person is up to you. [Read about privacy](PRIVACY.md).

</details>

## What are you building?

I made ReelBrief for my own apps. I'd love to meet other people building things with AI. [Tell me what you're making](https://github.com/vokativ/reelbrief/issues/new) and what was hard to explain. A few words are enough. GitHub posts are public, so leave out private details.

---

## For developers

Walk through a build once and give your coding assistant a local folder of timestamped notes, screenshots and optional device logs. No API key is needed to make a brief.

Choose a save folder your assistant can read. **Save & Copy AI Prompt** points it to the notes for that session. The prompt asks it to review the images, list issues, ask about anything unclear, then fix issues one at a time, starting with flagged notes.

<details>
<summary><b>What's in the folder</b></summary>

Open `<your-folder>/feedback/latest/` to find the most recent brief.

- **`FEEDBACK.md`** includes an overview and a section for each note with links to its pictures. Where available, it includes the app, window, steps and device logs.
- **`screenshots/`** contains time-stamped stills or before-and-after pairs. For small changes, look for a close-up and a full-screen view with the change outlined in red.
- **`transcript.md`** contains the full transcript with timestamps and flags.
- **`session.json`** stores the session data. **`events.json`**, when present, records events such as clicks and flags.

ReelBrief adds a `.gitignore` to `feedback/` to help keep recordings out of Git.

</details>

<details>
<summary><b>Capture clicks and device logs</b></summary>

- **Clicks on Mac and Windows.** Turn on **Add my clicks as steps** under **Advanced** to record click locations and the active window. Enable **Name the buttons I click** for labels such as “Clicked Save.” On Mac, this needs Accessibility permission. Click tracking is off by default.
- **Android.** Connect over USB or Wi-Fi. ReelBrief can include logs from `adb logcat` around each note.
- **iPhone and iOS Simulator on Mac.** Use a USB cable for a physical iPhone. Screen capture works without extra tools. Install `libimobiledevice` for optional iPhone logs. For the simulator, start a device in Xcode.

</details>

<details>
<summary><b>What to install, by mode</b></summary>

See the [setup guide](docs/REQUIREMENTS_AND_SETUP.md) for more detail.

| Mode | macOS |
| :--- | :--- |
| **Video** | Nothing. Uses ScreenCaptureKit (screen, mic, system audio). |
| **Brief / Brief + Video** | macOS 26+: nothing. macOS 15: `brew install whisper-cpp` (the ~148 MB voice model downloads on its own). |
| **Android phone** | Download the Android helper in Settings or run `brew install android-platform-tools scrcpy`. |
| **iOS Simulator** | Xcode (provides `xcrun simctl`) |

- **Windows** — The Store app includes ffmpeg, Whisper and the English voice model. For Android, download the helper if ReelBrief offers it or run `winget install Google.PlatformTools Genymobile.scrcpy`. Building from source also needs `winget install Gyan.FFmpeg` and `whisper-cli` from [whisper.cpp](https://github.com/ggml-org/whisper.cpp).
- **Ubuntu / Debian / Mint**: `sudo apt install -y ffmpeg adb`, plus `sudo apt install whisper.cpp-tools` on Debian 14 testing / Ubuntu 26.10+ (otherwise [build whisper.cpp](https://github.com/ggml-org/whisper.cpp)). For Android add `sudo apt install -y scrcpy` on Ubuntu / Mint; Debian has no `scrcpy` package, so use [scrcpy releases](https://github.com/Genymobile/scrcpy/releases).
- **Fedora**: `sudo dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm && sudo dnf install -y ffmpeg android-tools --allowerasing` (RPM Fusion's full ffmpeg: Fedora's `ffmpeg-free` can't read the H.265 videos Macs make), then `sudo dnf copr enable -y zeno/scrcpy && sudo dnf install -y scrcpy`. Fedora has no ready-made `whisper-cli`: [build whisper.cpp](https://github.com/ggml-org/whisper.cpp).
- **Arch / Omarchy**: the ReelBrief package installs everything for briefs except the voice model, which you download in Setup. For Android phones add `sudo pacman -S --needed android-tools scrcpy`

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
- [v1.3 review handoff, web share & pointer halo](docs/V1_3_HANDOFF_AND_REVIEW_PLAN.md): stamped picture IDs, cleaner prompts, Share for Web tools, pointer halo on Flag.
- [Cross-platform plan](docs/CROSS_PLATFORM_PLAN.md): native GUI vs. Tauri, tray roadmap.
- [Mobile device mode](docs/MOBILE_DEVICE_MODE_PLAN.md): phone screen + voice + device logs.
- [NPU acceleration](docs/NPU_ACCELERATION_PLAN.md): local hardware acceleration per platform.
- [Windows handoff](docs/WINDOWS_HANDOFF.md): what was checked, and the first run on Windows.

</details>

---

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

"ReelBrief" and its icon are not covered by the license grant for use as the name or branding of modified versions (Apache-2.0 §6). If you fork it, please rename your version.
