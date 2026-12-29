# System Tools & Dependencies Guide (By Mode)

You only need to install the tools for the modes you actually use. Everything below is free and runs 100% locally on your computer.

---

## Beginner Shortcut — Paste This to Your AI Agent

Don't want to touch terminal commands? Paste this into **Cursor, Claude Code, Antigravity, or ChatGPT**:

> *"Check my OS and install the free local tools needed for ReelBrief ([Desktop Feedback / Android Mobile / iOS Simulator] mode) using my system package manager. Verify each tool is on my PATH."*

---

## Quick Overview by Mode

| Mode | macOS | Windows 11 | Linux (Ubuntu / Fedora / Arch) |
| :--- | :--- | :--- | :--- |
| **1. Video Only** *(Desktop Screen Recording)* | **Nothing extra!** *(Built-in macOS ScreenCaptureKit)* | `ffmpeg` | `ffmpeg` *(+ PipeWire / `xdg-desktop-portal` on Wayland)* |
| **2. Feedback Notes & Screenshots** *(Desktop)* | **macOS 26+: nothing extra** (built-in speech + AVFoundation). macOS 15: `whisper-cpp` + local model (~141 MB, auto-downloaded) | `ffmpeg` + `whisper-cli` (`whisper.cpp`) + local model | `ffmpeg` + `whisper-cli` (`whisper.cpp`) + local model |
| **3. Android Mobile Mode** *(Screen + Voice + Logs)* | `adb` + `scrcpy` *(recommended)* | `adb` + `scrcpy` *(recommended)* | `adb` + `scrcpy` *(recommended)* |
| **4. iOS Simulator / iPhone Mode** | **Xcode** (`xcrun simctl` for Simulator; `xcrun devicectl` or `pymobiledevice3` for physical iPhone roadmap) | Physical iPhone roadmap: `pymobiledevice3` | Physical iPhone roadmap: `pymobiledevice3` |

---

## Mode 1: Video Only (Plain Screen Recorder)

### macOS
- **Nothing extra required.** ReelBrief uses macOS's built-in `ScreenCaptureKit` to record your screen, microphone, and computer audio natively. No virtual audio drivers needed.

### Windows 11
```powershell
winget install Gyan.FFmpeg
```

### Linux
- **Ubuntu / Debian**:
  ```bash
  sudo apt update && sudo apt install -y ffmpeg
  ```
- **Fedora**:
  ```bash
  sudo dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm
  sudo dnf install -y ffmpeg --allowerasing
  ```
  (This is the full ffmpeg from RPM Fusion. Fedora's own `ffmpeg-free` has no H.265 decoder, so it cannot read recordings made on a Mac. `reelbrief-cli doctor` tells you if your ffmpeg is the limited one. On a machine that already has `ffmpeg-free`, use `sudo dnf swap -y ffmpeg-free ffmpeg --allowerasing` for the second step.)
- **Arch Linux**:
  ```bash
  sudo pacman -S --needed ffmpeg
  ```
*(On Wayland desktops, PipeWire and `xdg-desktop-portal` are already pre-installed on modern Ubuntu, Fedora, and KDE Plasma.)*

---

## Mode 2: Feedback Notes & Screenshots (Desktop)

### macOS
- **macOS 26 or newer: nothing to install.** ReelBrief reads the video with Apple's AVFoundation and turns speech into text with Apple's on-device speech recognition (`SpeechAnalyzer`). The first time you use a language, macOS downloads its speech model by itself (one time, no account needed). Pick the language you speak in **More › Language You Speak**.
- **macOS 15:** Apple's new speech engine isn't available, so ReelBrief uses Whisper instead:
  ```bash
  brew install whisper-cpp
  ```
  The offline `ggml-base.en.bin` voice model (~141 MB) downloads automatically on first use, along with a small silence detector file (<1 MB) that keeps word timing accurate. `ffmpeg` is **no longer needed** on macOS.
- **Optional, advanced — “Name the buttons I click”** (More › Advanced, after turning on “Add my clicks as steps”): System Settings › Privacy & Security › Accessibility › turn on ReelBrief. Without it, clicks are still logged as time + position + app/window. ReelBrief never records keystrokes or text-field contents.

### Windows & Linux
Windows and Linux don't ship a built-in speech engine or video toolkit that ReelBrief can use, so the tools below are required there.

### Windows 11 (`winget`)
1. Install `ffmpeg`:
   ```powershell
   winget install Gyan.FFmpeg
   ```
2. Install `whisper-cli` (`whisper.cpp`):
   Download the latest Windows release (`whisper-bin-x64.zip` or `whisper-blas-bin-x64.zip`) from [`ggml-org/whisper.cpp` Releases](https://github.com/ggml-org/whisper.cpp/releases) and add `whisper-cli.exe` to your `PATH` (or pass `--whisper <path>` to `reelbrief-cli`).

### Linux
- **Ubuntu / Debian / Mint**:
  ```bash
  sudo apt update && sudo apt install -y ffmpeg
  sudo apt install whisper.cpp-tools   # Debian 14 testing, Ubuntu 26.10+
  ```
  On older releases there is no `whisper-cli` package, so build it from source (takes ~1 min):
  ```bash
  sudo apt install -y cmake build-essential
  git clone https://github.com/ggml-org/whisper.cpp.git && cd whisper.cpp
  cmake -B build && cmake --build build -j && sudo cp build/bin/whisper-cli /usr/local/bin/
  ```
- **Fedora** (Fedora's `whisper-cpp` package has no command-line tool, so build `whisper-cli` yourself):
  ```bash
  sudo dnf install -y cmake gcc-c++   # ffmpeg: see the Fedora steps above (RPM Fusion)
  git clone https://github.com/ggml-org/whisper.cpp.git && cd whisper.cpp
  cmake -B build && cmake --build build -j && sudo cp build/bin/whisper-cli /usr/local/bin/
  ```
  (Fedora's `ffmpeg-free` cannot read H.265 recordings, so use the RPM Fusion ffmpeg unless `reelbrief-cli doctor` says your ffmpeg can read H.265 and H.264.)
- **Arch Linux / Omarchy** (`whisper-cpp` is in the official `extra` repository and includes `whisper-cli`):
  ```bash
  sudo pacman -S --needed ffmpeg whisper-cpp
  ```

**The Arch package from [Releases](https://github.com/vokativ/reelbrief/releases) installs `whisper-cpp` for you.** Then open Setup in ReelBrief
and press **Download English speech file**. It is about 148 MB, downloaded once, and turns your voice into notes and
subtitles on your computer.

**Voice model by hand (all systems):** download `ggml-base.en.bin` (~148 MB) from
[Hugging Face](https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin) and put it in
`~/.local/share/reelbrief/models/` (Linux) or `%LOCALAPPDATA%\ReelBrief\models\` (Windows).

*(Windows note: the finished Windows app will ship through the Microsoft Store, see [SIGNING_AND_DISTRIBUTION.md](SIGNING_AND_DISTRIBUTION.md). The `winget` steps above are for the command-line tools.)*

---

## Mode 3: Android Mobile Mode (Phone Screen + Voice + Live Logs)

Requires **`adb`** (Android Platform Tools) for device discovery and `adb logcat` logs, plus **`scrcpy`** *(recommended)* for smooth, unlimited-length background screen recording. Without `scrcpy`, ReelBrief falls back to `adb shell screenrecord` (which Android caps at 3 minutes).

### macOS
```bash
brew install android-platform-tools scrcpy
```

### Windows 11
```powershell
winget install Google.PlatformTools Genymobile.scrcpy
```

### Linux
- **Ubuntu / Linux Mint**:
  ```bash
  sudo apt update && sudo apt install -y adb scrcpy
  ```
- **Debian** (`scrcpy` is not in Debian's main archive, so `apt install scrcpy` fails there; install `adb` with apt and get `scrcpy` from its [releases page](https://github.com/Genymobile/scrcpy/releases)):
  ```bash
  sudo apt update && sudo apt install -y adb
  ```
- **Fedora** (`scrcpy` is not in Fedora's own repositories, so it comes from a COPR):
  ```bash
  sudo dnf install -y android-tools
  sudo dnf copr enable -y zeno/scrcpy && sudo dnf install -y scrcpy
  ```
- **Arch Linux / Omarchy**:
  ```bash
  sudo pacman -S --needed android-tools scrcpy
  ```

*(Make sure **USB Debugging** is turned on in your Android phone's Developer Options and tap **Allow** when you plug it in.)*

---

## Mode 4: iOS Simulator & iPhone Mode (macOS)

- **iOS Simulator (supported today)**: Install **Xcode** from the Mac App Store. It provides `xcrun simctl` for both Simulator screen recording and live structured system logs (`log stream --style ndjson`).
- **Physical iPhone** is under investigation. See the [USB and local network comparison](RECORDING_BACKLOG.md#phones-and-synchronized-logs) for macOS, Windows and Linux.

---

## Quick Verify Command

Run this in your terminal to confirm what's installed:

```bash
reelbrief-process --doctor      # macOS: shows built-in speech status
which ffmpeg ffprobe whisper-cli adb scrcpy xcrun   # Windows/Linux
```
