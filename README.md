# ReelBrief

**Show and tell for your screen. Private and free on your Mac.**

Record your screen while you talk. ReelBrief writes down your words and grabs matching screenshots. When something changes on screen, it pairs the **BEFORE** and **AFTER** frames side by side.

Hand the folder to a teammate or paste one prompt into your AI assistant. No typing long bug reports. No manual screenshots. No cloud uploads. No API fees.

---

## Why Use ReelBrief

- **Talk, don't type.** Point at bugs and ideas while speaking naturally.
- **Automatic before/after shots.** When a popup opens or a layout shifts, ReelBrief stitches both frames into one image. When the screen stays still, it keeps one clean shot.
- **100% on your Mac.** Voice transcription and image comparison run locally. Temporary videos delete automatically unless you keep them.
- **Video Only mode.** Need a plain `.mp4` screen recording? Pick **Video Only** and save straight to `~/Movies/ReelBrief/`.
- **Phone & Simulator mode.** Plug in an Android phone or boot an iOS Simulator. ReelBrief captures the phone screen, your Mac mic, and live device logs on one timeline.

---

## Three Recording Modes

Press **`⌘⇧9`** (or click **Start Recording** in the menu bar) and pick one:

1. **Feedback Notes & Screenshots** *(default)* — Writes your notes, grabs before/after screenshots, and deletes the video.
2. **Feedback Notes + Keep Video** — Writes your notes, grabs screenshots, and keeps the `.mp4`.
3. **Video Only** — Saves a plain `.mp4` to `~/Movies/ReelBrief/`. No notes or screenshots.

Check **"Don't ask next time"** to skip the prompt and start right away.

---

## Quick Start

### 1. Prerequisites

- **macOS 15+** (Apple Silicon recommended)
- [Homebrew](https://brew.sh) + two free tools:
  ```bash
  brew install ffmpeg whisper-cpp
  ```
- Xcode Command Line Tools:
  ```bash
  xcode-select --install
  ```

### 2. Build & Install

```bash
git clone https://github.com/vokativ/reelbrief.git
cd reelbrief
./scripts/build-app.sh
```

This builds `~/Applications/ReelBrief.app`, installs the `reelbrief-process` CLI, and downloads the offline voice model (~148 MB).

### 3. Open & Record

```bash
open ~/Applications/ReelBrief.app
```

1. Follow the short **Welcome & Setup** checklist to allow Screen Recording, allow Microphone, and pick your Save Folder.
2. Press **`⌘⇧9`** from any app to start. Talk through what you see.
3. Press **`⌘⇧9`** again to stop.
4. Click **Copy AI Prompt** in the menu bar and paste it into your AI assistant (Antigravity, Claude Code, Cursor, Lovable, v0, Bolt, Codex).

*(MacBook notch tip: if your menu bar is crowded, open `ReelBrief.app` again from Spotlight or Applications to pop the menu open at your cursor.)*

---

## What Gets Saved

Every feedback session saves into `<your-folder>/feedback/latest/`:

- **`FEEDBACK.md`** — Timestamped spoken notes with inline screenshots (and collapsible device logs when recording a phone or simulator).
- **`screenshots/`** — Full-resolution single frames and side-by-side **BEFORE | AFTER** images.
- **`transcript.md`** — Full timestamped transcript.
- **`session.json`** — Structured session data.

*(The copied AI prompt also reminds your coding assistant to add `feedback/` to `.gitignore`.)*

---

## Plans & Cross-Platform Engine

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
- `--model <path>` — Custom `whisper.cpp` GGML model path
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

MIT — see [LICENSE](LICENSE).
