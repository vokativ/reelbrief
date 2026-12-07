# Can Windows & Linux Be "Nothing to Install" Like macOS?

*Research notes, 2026-12-07. Items marked **(verify)** come from secondary sources and should be checked on a clean machine/VM before we rely on them.*

On macOS 26+ ReelBrief needs nothing extra because three things are built into the OS:
**(1) screen recording** (ScreenCaptureKit), **(2) reading/writing video** (AVFoundation), **(3) speech-to-text** (SpeechAnalyzer).

Short answer for Windows and Linux:

| Need | Windows 10/11 | Linux |
|---|---|---|
| Screen + audio recording | ✅ Built in, every PC (Windows.Graphics.Capture + WASAPI + Media Foundation H.264) | ✅ Built in on modern Wayland desktops (xdg-desktop-portal + PipeWire); X11 too |
| Reading/writing video | ✅ Built in (Media Foundation) — ffmpeg not needed | 🟡 GStreamer is on every GNOME/KDE desktop, but **H.264** support depends on the distro; **VP8/WebM** is safe everywhere **(verify)** |
| Speech-to-text | 🟡 New on-device API exists but is **experimental** and hardware-gated (below) | ❌ No system API. Must bundle our own |

**So the practical plan is the same on both:** use the OS for recording and video, and **ship Whisper inside the app** (statically linked whisper.cpp + auto-downloaded model, exactly what macOS 15 does today). Then the user installs *one* thing — ReelBrief — and nothing else. That part is not hardware-driven: Whisper's `base` model runs fine on any recent CPU; a GPU only makes it faster.

---

## Windows

### Recording and video — fully built in (all hardware)
- **Screen capture:** `Windows.Graphics.Capture` (Windows 10 1903+). Captures a monitor or one window → this also gives us "Only this app".
- **Audio:** WASAPI for mic + system-audio loopback.
- **Encode/decode H.264, write/read MP4:** Media Foundation (`IMFSinkWriter` / `IMFSourceReader`). Microsoft's docs show decoding audio straight to WAV with the Source Reader, and video frames as RGB32 — exactly what our engine needs instead of ffmpeg.
- **Rust:** the `windows-capture` crate wraps WGC and has a hardware-accelerated MP4 encoder built on Media Foundation. Reading would use the `windows` crate (`Win32::Media::MediaFoundation`) directly.
- **Catch:** Windows "N"/"KN" editions (EU/Korea) ship without media codecs; users there install the free *Media Feature Pack*. That's the only Windows setup where video isn't built in.

### Speech-to-text — depends on Windows version, hardware, and Microsoft finishing the API
| Option | Who gets it | Usable for us? |
|---|---|---|
| **Windows AI Speech Recognition** (`Microsoft.Windows.AI.Speech`: `SpeechRecognitionModel`, `BatchRecognition.RecognizeFromFile`) | Windows 11 **24H2+**. **Copilot+ PCs (NPU):** model preinstalled. **Other PCs:** must meet the "recommended" CPU (4+ cores, 3 GHz+, 32 MB+ L3 — a recommendation, not a hard minimum); model downloads on demand via Windows Update. GPU not used. | **Not yet.** Experimental only (Windows App SDK 2.2.2-experimental9 → 2.5.4-experimental), "not supported in production," **can't be published to the Store**. Needs MSIX packaging + `systemAIModels` capability. Docs show plain text output — **no word timestamps documented** (we need them for notes/flags). Languages not documented; Build 2026 said English first. One community report says the stable 2.7 package doesn't ship the speech DLLs **(verify)**. |
| `Windows.Media.SpeechRecognition` (old UWP dictation) | All Windows 10/11 | **No.** Dictation uses a Microsoft web service — fails offline, and it's cloud, which breaks our "nothing leaves your PC" promise. |
| SAPI 5 desktop engine | All Windows | **No.** Works offline from a WAV, but old accuracy, few languages, no modern timing. |
| **Bundled Whisper** (whisper.cpp via `whisper-rs`, CPU build) | **Every Windows 10/11 PC** | **Yes — recommended now.** Statically linked into `reelbrief.exe`, model auto-downloaded on first use (~148 MB). Optional Vulkan build for GPUs (needs the VC++ runtime and a GPU driver; ship CPU as the default). |

**Windows verdict:** Today, *Windows 10/11 on any hardware* can be "install only ReelBrief" — built-in recording/video + bundled Whisper. Revisit the Windows AI speech API when it goes stable and documents word timestamps; then Copilot+ PCs (and fast-CPU Windows 11 24H2 PCs) could skip the Whisper model download, the same way macOS 26 does.

---

## Linux

### Recording — built in on modern desktops
- **Wayland (Ubuntu 22.04+, Fedora, KDE Plasma 6, most current distros):** the `xdg-desktop-portal` ScreenCast portal + PipeWire are preinstalled. The user picks a screen or a window in the system dialog (that dialog also gives us "Only this app"). Rust: `ashpd` for the portal → PipeWire node id → GStreamer `pipewiresrc`.
- **wlroots compositors (Sway, Hyprland):** need `xdg-desktop-portal-wlr`/`-hyprland` and correct `XDG_CURRENT_DESKTOP`/`WAYLAND_DISPLAY` in the systemd user session — usually present, sometimes not.
- **X11:** can grab the screen directly.
- **Audio:** PipeWire (or PulseAudio) is on every desktop distro.

### Video — built in, but pick the codec carefully
- GStreamer is part of every GNOME and KDE desktop (the default video players use it).
- **H.264 is the problem:** Fedora gets H.264 via Cisco's OpenH264 repo (enabled by default); Ubuntu shows a "install codecs" prompt; others vary. Fedora's default ffmpeg is the codec-light `ffmpeg-free`.
- **VP8/VP9 in WebM** encoders/decoders ship in `gst-plugins-good`, which desktops include by default **(verify on clean Ubuntu/Fedora/Mint/Arch)**. Recording to WebM avoids every codec question. AI assistants only see our PNGs, so the video codec doesn't matter to them; "Keep Video" users get a `.webm` (plays in browsers/VLC).

### Speech-to-text — nothing built in
- GNOME and KDE have **no system speech API** apps can call (as of late 2026). Canonical's **Project Myna** (Ubuntu 24.04/26.04/26.10, GNOME on Wayland, offline) is a tech-preview dictation tool, not an API. A GNOME native-dictation merge request is open but unmerged; KDE has third-party plasmoids. **(verify — sources disagree on KDE)**
- **Bundle Whisper**, same as Windows. Works on every distro and CPU.

### Click logging & hotkeys — a Wayland limit, not hardware
- Wayland deliberately blocks apps from seeing global clicks and the active window. On X11 it works (XInput2). On Wayland, clicks-as-steps will likely be limited or need compositor-specific support → see [PLATFORM_PARITY.md](PLATFORM_PARITY.md) §3.
- Button names via AT-SPI accessibility work on GTK/Qt apps on both X11 and Wayland.
- Global hotkeys on Wayland: the GlobalShortcuts portal (GNOME and KDE) — user approves the shortcut once.

### Packaging that makes Linux "one install"

> **Decision (2026-12-07):** we ship native `.deb`/`.rpm`/AUR with a change-driven install check instead of Flatpak —
> see [LINUX_PACKAGING.md](LINUX_PACKAGING.md). Flatpak notes kept below for reference. Click logging is not planned on Linux.

- **Flatpak** (Flathub) can carry Whisper, GStreamer codecs and the portal client inside the app — the closest Linux gets to "install ReelBrief and nothing else", on any distro.
- `.deb`/`.rpm` would declare GStreamer/PipeWire as dependencies (already on desktops), with Whisper statically linked.

**Linux verdict:** Any modern Wayland or X11 desktop can be "install only ReelBrief" (Flatpak + bundled Whisper + WebM recording). The real limit isn't hardware — it's Wayland's privacy rules around click logging.

---

## Summary: which setups get the macOS-style experience?

| Setup | Nothing else to install? | Speech engine |
|---|---|---|
| macOS 26+ | ✅ today | Apple built-in |
| macOS 15 | ✅ (app auto-downloads Whisper model) | Whisper (`brew install whisper-cpp` today → should be bundled too) |
| Windows 10/11, any PC | ✅ once we bundle Whisper and use Media Foundation | Bundled Whisper |
| Windows 11 24H2+ Copilot+ PC | ✅, and later no model download | Windows AI Speech (when stable + timestamps) |
| Windows N/KN editions | Media Feature Pack needed | Bundled Whisper |
| Linux Wayland (GNOME/KDE), Flatpak | ✅ once bundled | Bundled Whisper (clicks limited by Wayland) |
| Linux X11 | ✅ once bundled | Bundled Whisper (clicks work) |
| Linux wlroots (Sway/Hyprland) | Usually ✅; sometimes needs a portal package | Bundled Whisper |

One extra suggestion: bundle Whisper on **macOS 15** too, so no Mac ever needs Homebrew.

## Sources
- [Windows AI Speech Recognition API (Microsoft Learn)](https://learn.microsoft.com/en-us/windows/ai/apis/speech-recognition)
- [Windows App SDK 2.0 release notes](https://learn.microsoft.com/en-au/windows/apps/windows-app-sdk/release-notes/windows-app-sdk-2-0)
- [Build 2026: Windows as a trusted platform for development](https://blogs.windows.com/windowsdeveloper/2026/06/02/build-2026-furthering-windows-as-the-trusted-platform-for-development/)
- [heise: Local speech recognition for Windows – without cloud](https://www.heise.de/en/news/Local-speech-recognition-for-Windows-without-cloud-11318683.html)
- [Community report: speech DLLs missing in WinAppSDK 2.7 AI package](https://github.com/mizucopo/voice-live-comment/issues/182)
- [Windows.Media.SpeechRecognition namespace](https://learn.microsoft.com/uwp/api/windows.media.speechrecognition) · [Offline use Q&A](https://kiwix.lema.org/stackoverflow.com_en_all_2023-11/questions/68740912/how-to-use-windows-media-speechrecognition-offline)
- [Media Foundation Source Reader](https://learn.microsoft.com/en-us/windows/win32/medfound/processing-media-data-with-the-source-reader) · [Tutorial: Decoding Audio](https://learn.microsoft.com/en-us/windows/win32/medfound/tutorial--decoding-audio)
- [Screen capture to video (WGC + MediaTranscoder)](https://learn.microsoft.com/pl-pl/windows/uwp/audio-video-camera/screen-capture-video) · [windows-capture crate](https://github.com/NiiightmareXD/windows-capture)
- [whisper-rs](https://github.com/tazz4843/whisper-rs) · [whisper.cpp](https://github.com/ggml-org/whisper.cpp) · [Whisper.net Vulkan runtime prerequisites](https://www.nuget.org/packages/whisper.net.runtime.vulkan)
- [ashpd ScreenCast](https://docs.rs/crate/ashpd/latest/source/src/desktop/screencast.rs) · [xdg-desktop-portal-wlr FAQ](https://github.com/emersion/xdg-desktop-portal-wlr/wiki/FAQ) · [Arch Wiki: XDG Desktop Portal](https://wiki.archlinux.org/title/XDG_Desktop_Portal)
- [Ubuntu GStreamer test plan](https://ubuntu.com/project/docs/maintainers/test-plans/desktop-team/GStreamer/) · [Fedora: plugins for movies and music](https://docs.fedoraproject.org/uk/quick-docs/installing-plugins-for-playing-movies-and-music/) · [Fedora H.264 by default](https://discussion.fedoraproject.org/t/h-264-support-in-fedora-workstation-by-default/114521)
- [Project Myna: Speech to Text for Ubuntu Desktop](https://discourse.ubuntu.com/t/introducing-myna-speech-to-text-for-ubuntu-desktop/84251) · [Linux speech-to-text roundup 2026](https://www.fosslinux.com/162487/voice-dictation-linux-accessibility-guide.htm)
