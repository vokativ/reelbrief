# Windows & Linux Parity Checklist

Goal: Windows and Linux do everything the macOS app does. This is the list of what's still different.
Tick items off as they land. *(Last updated: 2026-12-07, branch `feature/linux-windows-port`. Background and decisions: [LINUX_WINDOWS_FEASIBILITY.md](LINUX_WINDOWS_FEASIBILITY.md).)*

**Where things stand:** the *brief engine* (notes, flags, before/after shots, FEEDBACK.md) is ported to Rust
(`cross-platform/crates/reelbrief-core`, 60 tests passing). Everything the user *touches* — the tray app,
recording, flag button, review window — exists only on macOS. On Windows/Linux today you record with another
tool and run `reelbrief-cli` on the file.

Legend: 🔴 missing · 🟡 works differently · 🟢 same as macOS · ➖ intentionally not planned

**Wording rule (privacy text):** the Mac app says **"this Mac"** / "your Mac" (Apple users expect it).
Windows and Linux builds say **"this computer"** / "your computer" — e.g. "Recorded & processed on this
computer · Nothing is uploaded", "Private and free on your computer". Never "machine" or "device" for the
user's own computer.

**Setup window rules (from dogfooding, 2026-12-07):** it is as tall as its content and only scrolls when the
screen is too short — then it shows a "More below" button over a fade and a visible scroll bar. Permissions
that are already allowed fold to one line; explanations show only while something still needs doing.

---

## 1. The app itself (biggest gap)

| # | macOS feature | Windows / Linux today | Status |
|---|---|---|---|
| 1.1 | Menu-bar app with popover (mode picker, Record button, latest brief, Copy AI Prompt) | No app — CLI only. Plan: native tray (`tray-icon` on Windows, `ksni` on Linux); window toolkit undecided, pending a spike ([LINUX_WINDOWS_FEASIBILITY.md](LINUX_WINDOWS_FEASIBILITY.md) decision 6, [CROSS_PLATFORM_PLAN.md](CROSS_PLATFORM_PLAN.md)) | 🔴 |
| 1.2 | Welcome & Setup window (permissions, speech status, optional click names, save folder) | None | 🔴 |
| 1.3 | Recording pill (HUD) with timer, **Flag** button + count, Stop | None | 🔴 |
| 1.4 | Global hotkeys: ⌘⇧9 start/stop, ⌘⇧8 flag (only while recording) | None. Windows: `RegisterHotKey`. Linux: X11 grab; Wayland needs the GlobalShortcuts portal (GNOME/KDE) | 🔴 |
| 1.5 | "Check Your Notes" review window (edit, remove, Bug/Idea/Question/Works well, Save & Copy) | `save_reviewed_session` exists in the library, no UI or CLI command | 🔴 |
| 1.6 | Notifications ("Brief Ready") | None | 🔴 |
| 1.7 | Three modes: Feedback / Feedback + Keep Video / **Video Only** | CLI has `--keep-video`; no Video Only recorder | 🔴 |
| 1.8 | **Subtitles with every kept video** (`.srt`, same name, next to the video; on by default, Settings → "Save subtitles with videos"). Video Only listens while recording so the file is ready at Stop | Engine ported (`subtitles.rs`, same cue rules): `--keep-video` writes the `.srt` (`--no-subtitles` to skip). Video Only waits for the recorder | 🟡 |
| 1.9 | Settings open in a side panel beside the menu-bar window; Mac close button = small round × at top **left** | Use the platform's style: × at top **right** on Windows/Linux | 🔴 |

## 2. Recording

| # | macOS feature | Windows / Linux today | Status |
|---|---|---|---|
| 2.1 | Built-in screen + mic + system audio recording (ScreenCaptureKit) | `capture.rs` has backends (Windows: ffmpeg `ddagrab` + WASAPI; Linux: GStreamer `pipewiresrc` / ffmpeg `x11grab`) but nothing calls them | 🔴 |
| 2.1a | **Sound:** Microphone and Computer sound switches (both on), recorded as separate tracks; only the Microphone track is transcribed; kept videos keep both | Linux: switches + gpu-screen-recorder backend (Omarchy). Windows: switches only, recorder not built yet. Engine picks the Microphone track everywhere | 🟡 |
| 2.2 | Recording pill hidden from the video | Not done (Windows: `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)`; Linux: depends on compositor) | 🔴 |
| 2.3 | Click rings drawn into the video | Not done (Windows WGC has no click option; we'd draw them ourselves, as the brief renderer already does) | 🔴 |
| 2.4 | "Only this app" capture | Not done (Windows: capture one window/process via WGC; Linux: portal "window" source) | 🔴 |
| 2.5 | Exact start time from the first written frame (keeps clicks in sync) | Not done | 🔴 |
| 2.6 | Phone & Simulator modes (Android via scrcpy, iOS Simulator) | Android backend exists in `capture.rs`, no UI. iOS Simulator is macOS-only by nature | 🟡 |

## 3. Events (flags, clicks, app switches)

> **Decision (2026-12-07):** click logging is an **advanced, opt-in** feature (off by default) on macOS and,
> later, Windows. **Linux won't get click logging** — Wayland blocks it and it isn't worth the workarounds.
> Flags (hotkey, pill button, "flag this") are the core feature and stay on every platform.

| # | macOS feature | Windows / Linux today | Status |
|---|---|---|---|
| 3.1 | Writes `events.json` while recording | Engine reads it (`--events`), nothing writes it | 🔴 |
| 3.2 | Click logging (Advanced, off by default): time, position, app + window under pointer | Windows: low-level mouse hook + `WindowFromPoint`, no permission. **Linux: not planned** | 🔴 Windows · ➖ Linux |
| 3.3 | "Name the buttons I click" (Advanced, needs Accessibility) | Windows: UI Automation `ElementFromPoint` (no permission prompt). **Linux: not planned** | 🔴 Windows · ➖ Linux |
| 3.4 | Never logs typing / text-field values / passwords | Same rule must be enforced in the new code | — |
| 3.5 | App-switch events (part of Advanced clicks) | Windows: `SetWinEventHook(EVENT_SYSTEM_FOREGROUND)`. **Linux: not planned** | 🔴 Windows · ➖ Linux |

## 4. Brief engine (ported — small differences)

| # | Item | Difference | Status |
|---|---|---|---|
| 4.1 | Notes, voice flags, steps, shot planning, FEEDBACK.md, AI prompt, `.gitignore`, `latest` link | Same logic | 🟢 |
| 4.2 | Speech-to-text | macOS 26+: Apple built-in (no install). Win/Linux: external `whisper-cli` + model. → see [NATIVE_TOOLS_RESEARCH.md](NATIVE_TOOLS_RESEARCH.md) | 🟡 |
| 4.3 | `--engine auto/apple/whisper`, language picker | Whisper only; `--language` exists | 🟡 |
| 4.4 | Reading video (audio, thumbnails, frames, mux) | macOS: AVFoundation (built in). Win/Linux: external `ffmpeg`/`ffprobe` | 🟡 |
| 4.5 | Thumbnail scan | Rust converts ffmpeg RGB → luma/chroma; Swift reads YCbCr directly. Timing from ffmpeg `fps` filter vs. Swift's slot grid — may pick slightly different frames | 🟡 |
| 4.6 | Image labels | Rust: built-in 5×7 uppercase bitmap font. Swift: Menlo Bold. Fix: bundle a small open font (e.g. JetBrains Mono / DejaVu Sans Mono) | 🟡 |
| 4.7 | Input files after processing | Rust CLI never deletes them; macOS deletes its own temp recordings. Correct for a CLI, but the future app must delete its temp recordings like macOS | 🟡 |
| 4.8 | Names: brief folder `feedback/<yyyy-MM-dd_HH-mm-ss>` and kept video `ReelBrief_<same>.<ext>` (+ `.srt`), all named after when **Record was pressed**; Video only → `ReelBrief_<same>.mp4` | Same names (folder from `--start-epoch` or file time − length). Rust keeps the original extension (`.mkv`) | 🟢 |
| 4.9 | Missing BEFORE frame | Rust falls back to a still; Swift fails the shot | 🟡 |
| 4.10 | Bad `--logs` file | Rust stops with an error; Swift ignores it | 🟡 |
| 4.11 | `session.json` compatibility | Shared fixture `cross-platform/fixtures/macos-session.json` (written by the macOS engine from a synthetic recording): read by both Swift and Rust tests; Rust keeps every field | 🟢 |
| 4.12 | Review edits from CLI | No command (`save_reviewed_session` is library-only) | 🔴 |

## 5. Install & packaging

| # | macOS | Windows / Linux | Status |
|---|---|---|---|
| 5.1 | macOS 26+: nothing to install for Feedback mode | Needs ffmpeg + whisper-cli + model. Plan in [NATIVE_TOOLS_RESEARCH.md](NATIVE_TOOLS_RESEARCH.md): bundle Whisper, use built-in media APIs | 🔴 |
| 5.2 | Whisper model auto-downloaded when needed | CLI has no auto-download | 🔴 |
| 5.3 | `doctor` shows what's built in vs. missing | Exists. Now also checks the voice model and looks for tools in the same places the engine looks. Still lists ffmpeg/whisper as required | 🟡 |
| 5.4 | Docs explain flags, click logging, review | `cross-platform/README.md` covers flags & events.json; no app docs yet | 🟡 |
| 5.5 | Distribution | Linux: native `.deb`/`.rpm`/AUR (+AppImage), **no Flatpak** — change-driven install check, see [LINUX_PACKAGING.md](LINUX_PACKAGING.md). Windows: **Microsoft Store (MSIX) only**, see [SIGNING_AND_DISTRIBUTION.md](SIGNING_AND_DISTRIBUTION.md) | 🟡 |
| 5.6 | Look & feel | Carry the design lessons in [DESIGN_LESSONS.md](DESIGN_LESSONS.md) §4 (bundled condensed font, accent colours, sounds, pre-rendered art) | 🔴 |

---

## Suggested order

0. **CI before merge** — Windows + Linux tests (`cross-platform.yml`) run on every pull request and on `main`, not only on `main`. Branches without a PR can be tested with "Run workflow".
1. **Zero-install engine** (5.1, 5.2, 4.2, 4.4): bundle Whisper, auto-download model, read video with built-in OS APIs. Makes the CLI noob-friendly on its own.
2. **Recorder + flags** (2.1, 2.5, 3.1): one recorder per OS that writes the video + `events.json` (flags first; Windows clicks 3.2–3.5 later as Advanced).
3. **Tray app** (1.1–1.7, 2.2–2.4): popover, pill with Flag, hotkeys, setup, review window.
4. **Polish** (4.5–4.12, 2.6, 5.3–5.4).
