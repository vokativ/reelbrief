# ReelBrief

**Record your screen and voice on Mac to turn spoken feedback into written notes and automatic before/after screenshots — 100% private and free on your Mac.**

Instead of typing long bug reports and manually taking screenshots, just press **`⌘⇧9`**, click through your app while talking naturally, and press **`⌘⇧9`** again. ReelBrief automatically writes down what you said, pulls out matching screenshots (including side-by-side **BEFORE | AFTER** comparisons whenever something changed on screen), and saves everything neatly in one folder ready to hand to a teammate or AI assistant.

It also works as a fast, lightweight **Video Only** Mac screen recorder whenever you just want to save a clean `.mp4` video.

---

## Why People Use ReelBrief

- **Talk instead of typing** — Point at bugs, layout issues, or ideas while speaking naturally.
- **Automatic before/after screenshots** — Whenever a popup opens, a page changes, or an error appears right before you comment, ReelBrief automatically pairs the "before" and "after" frames side by side in one clear image. When the screen stays still, it keeps just one clean screenshot.
- **100% private and free** — Everything runs right on your Mac. No cloud uploads, no subscriptions, and no extra AI fees. Temporary video files are deleted automatically unless you choose to keep them.
- **Simple Video Only mode** — Need a regular screen recording? Pick **Video Only** and save straight to your Movies folder.

---

## Three Recording Modes

When you press **`⌘⇧9`** (or click **Start Recording** in the menu bar), ReelBrief lets you pick how to save that recording:

1. **Feedback Notes & Screenshots** *(default)* — Writes down what you said, pulls out matching before/after screenshots into your chosen folder, and deletes the temporary video file.
2. **Feedback Notes + Keep Video** — Does all of the above and keeps the full `.mp4` video too.
3. **Video Only** — Saves a regular `.mp4` screen recording straight to `~/Movies/ReelBrief/` (no written notes, no screenshots, and no project folder needed).

You can check **"Don't ask next time"** (or toggle **Ask Before Recording** in the menu bar) if you prefer to start recording immediately with your favorite mode.

---

## Quick Start

### 1. What You Need

- A Mac running **macOS 15 or newer** (Apple Silicon recommended)
- [Homebrew](https://brew.sh) installed, plus two free tools:
  ```bash
  brew install ffmpeg whisper-cpp
  ```
- Apple's Command Line Tools (if not already installed):
  ```bash
  xcode-select --install
  ```

### 2. Install & Build

```bash
git clone https://github.com/vokativ/reelbrief.git
cd reelbrief
./scripts/build-app.sh
```

This builds `ReelBrief.app` into your `~/Applications` folder and downloads the offline speech-to-text file (~148 MB) so everything works without an internet connection.

### 3. Open & Set Up

```bash
open ~/Applications/ReelBrief.app
```

- On your first launch, a **Welcome & Setup** window walks you through allowing **Screen Recording**, allowing **Microphone**, and picking your **Save Folder**.
- You can reopen this guide anytime from the menu bar via **How to Use & Setup...**.
- **MacBook notch tip:** If your menu bar is crowded and the icon hides behind the notch, simply open `ReelBrief.app` again (from Spotlight or Applications) and the menu will pop right up at your cursor.

### 4. Record & Share

1. Press **`⌘⇧9`** from any app (or click the record icon in the top-right menu bar).
2. Click through your app and talk through what you notice.
3. Press **`⌘⇧9`** again to stop. You'll get a Mac notification as soon as your notes and screenshots are ready.
4. Click **Copy AI Assistant Prompt** in the menu bar and paste it into your AI assistant (Antigravity, Claude Code, Cursor, Codex, etc.), or click **Open Latest Feedback Folder** to browse the notes and screenshots yourself.

---

## What Gets Saved

Each feedback session creates a clean folder inside your chosen project under `feedback/latest/`:

- **`FEEDBACK.md`** — Your timestamped spoken notes paired with inline screenshots.
- **`screenshots/`** — Crisp full-resolution screenshots (single shots for still screens, and side-by-side **BEFORE | AFTER** images when something changed).
- **`transcript.md`** — The full written transcript of everything you said.
- **`session.json`** — Structured session data (timestamps and screenshot filenames).

*(When you use **Copy AI Assistant Prompt**, it also reminds your coding assistant to add `feedback/` to `.gitignore` so your private screenshots and notes aren't accidentally committed to Git.)*

---

## Roadmap & Future Plans

We've documented architecture plans for expanding ReelBrief beyond macOS desktop recording:

- **[Cross-Platform Plan (Windows & Linux)](docs/CROSS_PLATFORM_PLAN.md)** — Bringing 100% local screen/voice capture, GPU-accelerated offline transcription, and before/after screenshot stitching to Windows 11 and Linux (Wayland & X11).
- **[Mobile Device Mode Plan (iOS & Android)](docs/MOBILE_DEVICE_MODE_PLAN.md)** — Plugging in an iPhone or Android phone (or Simulator/Emulator) to capture the phone screen, your voice, and live device logs on one synchronized timeline.

---

<details>
<summary>For Developers & CLI Usage</summary>

### How It Works Under the Hood

- **Capture:** Native macOS `LSUIElement` menu bar app built in Swift 6 using `ScreenCaptureKit` (`SCRecordingOutput`) and Carbon global hotkeys (`⌘⇧9`).
- **Speech-to-Text:** Runs `whisper.cpp` (`ggml-base.en.bin`) locally via `/opt/homebrew/bin/whisper-cli` on Apple Metal, coalescing speech fragments into coherent feedback moments.
- **Visual Diffing & Stitching:** For each feedback moment at timestamp `t`, `FeedbackCore` extracts frames at `t-6s`, `t-3s`, `t-1s`, and `t` via `ffmpeg` and compares them locally with CoreGraphics tiled luminance diffing. Real UI transitions produce a side-by-side `BEFORE | AFTER` PNG; static screens keep a single deduplicated PNG.

### Standalone CLI (`reelbrief-process`)

`scripts/build-app.sh` also installs a symlink at `~/.local/bin/reelbrief-process` so you can process any existing `.mp4` from the terminal:

```bash
reelbrief-process /path/to/recording.mp4 \
  --project /path/to/your/repo \
  --sensitivity medium
```

Flags:
- `--project <dir>` — Target project directory where `feedback/<session>/` and `feedback/latest` will be written (required)
- `--sensitivity low|medium|high` — Visual diff sensitivity preset (default: `medium`)
- `--model <path>` — Custom `whisper.cpp` GGML model path (default: `~/Library/Application Support/ReelBrief/models/ggml-base.en.bin`)
- `--keep-video` — Keep the input `.mp4` instead of deleting it after processing
- `--download-model` — Download `ggml-base.en.bin` automatically if missing

### Project Layout

```text
Package.swift
Resources/
├── Info.plist
├── AppIcon.png
└── AppIcon.icns
docs/
├── CROSS_PLATFORM_PLAN.md
└── MOBILE_DEVICE_MODE_PLAN.md
scripts/build-app.sh
Sources/
├── FeedbackCore/          # Audio extraction, WhisperRunner, FrameExtractor,
│                          # ImageDiffAndStitcher, MarkdownReportWriter, SessionProcessor
├── FeedbackRecorderApp/   # Native macOS menu bar app (SwiftUI + AppKit + ScreenCaptureKit)
└── feedback-process/      # Standalone CLI executable
Tests/
└── FeedbackCoreTests/     # Unit tests for coalescing, diffing, stitching, and report writing
```

### Build & Test

```bash
swift build
swift test
```

</details>

---

## License

MIT — see [LICENSE](LICENSE).
