# ReelBrief Cross-Platform Engine (Windows, Linux & macOS)

One local Rust engine. Zero cloud uploads. Zero WebView overhead.

Turn any screen or phone recording into an **issue-first feedback brief** for your AI coding assistant: one note per spoken thought, separate **BEFORE / AFTER** screenshots of what changed (zoomed in when the change is small), the clicks that led there, and synced mobile device logs.

This is the same pipeline as the macOS app (`Sources/FeedbackCore`), built on `ffmpeg`, `ffprobe` and `whisper-cli` instead of Apple frameworks.

---

## First Try on a Windows or Linux PC (checklist)

Both systems have the tray app (`desktop/`, see [its README](desktop/README.md)) with its own recorder: Windows records
natively, Linux uses gpu-screen-recorder, and both can record an Android phone. The checklist below is for building and
trying the engine itself: you can record with the app or any other tool and turn the video into a brief with the CLI.
About 15 minutes the first time.

1. **Install Rust** (the version is pinned in `rust-toolchain.toml`; rustup fetches it):
   - Windows: `winget install Rustlang.Rustup`, plus *Visual Studio Build Tools* with “Desktop development with C++”.
   - Linux: `curl https://sh.rustup.rs -sSf | sh` and a C linker (`sudo apt install build-essential` / `sudo dnf install gcc`).
2. **Install ffmpeg and whisper-cli** and put the model in place (see *What You Need* below). The model:
   `https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin`.
3. **Build and check:** in `cross-platform/`, run `cargo test`, then `cargo run --release -p reelbrief-cli -- doctor`.
   Everything should say OK.
4. **Record 30–60 seconds while talking**, with the microphone on. Say “flag this” once:
   - Windows: ReelBrief itself (`reelbrief-desktop`), Snipping Tool → *Record* (`Win+Shift+R`) with the microphone on, or OBS Studio.
   - Linux: ReelBrief itself, or OBS Studio (GNOME's built-in recorder saves no sound).
5. **Make the brief:** `cargo run --release -p reelbrief-cli -- <video> --project <your project folder> --keep-video`
6. **Check:** `feedback/<date_time>/FEEDBACK.md`, the pictures in `screenshots/`, and
   `ReelBrief_<date_time>.<ext>` + `.srt` next to it. Paste the printed AI prompt into your AI.
7. **Note for later:** the `doctor` output, how long step 5 took, and anything odd in the brief.

## What You Need

The Windows Microsoft Store package already carries `ffmpeg`, `ffprobe`, `whisper-cli` (CPU build), the voice model and the silence detector, so nothing below is needed there. The list is for building from source, running the CLI on its own, and Linux.

1. **Rust toolchain via [rustup.rs](https://rustup.rs)**: the repo pins the exact version (1.100.1) in `rust-toolchain.toml` and rustup installs it on the first `cargo` run. Do not use a distro's older `rustc` package: the dependency lock needs Rust 1.88 or newer.
2. **`ffmpeg` and `ffprobe`** in your `PATH`:
   - **Windows**: `winget install Gyan.FFmpeg`
   - **Ubuntu / Debian**: `sudo apt install ffmpeg`
   - **Fedora**: `sudo dnf install ffmpeg`
3. **Local `whisper-cli`** (`whisper.cpp`) and a GGML model (`ggml-base.en.bin`, ~148 MB):
   - **Windows**: Download `whisper-cli.exe` (Vulkan or CPU build) from [whisper.cpp releases](https://github.com/ggml-org/whisper.cpp/releases) and place `ggml-base.en.bin` in `%LOCALAPPDATA%\ReelBrief\models\`.
   - **Linux**: Build or install `whisper-cli` (Vulkan, OpenVINO, or CPU) and place `ggml-base.en.bin` in `~/.local/share/reelbrief/models/`.
   - **Optional, better word timing**: also place `ggml-silero-v5.1.2.bin` (~0.9 MB, a silence detector) in the same models folder. `reelbrief-cli doctor` prints the checked download command; without it everything still works, only word times around pauses are less exact.

---

## Build & Test

```bash
cd cross-platform
cargo test
cargo build --release
```

Your binary is ready at `target/release/reelbrief-cli` (`reelbrief-cli.exe` on Windows).

---

## Run

### Check Your Setup (`doctor`)

```bash
reelbrief-cli doctor
```

Shows which local tools are installed, which are missing, the exact command for your OS, and a ready-to-paste AI agent prompt. Nothing is printed to install for what was found. The default voice model (`ggml-base.en.bin`) is checked by size, file type and its published SHA-256 (a damaged file of the right size is reported missing); a custom `--model` is checked by file type and size only.

**Where tools and models are looked for.** First the folder of the running `reelbrief-cli` and its `tools` subfolder (a packaged app ships `ffmpeg`, `ffprobe` and `whisper-cli` there; the Microsoft Store alias is resolved to the real install folder), then `PATH`, then the usual install folders for your OS. The default voice model is `models/ggml-base.en.bin` next to the program when that file exists (the silence detector `ggml-silero-v5.1.2.bin` is looked for in the same folder), otherwise the per-user folder (`%LOCALAPPDATA%\ReelBrief\models`, `~/.local/share/reelbrief/models` or `~/Library/Application Support/ReelBrief/models`).

```bash
reelbrief-cli doctor --json
```

Prints one JSON object for the desktop app's Setup window and exits 0 whenever it could be printed (the text report exits 1 when a brief cannot be made yet):

```json
{
  "version": 1, "os": "windows", "ready": true, "androidReady": false, "missing": [],
  "backend": "vulkan", "backendName": "Vulkan",
  "tools": [
    { "name": "ffmpeg", "found": true, "path": "C:\\…\\tools\\ffmpeg.exe", "required": true, "hint": null },
    { "name": "scrcpy", "found": false, "path": null, "required": false, "hint": "winget install -e --id Genymobile.scrcpy" }
  ],
  "videoDecoders": { "found": true, "required": true, "hint": null },
  "voiceModel": { "found": true, "path": "C:\\…\\models\\ggml-base.en.bin", "valid": true, "required": true, "hint": null },
  "vadModel": { "found": false, "path": "C:\\…\\models\\ggml-silero-v5.1.2.bin", "valid": false, "required": false, "hint": "<download command>" }
}
```

`tools` lists `ffmpeg`, `ffprobe`, `whisper-cli` (all required), `adb` and `scrcpy` (optional). `ready` means a brief can be made: the three required tools, ffmpeg's H.265/H.264 decoders and a valid voice model. `hint` is null for whatever was found. `found` on a model means a file is there; `valid` means it is complete.

### Desktop Recording

```bash
reelbrief-cli recording.mp4 --project /path/to/your/repo
```

### Desktop Recording with Flags and Clicks

```bash
reelbrief-cli recording.mp4 --project /path/to/your/repo --events events.json --language en
```

`events.json` is written by a recorder next to the video (same format as the macOS app). `x`/`y` are video pixels (top-left origin); `videoWidth`/`videoHeight` give the pixel space they refer to:

```json
{
  "version": 1, "videoWidth": 2880, "videoHeight": 1800, "accessibilityLabels": true,
  "events": [
    { "timeSec": 3.6, "kind": "click", "x": 900, "y": 460, "button": "left",
      "appName": "Shop", "windowTitle": "Checkout", "elementLabel": "\"Pay\" button" },
    { "timeSec": 9.0, "kind": "appSwitch", "appName": "Mail" },
    { "timeSec": 12.4, "kind": "flag", "flagSource": "hotkey" }
  ]
}
```

You can also flag a moment by saying **"flag this"**, "flag that", "mark this", "take a screenshot" (and a few similar phrases). The phrase is removed from the note text.

### Mobile Recording (Separate Mic + Synced Logs)

```bash
reelbrief-cli phone.mp4 \
  --project /path/to/your/repo \
  --audio mic.wav \
  --logs logcat.txt \
  --sensitivity medium \
  --keep-video
```

### Flags

| Flag | What it does |
| :--- | :--- |
| `--project <dir>` | Target repo where `feedback/<session>/` and `feedback/latest` are saved. |
| `--events <events.json>` | Flags, clicks and app switches recorded with the video (adds **Steps**, **Where**, click rings and flagged notes). |
| `--language <id>` | Spoken language, e.g. `en`, `de-DE`, `sr-RS` (default: auto-detect; `*.en.*` models always use English). |
| `--audio <wav>` | Use a separate microphone track for speech-to-text. |
| `--logs <file>` | Attach synced Android (`adb logcat -v epoch,usec`) or iOS (`ndjson`) logs. |
| `--log-format android\|ios` | Override automatic log format detection. |
| `--start-epoch <sec>` | Recording start time (Unix epoch seconds) for exact log alignment. |
| `--sensitivity low\|medium\|high` | How small a screen change counts (default: `medium`). |
| `--keep-video` | Move the video into `feedback/<session>/ReelBrief_<session>.<ext>` (same stem as the session folder; `.mov` when combined with `--audio`). A move across drives is a copy, and the original stays. With `--audio` the two files are combined into the `.mov` (the microphone track first, then the sound already in the video; sound the `.mov` cannot hold, such as Opus from a `.mkv`, is converted to AAC; text subtitles are kept as `mov_text`) and the input video is deleted only once the combined file has been checked against it: every video frame is there (counted in the video stream itself, not from the file's total length), the audio tracks are exactly `Microphone` then the original ones in order, and all subtitles are carried. A recording with a stream a `.mov` cannot hold (picture subtitles, data tracks, attached fonts) is not combined. The `--audio` file stays. If the microphone cannot be told from computer sound, or the two cannot be combined and checked, the command fails and both files are left where they are (the brief itself is still written, but `feedback/latest` is not moved). Without `--keep-video`, your input file is left untouched. |
| `--keep-copy` | With `--keep-video`: copy the recording into the session folder instead of moving it. The input video is never moved or deleted (with `--audio`, the combined `.mov` is a new file and both inputs stay). |
| `--receipt <path>` | Only when the whole run succeeded (brief written and, if requested, the video kept), write a JSON handoff file to `<path>`: `{"version":1,"input":…,"session":…,"report":…,"video":… or null,"prompt":…}` with absolute paths (`input` is the video as given, resolved; `report` is `<session>/FEEDBACK.md`). With `--job` the version is 2 and it also has `"job":"<id>"`. An existing file at `<path>` is never replaced: the run is refused (exit 2) before any work starts, and so is a `<path>` that is the video or the `--audio` file. The file is staged under a unique name beside it and published without replacing anything. On failure nothing is written, so a missing file means the run did not finish. |
| `--job <id>` | The desktop app's id for this run (1 to 64 letters, digits or dashes; anything else is a usage error). Saved in `<session>/.reelbrief-job` right after the session folder is claimed, and in the receipt. |
| `--model <path>` | Use a custom `whisper.cpp` GGML model file (default: the voice model next to the program, else the per-user one; see `doctor`). |
| `--whisper-bin <path>` | Use a specific `whisper-cli` binary (default: found next to the program, then in `PATH`). |
| `--source-label <text>` (alias `--source`) | Label shown in `FEEDBACK.md` (default `Desktop`). |

### Check Your Notes (`review`)

The optional "Check your notes" step of the macOS app, for a brief that is already written: remove notes that are not feedback, fix words the transcript got wrong, mark what each note is. Saving rewrites `FEEDBACK.md`, `transcript.md` and `session.json` (stamped with `reviewedAt`) the way the macOS app does; pictures stay on disk, so a note can be restored later.

```bash
reelbrief-cli review feedback/2026-12-07_10-33-46 --notes edits.json [--receipt receipt.json]
reelbrief-cli review feedback/2026-12-07_10-33-46 --suggest
```

`edits.json` lists only what changed; notes are addressed by their `index` in `session.json`, and anything not listed stays as it is (the macOS window cannot reorder notes either):

```json
{
  "version": 1,
  "sortIntoTypes": true,
  "notes": [
    { "index": 1, "text": "The Save button does nothing.", "kind": "bug" },
    { "index": 2, "removed": true },
    { "index": 3, "kind": "idea", "kindSource": "model" }
  ]
}
```

| Field | Meaning |
| :--- | :--- |
| `sortIntoTypes` | The window's "Sort notes into types" switch (default `true`). `false` saves the brief without any note type, also those set earlier. |
| `removed` | `true` = Remove (the note leaves the brief), `false` = Restore. |
| `text` | The note's wording now. The transcript's text stays in the brief as "Originally transcribed as"; sending the transcript's own text again clears the edit. |
| `kind` | `bug`, `idea`, `question`, `praise` (shown as "Works well") or `none` (not set). |
| `kindSource` | With `kind`: `reviewer` (default, the person chose it) or `model` (an automatic suggestion the person left as it was; the brief marks it *(suggested)* and tells the AI to treat it as a weak hint). |

A misspelled field, an unknown or repeated `index`, or a `version` other than 1 is refused (exit 2) before anything is written. With `--receipt` the run is refused up front if a file is already at that path; once the edits are saved it writes `{"version":1,"session":…,"report":…,"prompt":…}` (absolute paths, same prompt as after a recording) without ever replacing a file, and never on failure.

`--suggest` changes nothing and prints `{"version":1,"sessionId":…,"notes":[{"index","startSec","text","removed","kind","kindSource","suggestedKind"}]}`. `suggestedKind` is a guess for notes that are not removed and have no type yet (`null` = not sure). The macOS app asks Apple's on-device language model; this engine has none, so it reads the note's words with fixed rules and stays quiet when a note does not clearly fit. Show it as a suggestion, and when the person keeps it send it back as `"kindSource": "model"`.

### Audio tracks

Recordings carry **Microphone** and **Computer sound** as separate audio tracks (titled `Microphone` and `Computer sound`, microphone first). Notes, transcript and subtitles use only the Microphone track: the audio stream titled `Microphone` (case-insensitive), otherwise the only or first audio stream. Computer sound is never transcribed, and a file whose only audio is computer sound gets no transcript. `--audio` (a separate microphone file) takes precedence over the video's own tracks.

---

## What You Get

```
your-repo/feedback/
├── .gitignore              # contains `*` — screenshots and transcripts never reach git
├── latest -> 2026-12-07_10-33-46
└── 2026-12-07_10-33-46/
    ├── FEEDBACK.md         # the brief: AI instructions, "Notes at a glance" table, one section per note
    ├── transcript.md       # full transcript with 🚩 flags inline
    ├── session.json        # schema v2: notes, shots, words, events (same shape as the macOS app)
    ├── ReelBrief_<date>_<time>.mp4   # only with --keep-video (named after when recording started)
    └── screenshots/
        ├── 01a.png             # a still (flagged moment, or the screen while talking)
        ├── 02a-before.png      # screen right before a change
        ├── 02a-after.png       # right after it ("BRIEFLY SHOWN" for toasts/popups)
        └── 02a-context.png     # whole screen with the changed area outlined (only for zoomed shots)
```

File names are `NNx` (note number, shot letter). Each image has a label bar (`BEFORE · 00:04 (zoomed)`, `AFTER · …`, `BRIEFLY SHOWN · …`, `FLAGGED · …`, `SCREEN · …`); a red ring marks the click before the change.

How notes and pictures are chosen:

1. **Words → notes.** whisper runs with `-ml 1 -sow` for word timings. Words become sentences (punctuation or a ≥1.2 s pause), sentences become notes (new note after a ≥2.5 s pause, a topic starter like "also / another / next / moving on", a flag, or 45 s). Filler-only bits ("okay, so") merge into the next note.
2. **Flags.** Each flag joins the note it falls in, else a note that ended ≤4 s before, else one starting ≤1.5 s after; otherwise it becomes its own silent flagged note.
3. **One visual scan.** The video is decoded once into 160×90 thumbnails every 0.25 s (0.5 s for recordings over 20 min). Consecutive changes are grouped into transitions with a steady BEFORE and AFTER frame; changes that revert (toasts, flashes, appear + disappear within 2.5 s) become one "briefly shown" shot.
4. **Shot plan per note.** Flags first (the nearest change just before the flag, else a still), then up to 2 more screen changes around the note (changes right after a click rank highest), else one still. Max 3 per note and 40 per session.
5. **Rendering.** Changes smaller than 35% of the visible area are zoomed (crops ≤1600 px) plus a `-context` image; full screens are downscaled to ≤1920 px. Single-app recordings (black around the app) are cropped to the app.

Differences from the macOS app: speech is always whisper.cpp (no Apple speech engine); thumbnails are decoded by ffmpeg as RGB and converted to luma + chroma (`|Cb| + |Cr|`, counted double) like the app's YCbCr scan; label bars use a small built-in bitmap font (uppercase) instead of Menlo; and the `--audio` and `--logs` files are never deleted. The input video is only touched with `--keep-video` (moved, or deleted after being combined with `--audio`, see above; never with `--keep-copy`). The app deletes its own temporary recordings.

The CLI prints a ready-to-paste prompt that asks your AI assistant to turn the notes into a numbered issue list and check it with you **before** fixing anything. It names this session's own folder (`feedback/<session>/FEEDBACK.md`), not `feedback/latest`, so it keeps working after the next recording. `feedback/latest` is moved only after the whole run, including keeping the video, has succeeded.

---

## Hardware Acceleration

`reelbrief-core` picks the best local backend automatically:

- **Windows**: OpenVINO (if `OPENVINO_DIR` is set) → Vulkan (only when `vulkan-1.dll` exists **and** the `whisper-cli` in use has `ggml-vulkan.dll` next to it; the bundled CPU build does not) → CPU. whisper.cpp has no DirectML backend, so there is no DirectML step.
- **Linux**: OpenVINO (if `OPENVINO_DIR` is set) → Vulkan (`/dev/dri`) → CPU.
- **macOS**: CoreML / Metal.

Override anytime with `REELBRIEF_WHISPER_BACKEND=vulkan|openvino|directml|coreml|cpu`.

---

## Packaging for Distribution

### Windows (Microsoft Store MSIX)

The manifest already holds the Store identity (`NemanjaG.ReelBrief`, `Publisher="CN=AE09B92B-C43C-409D-9D9D-39C7180403EF"`, display name "Nemanja G"), so a Store build needs no identity parameters. Run PowerShell from `cross-platform/` on Windows (Qt 6.8 MSVC kit with the Qt Multimedia module, Visual Studio Build Tools, Windows SDK):

1. Build and stage the desktop app: `cd desktop; cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DREELBRIEF_BUILD_TESTS=OFF "-DCMAKE_PREFIX_PATH=$env:QT_ROOT_DIR"; cmake --build build; .\tools\stage-windows.ps1 -BuildDir build -OutDir stage; cd ..`
2. Fetch the bundled tools (FFmpeg LGPL build, whisper.cpp CPU build, `ggml-base.en.bin`, `ggml-silero-v5.1.2.bin`; every download is checked against a pinned SHA-256): `.\packaging\windows\fetch-tools.ps1`
3. Pack: `.\packaging\windows\build-msix.ps1 -DesktopStage desktop\stage -ToolsDir target\bundled-tools -Version 1.0.0.0 -Store`
4. Upload `dist/ReelBrief-1.0.0.0-x64.msix` to Microsoft Partner Center. The Store signs it.

The package holds `reelbrief-desktop.exe` with its Qt DLLs, `reelbrief-cli.exe`, `tools\`, `models\` and `licenses\`. After install, `reelbrief-cli` runs from any console (app execution alias; the Store allows one alias per app, so the desktop control commands are reached through the Ctrl+Shift+9/8 shortcuts and the tray instead). To test the real package on your own PC, sign it with a throw-away certificate (`make-dev-cert.ps1`, then `build-msix.ps1 -SignPfx ... -Install`). Details, Partner Center steps and release checks: [docs/SIGNING_AND_DISTRIBUTION.md](../docs/SIGNING_AND_DISTRIBUTION.md).

### Linux (`.deb`, `.rpm`, `.AppImage` + `zsync`, AUR & COPR)

- **Debian / Ubuntu (`.deb`)**:
  ```bash
  cargo install cargo-deb
  cargo deb -p reelbrief-cli
  ```
- **Fedora / RHEL / openSUSE (`.rpm`)**:
  ```bash
  cargo install cargo-generate-rpm
  cargo build --release -p reelbrief-cli
  cargo generate-rpm -p crates/reelbrief-cli
  ```
  A full Fedora/COPR spec is also ready at `packaging/linux/reelbrief.spec`.
- **Portable AppImage with `zsync` delta updates**:
  ```bash
  ./packaging/linux/build-appimage.sh
  ```
  This outputs both `ReelBrief-<ver>-x86_64.AppImage` and `ReelBrief-<ver>-x86_64.AppImage.zsync` wired to GitHub Releases (`gh-releases-zsync`).
- **Arch Linux (AUR)**: Build from `packaging/linux/PKGBUILD` (`makepkg -si`).
- **Software Centers**: `packaging/linux/com.reelbrief.app.desktop` and `packaging/linux/com.reelbrief.app.metainfo.xml` provide AppStream metadata for GNOME Software, KDE Discover, Flathub, and AppImageHub.

---

## Workspace Layout

- `crates/reelbrief-core` — the pipeline (`lib.rs`), data model / `session.json` (`models.rs`), note segmentation and voice flags (`segmenter.rs`), thumbnail diffing (`diff.rs`), screen-transition timeline (`timeline.rs`), shot planner (`planner.rs`), image renderer (`render.rs`), ffmpeg/ffprobe access (`media.rs`), local Whisper runner (`whisper.rs`), mobile log slicer (`logs.rs`), report writer (`report.rs`), dependency doctor (`deps.rs`), and OS capture backends (`capture.rs`).
- `crates/reelbrief-cli` — Cross-platform command-line binary (`reelbrief-cli`) with `cargo-deb` and `cargo-generate-rpm` metadata.
- `packaging/windows/` — Microsoft Store MSIX manifest, `build-msix.ps1`, `fetch-tools.ps1` (bundled tools), `make-dev-cert.ps1` (sideload testing), `make-assets.ps1` (tiles).
- `packaging/linux/` — `.desktop`, AppStream `metainfo.xml`, `build-appimage.sh` (`zsync`), `PKGBUILD`, and `reelbrief.spec`.
