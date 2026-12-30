# Windows & Linux Parity Checklist

Goal: Windows and Linux do everything the macOS app does. This is the list of what's still different.
This checklist describes source features through **v1.2.0**. See the [recording backlog](RECORDING_BACKLOG.md) for release checks, research
and GitHub issues, and [Linux automated testing](LINUX_TESTING.md) for the 5-layer Linux test harness. Earlier design work is in [Linux and Windows feasibility](LINUX_WINDOWS_FEASIBILITY.md).

**Where things stand:** the *brief engine* (notes, flags, before/after shots, FEEDBACK.md, "Check your notes" edits)
is ported to Rust (`cross-platform/crates/reelbrief-core`). The Qt Quick app (`cross-platform/desktop`) is the front
end on both systems. **Windows** has its own recorder, global hotkeys, opt-in click logging, the Setup, Settings,
Check Your Notes and "which mode?" windows, sound cues and Brief Ready notifications. Verified on Windows 11 on
2026-12-10: the full ctest suite, `cargo test`, live capture tests, and a signed sideloaded MSIX installed and
recording through to a brief. **Linux** has the same app on the gpu-screen-recorder backend. **Android phone mode**
is in the app on both. What is left is in the tables below.

Phone mode on Windows: verified 2026-12-30 on v1.2.0.0 with OPPO A15s (`CPH2179`, Android 11, USB), Google Pixel Tablet (`tangorpro`, Android 17, USB), and Google Pixel 7 (`panther`, Android 17, Wi-Fi mDNS) — live `AndroidRecorder` capture, `logcat` slices, host mic, and `.srt` subtitles. Windows also offers an optional one-click verified download of pinned `Genymobile/scrcpy` `v5.2` (SHA-256 checked, ~11 MB) in Setup and Connect phone for users without `winget`.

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
| 1.1 | Menu-bar app with popover (mode picker, Record button, latest brief, Copy AI Prompt) | Tray icon + panel in the same look: mode cards, screen or phone picker, project folder picker with recent folders, Record button, latest brief card, Copy AI Prompt | 🟢 |
| 1.2 | Welcome & Setup window (permissions, speech status, optional click names, save folder) | Same window, opens on first run and from the tray: speech and video tools (read from `reelbrief-cli doctor --json`), microphone (Windows: link to its privacy page), save folders, shortcuts, optional phone tools, optional click names (Windows) | 🟢 |
| 1.3 | Recording pill (HUD) with timer, **Flag** button + count, Stop | Same pill | 🟢 |
| 1.4 | Global hotkeys: ⌘⇧9 start/stop, ⌘⇧8 flag (only while recording) | Windows: **Ctrl+Shift+9** / **Ctrl+Shift+8** via `RegisterHotKey`. Linux: XDG Desktop Portal `GlobalShortcuts` (`com.reelbrief.app`), dynamic trigger labels, safe **Test shortcuts** rehearsal, plus copyable Hyprland/CLI bind hints when the portal is absent or leaves triggers empty | 🟢 |
| 1.5 | "Check Your Notes" review window (edit, remove, Bug/Idea/Question/Works well, Save & Copy) | Same window, saved through `reelbrief-cli review`. Opens after each brief (setting "Check notes after each recording", on by default) and again from the panel or tray. "Sort notes into types" with suggestions from fixed rules (macOS asks Apple's on-device model) | 🟢 |
| 1.6 | Notifications ("Brief Ready") | Tray notification worded like the Mac's; clicking it opens the notes | 🟢 |
| 1.7 | Three modes: Feedback / Feedback + Keep Video / **Video Only** | All three. Video Only moves the recording to the videos folder as `ReelBrief_<time>.mp4` | 🟢 |
| 1.8 | **Subtitles with every kept video** (`.srt`, same name, next to the video; on by default, Settings → "Save subtitles with videos"). Video Only listens while recording so the file is ready at Stop | Brief + Video writes the `.srt` and reports any write failure via `subtitleError`. Video Only runs `reelbrief-cli subtitles` in the background after saving, with pause/resume around new recordings, strict `Microphone` track selection, and atomic non-replacing `.srt` writes | 🟢 |
| 1.9 | Settings open in a side panel beside the menu-bar window; Mac close button = small round × at top **left** | Settings is its own window with the platform's close button (× at top **right**). Settings: ask which mode, sounds, check notes, sort into types, subtitles, language, sensitivity, folders, Advanced clicks (Windows) | 🟡 |
| 1.10 | "Ask which mode to use" question before recording (Settings, off by default) | Same window; its answer starts the recording; "Don't ask again" turns the setting off | 🟢 |
| 1.11 | Sound cues (start, stop, flag, Brief Ready, problem; Settings → "Play sounds") | Same sounds and switch | 🟢 |

## 2. Recording

| # | macOS feature | Windows / Linux today | Status |
|---|---|---|---|
| 2.1 | Built-in screen + mic + system audio recording (ScreenCaptureKit) | **Windows:** native recorder: Desktop Duplication + Media Foundation H.264, microphone and computer sound through WASAPI, then one ffmpeg run into an `.mp4`. Needs nothing installed (ffmpeg is in the package). **Linux:** gpu-screen-recorder + ffmpeg | 🟢 |
| 2.1a | **Sound:** Microphone and Computer sound switches (both on), recorded as separate tracks; only the Microphone track is transcribed; kept videos keep both | Same on both: separate tracks titled `Microphone` / `Computer sound`, microphone first. A computer without a microphone gets a plain sentence, not a silent recording | 🟢 |
| 2.2 | Recording pill hidden from the video | Windows excludes the pill. Linux shows honest per-desktop capture status in Settings ("Covered by a black box" on Hyprland portal, "Appears in the video" on GNOME/X11/KMS) and offers safe **Hide pill while recording** gated on a verified Stop shortcut or confirmed tray icon (auto-restoring mid-recording if lost). | 🟡 |
| 2.3 | Click rings drawn into the video | Not done in the video. With click logging on, the brief's before/after pictures show a ring where you clicked (the engine draws it); the mouse pointer itself is in the Windows video | 🔴 |
| 2.4 | "Only this app" capture | Windows: Settings and the panel list the apps with windows; the video shows only that app's visible windows and the rest is black (macOS captures just the app). Linux: not done (portal "window" source) | 🟡 Windows · 🔴 Linux |
| 2.5 | Exact start time from the first written frame (keeps clicks and phone logs in sync) | Same on both: the first frame's wall-clock time goes to the engine as `--start-epoch` | 🟢 |
| 2.6 | Phone & Simulator modes (Android via scrcpy, iOS Simulator) | **Android on Windows and Linux:** USB and Wi-Fi (guided mDNS discovery, stdin-only pairing, connect/disconnect, mDNS serials with spaces, transport labels, missing-phone guard with no silent desktop fallback, kept-file failure notices). Verified live on Linux with wireless Pixel 7 (Android 17). iOS Simulator is macOS-only by nature | 🟢 Android · ➖ iOS |
| 2.7 | Choice of screen when there are several | Windows: every monitor is in the panel's picker; a monitor that is gone gives a plain sentence at Record. A portrait (turned) monitor is stood upright; the turn direction is not yet checked on real hardware. Linux: the share picker of the desktop portal | 🟢 Windows · 🟡 Linux |

## 3. Events (flags, clicks, app switches)

> **Decision (2026-12-07):** click logging is an **advanced, opt-in** feature (off by default) on macOS and,
> later, Windows. **Linux won't get click logging** — Wayland blocks it and it isn't worth the workarounds.
> Flags (hotkey, pill button, "flag this") are the core feature and stay on every platform.

| # | macOS feature | Windows / Linux today | Status |
|---|---|---|---|
| 3.1 | Writes `events.json` while recording | Written next to the recording on both: flags always, plus clicks and app switches when click logging is on (Windows) | 🟢 |
| 3.2 | Click logging (Advanced, off by default): time, position, app + window under pointer | Windows: Settings → Advanced → "Add my clicks as steps"; low-level mouse hook + `WindowFromPoint`, no permission. Clicks on ReelBrief itself and on other monitors are skipped; not used in phone mode. **Linux: not planned** | 🟢 Windows · ➖ Linux |
| 3.3 | "Name the buttons I click" (Advanced, needs Accessibility) | Windows: UI Automation `ElementFromPoint` (no permission prompt), e.g. `"Save" button`. **Linux: not planned** | 🟢 Windows · ➖ Linux |
| 3.4 | Never logs typing / text-field values / passwords | Enforced: no keyboard hook at all; a text field is only ever "text field", a password field has no label | 🟢 |
| 3.5 | App-switch events (part of Advanced clicks) | Windows: `SetWinEventHook(EVENT_SYSTEM_FOREGROUND)`. **Linux: not planned** | 🟢 Windows · ➖ Linux |

## 4. Brief engine (ported — small differences)

| # | Item | Difference | Status |
|---|---|---|---|
| 4.1 | Notes, voice flags, steps, shot planning, FEEDBACK.md, AI prompt, `.gitignore`, `latest` link | Same logic, including v1.2.0 distinct flag splitting (`0.5s` window anchored to first tap), two-pass flags-first shot planning, silent/static Android tail flag preservation, and tighter Android/Pixel daemon log filtering | 🟢 |
| 4.2 | Speech-to-text | macOS 26+: Apple built-in (no install). Win/Linux: `whisper-cli` + model (Windows: in the package, CPU; Vulkan only with a Vulkan whisper build, see `cross-platform/README.md`) → see [NATIVE_TOOLS_RESEARCH.md](NATIVE_TOOLS_RESEARCH.md) | 🟡 |
| 4.3 | `--engine auto/apple/whisper`, language picker | Whisper only. The app's Settings has the language picker (`--language`); with the bundled English-only model it shows English only | 🟡 |
| 4.4 | Reading video (audio, thumbnails, frames, mux) | macOS: AVFoundation (built in). Win/Linux: external `ffmpeg`/`ffprobe` | 🟡 |
| 4.5 | Thumbnail scan | Rust converts ffmpeg RGB → luma/chroma; Swift reads YCbCr directly. Timing from ffmpeg `fps` filter vs. Swift's slot grid — may pick slightly different frames | 🟡 |
| 4.6 | Image labels | Rust: built-in 5×7 uppercase bitmap font. Swift: Menlo Bold. Fix: bundle a small open font (e.g. JetBrains Mono / DejaVu Sans Mono) | 🟡 |
| 4.7 | Input files after processing | Rust CLI never deletes them; macOS deletes its own temp recordings. The app deletes its own recordings, flag file and phone files like macOS, only after the brief's receipt checks out | 🟢 |
| 4.8 | Names: brief folder `feedback/<yyyy-MM-dd_HH-mm-ss>` and kept video `ReelBrief_<same>.<ext>` (+ `.srt`), all named after when **Record was pressed**; Video only → `ReelBrief_<same>.mp4` | Same names (folder from `--start-epoch` or file time − length). Rust keeps the original extension (`.mkv`) | 🟢 |
| 4.9 | Missing BEFORE frame | Rust falls back to a still; Swift fails the shot | 🟡 |
| 4.10 | Bad `--logs` file | Rust stops with an error; Swift ignores it | 🟡 |
| 4.11 | `session.json` compatibility | Shared fixture `cross-platform/fixtures/macos-session.json` (written by the macOS engine from a synthetic recording): read by both Swift and Rust tests; Rust keeps every field | 🟢 |
| 4.12 | Review edits from CLI | `reelbrief-cli review <session> --notes edits.json` and `--suggest` (the Check Your Notes window uses them) | 🟢 |

## 5. Install & packaging

| # | macOS | Windows / Linux | Status |
|---|---|---|---|
| 5.1 | macOS 26+: nothing to install for Feedback mode | **Windows:** the MSIX carries ffmpeg/ffprobe (LGPL build), whisper.cpp (CPU) and the `base.en` and Silero VAD models, so nothing else is needed. **Linux:** needs ffmpeg + whisper-cli + model; plan in [NATIVE_TOOLS_RESEARCH.md](NATIVE_TOOLS_RESEARCH.md) | 🟢 Windows · 🔴 Linux |
| 5.2 | Whisper model auto-downloaded when needed | Windows: bundled, no download. Linux: Setup offers a checked one-time download (148 MB) and says what it is for; nothing downloads by itself | 🟢 |
| 5.3 | `doctor` shows what's built in vs. missing | `doctor` and `doctor --json` (the Setup window reads the JSON): tools next to the program, then `PATH`, then usual install folders; the voice model is checked by size, type and SHA-256 | 🟢 |
| 5.4 | Docs explain flags, click logging, review | `cross-platform/README.md` (engine, flags, events.json, `doctor`, `review`) and `cross-platform/desktop/README.md` (app) | 🟢 |
| 5.5 | Distribution | Windows ships through the [Microsoft Store](https://apps.microsoft.com/detail/9n6x3zpkld3q). The [Arch package](https://github.com/vokativ/reelbrief/releases/tag/v1.1.0) is on GitHub Releases. See [Linux packaging](LINUX_PACKAGING.md). | 🟡 |
| 5.6 | Look & feel | Done in the app: bundled condensed font, Mac colour tokens, sounds. Pre-rendered art is not used. See [DESIGN_LESSONS.md](DESIGN_LESSONS.md) §4 | 🟢 |
| 5.7 | Speech languages | The bundled `base.en` model is English only, so on Windows Settings shows English only. macOS lists many languages. A multilingual model would be a bigger download | 🟡 |

---

## What is left

1. **Linux desktop:** clean overlays for Hyprland/Plasma and single-window Wayland capture (#15), plus physical keyboard verification of portal shortcuts on Plasma/GNOME/X11.
2. **All hosts:** click rings in video (2.3), Windows/Linux packaging automation (`.deb`/`.rpm`/AppImage Qt tray build), and live physical iPhone capture on macOS.
3. **Polish** (4.5–4.10): small differences in frame picking, labels and error handling between the Rust and Swift engines.
4. **Not planned:** click logging on Linux (3.2–3.5), iOS Simulator off macOS.

**CI:** Windows + Linux tests (`cross-platform.yml`, `desktop.yml`) run on every pull request and on `main`. Branches without a PR can be tested with "Run workflow".
