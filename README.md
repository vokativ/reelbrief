# FeedbackRecorder

A native macOS Menu Bar app and local post-processing CLI for recording spoken UI/UX feedback sessions and turning them into coding-agent-ready Markdown reports with before-and-after screenshots — **100% locally, with zero LLM/API token usage**.

Instead of uploading video to a cloud vision model or manually taking screenshots and writing bug reports, just press **`⌘⇧9`**, walk through your app while talking naturally, and press **`⌘⇧9`** again. FeedbackRecorder transcribes your voice locally on Apple Silicon, detects what changed on screen right before each comment, stitches side-by-side `BEFORE | AFTER` screenshots where visual transitions happened, and drops a clean `feedback/latest/FEEDBACK.md` directly into your project folder.

---

## Why Zero API Tokens?

- **Local Speech-to-Text**: Runs [`whisper.cpp`](https://github.com/ggerganov/whisper.cpp) (`ggml-base.en.bin`) locally using Apple Metal acceleration — fast, private, and free.
- **Local Visual Diffing (`t-6s`, `t-3s`, `t-1s`, `t`)**: For every spoken feedback moment at timestamp `t`, FeedbackRecorder extracts candidate frames at `t-6s`, `t-3s`, `t-1s`, and `t` and compares them using fast CoreGraphics tiled luminance diffing (no multimodal API calls).
- **Automatic `BEFORE | AFTER` Stitching**: When a real UI transition occurred (modal opened, error toast appeared, layout shifted, page navigated), it renders a crisp side-by-side comparison PNG labeled `BEFORE` and `AFTER`. When the screen was static, it saves a single full-resolution PNG (and deduplicates consecutive identical screens).

---

## How It Works

1. **Record (`⌘⇧9` or Menu Bar)**
   - Uses Apple's native `ScreenCaptureKit` (`SCRecordingOutput`) to capture your selected display, cursor, microphone (ON by default), and optional system audio (ON by default) to a temporary `.mp4`.
   - Menu bar status updates live: `record.circle` (idle) → `🔴 01:23` (recording) → `⏳ Transcribing...` / `⏳ Frames 2/5...` → macOS notification when complete.
2. **Process Locally (`FeedbackCore`)**
   - Extracts 16 kHz mono WAV via `ffmpeg` and transcribes via `whisper-cli`.
   - Coalesces tightly-spaced speech fragments into coherent feedback moments.
   - Extracts and diffs candidate frames (`t-6s`, `t-3s`, `t-1s`, `t`) using your chosen visual diff sensitivity (`Low` / `Medium` / `High`).
   - Deletes the temporary raw `.mp4` automatically unless **Keep Raw `.mp4`** is toggled on.
3. **Output Structure**
   Every session is saved inside your selected project directory under `feedback/` with an atomic `feedback/latest` symlink:

   ```text
   <your-project>/
   └── feedback/
       ├── latest -> 2026-12-05_14-30-00/
       └── 2026-12-05_14-30-00/
           ├── FEEDBACK.md        # Chronological feedback moments + inline screenshots
           ├── transcript.md      # Full timestamped transcript
           ├── session.json       # Structured metadata, timestamps, diff scores
           └── screenshots/
               ├── 01_00-05.png          # Single frame (static screen)
               └── 02_00-18_change.png   # Side-by-side BEFORE | AFTER composite
   ```

---

## Prerequisites

- **macOS 15+** (Apple Silicon recommended for Metal-accelerated `whisper.cpp`)
- **Swift 6+** (Xcode Command Line Tools: `xcode-select --install`)
- **Homebrew dependencies**:
  ```bash
  brew install ffmpeg whisper-cpp
  ```

---

## Quick Start

1. **Clone & build**:
   ```bash
   git clone <your-repo-url> feedback-recorder
   cd feedback-recorder
   ./scripts/build-app.sh
   ```
   `build-app.sh` compiles release binaries, assembles and ad-hoc signs `~/Applications/FeedbackRecorder.app`, symlinks `feedback-process` to `~/.local/bin/feedback-process`, and downloads `ggml-base.en.bin` (~148 MB) into `~/Library/Application Support/FeedbackRecorder/models/` if missing.

2. **Launch the Menu Bar app**:
   ```bash
   open ~/Applications/FeedbackRecorder.app
   ```
   - On first launch, FeedbackRecorder opens a friendly **Welcome & Setup** guide explaining how the 100% local pipeline works, with an interactive checklist to grant **Screen Recording**, grant **Microphone**, and choose your **Target Project Folder** (no surprise system permission popups on startup).
   - You can reopen this guide and permission checklist anytime from the menu bar via **How to Use & Setup...**.
   - Tip for MacBooks with a notch: if your menu bar is crowded and the icon is hidden behind the notch, reopening `FeedbackRecorder.app` (via Spotlight, Finder, or `open ~/Applications/FeedbackRecorder.app`) pops the menu open directly at your cursor.

3. **Record feedback (or Video Only)**:
   - Press **`⌘⇧9`** from any app (or click **Start Recording** in the menu bar).
   - By default (**Ask Before Recording** enabled), a lightweight pre-recording prompt lets you pick one of three modes:
     - **Feedback (Screenshots Only)** — transcribes locally, extracts static & `BEFORE | AFTER` screenshots into `feedback/latest/`, and deletes the raw `.mp4`.
     - **Feedback + Keep `.mp4`** — runs the full feedback pipeline and keeps the raw `.mp4`.
     - **Video Only (Save `.mp4`)** — saves the recording straight to `~/Movies/FeedbackRecorder/Recording_YYYY-MM-DD_HH-mm-ss.mp4` (configurable via **Video Only Folder...** in the menu bar), skips transcription & screenshots, and doesn't require a coding project folder.
   - Check *"Don't ask again"* (or toggle **Ask Before Recording** in the menu bar) to start immediately using your selected mode.
   - Press **`⌘⇧9`** again to stop and save/process. Use **Open Latest Video** in the menu bar to reveal the most recent Video Only recording in Finder.

---

## Using with Coding Agents

Click **Copy Agent Prompt** in the menu bar to copy a concise prompt pointing your coding agent (Antigravity, Claude Code, Cursor, Codex, etc.) straight to `feedback/latest/FEEDBACK.md` and `feedback/latest/screenshots/`.

> **Tip (`.gitignore`):** Feedback sessions contain screenshots and transcripts that generally should not be committed to Git. The copied agent prompt automatically reminds your coding agent to add `feedback/` to your project's `.gitignore` if it isn't already ignored.

---

## Standalone CLI (`feedback-process`)

You can also post-process any existing `.mp4` screen recording from the terminal:

```bash
feedback-process /path/to/recording.mp4 \
  --project /path/to/your/repo \
  --sensitivity medium
```

Options:
- `--project <dir>` — Target project directory where `feedback/<session>/` and `feedback/latest` will be written (required)
- `--sensitivity low|medium|high` — Visual diff sensitivity preset (default: `medium`)
- `--model <path>` — Custom `whisper.cpp` GGML model path (default: `~/Library/Application Support/FeedbackRecorder/models/ggml-base.en.bin`)
- `--keep-video` — Keep the input `.mp4` instead of deleting it after processing
- `--download-model` — Download `ggml-base.en.bin` automatically if missing

---

## Project Layout

```text
Package.swift
Resources/Info.plist
scripts/build-app.sh
Sources/
├── FeedbackCore/          # Local audio extraction, WhisperRunner, FrameExtractor,
│                          # ImageDiffAndStitcher, MarkdownReportWriter, SessionProcessor
├── FeedbackRecorderApp/   # Native LSUIElement macOS Menu Bar app (ScreenCaptureKit + Carbon hotkey)
└── feedback-process/      # Standalone CLI executable
Tests/
└── FeedbackCoreTests/     # Unit tests for coalescing, diffing, stitching, and report writing
```

## Development

```bash
swift build
swift test
```

## License

MIT — see [LICENSE](LICENSE).
