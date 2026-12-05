# ReelBrief Mobile Device Mode Plan: Synchronized Screen + Voice + Device Logs (iOS & Android)

> **Goal**: Plug in an **iPhone** or **Android phone** (or boot an iOS Simulator / Android Emulator), hit record in **ReelBrief**, and talk through bugs or UX issues while using the mobile app. ReelBrief records **three synchronized streams on one unified timeline (`t = 0.000s`)**:
> 1. **The phone's screen** (crisp mobile video)
> 2. **Your computer's microphone** (your spoken feedback, transcribed 100% locally)
> 3. **Live device logs** (`adb logcat` / iOS `syslog` / Simulator `log stream`)
>
> When you stop recording, ReelBrief produces a single `FEEDBACK.md` where **every spoken moment** includes: your verbatim quote, a before/after phone screenshot (when the UI changed), **and the exact synchronized device log snippet (`[t - 8s, t + 2s]`)** with crashes, stack traces, and failed network calls automatically highlighted for AI coding agents.

---

## 1. Why Mobile Device Mode Is a Game-Changer

Mobile bugs are notoriously painful to report to coding agents:
- Screenshots alone miss the crash stack trace or HTTP 500 response that happened 2 seconds earlier.
- Raw `logcat` / `syslog` dumps are 50,000 lines of OS noise that blow past LLM context windows.
- By anchoring **your voice**, **the phone screen**, and **the device's live log stream** to the exact same `t = 0.000s` clock, ReelBrief slices out only the **10-second log window** around what you actually talked about — turning a 3-minute phone test session into a surgical, zero-cloud bug report.

---

## 2. Capture Backends by Mobile Platform

### A. Android (Physical Phone via USB or Wireless ADB + Android Emulator)

Android works identically across **macOS, Windows, and Linux** using `adb` + `scrcpy`:

| Stream | Tool & Exact Command | Why This Tool |
| :--- | :--- | :--- |
| **Device Discovery** | `adb devices -l` (detects USB, Wireless ADB, and running Emulators) | Standard, zero-config once USB Debugging is enabled |
| **Phone Screen Video** | **`scrcpy --serial <id> --no-window --no-audio --record=<tmp>/device.mp4 --record-format=mp4`** | **Far superior to `adb screenrecord`**: no 3-minute hard cap, no storage written to phone, handles device rotation cleanly, `--no-window` runs headless in the background (`Ctrl+C` / `SIGINT` finalizes the `.mp4` cleanly) |
| **Host Microphone** | Native host mic capture (macOS `AVAudioEngine` / `AVCaptureSession`, Win/Linux `cpal` / `ffmpeg`) → `<tmp>/mic.wav` (16 kHz mono PCM) | Records your voice directly from your Mac/PC mic while your hands are on the phone |
| **Live Device Logs** | **`adb -s <id> logcat -v epoch,usec,threadtime`** (optionally filtered by active app PID via `adb shell pidof <package>` or `--pid=<pid>`) | `-v epoch,usec` emits microsecond Unix epoch timestamps (`1764960123.452189`) for exact timeline math; zero loss of crashes (`AndroidRuntime`, `FATAL EXCEPTION`, `ANR`, `OkHttp`/`Retrofit` errors) |

**Stop Sequence (Android):**
1. Send `SIGINT` to `scrcpy` (wait up to 3s for clean MP4 moov-atom flush).
2. Stop host mic recorder & terminate `adb logcat` process.
3. Run ReelBrief's synchronized post-processor.

---

### B. iOS / iPhone (Physical iPhone via USB + iOS Simulator on macOS)

#### 1. iOS Simulator (macOS — Zero Setup, Built into Xcode CLI Tools)

| Stream | Tool & Exact Command | Notes |
| :--- | :--- | :--- |
| **Discovery** | `xcrun simctl list devices booted --json` | Automatically detects booted simulator UDID, name, and runtime |
| **Screen Video** | **`xcrun simctl io <udid> recordVideo --codec=h264 --force <tmp>/device.mp4`** | Native, lossless-quality H.264 capture; send `SIGINT` to finalize cleanly |
| **Host Microphone** | Native `AVAudioEngine` / `AVCaptureSession` → `<tmp>/mic.wav` | 16 kHz mono PCM |
| **Live Logs** | **`xcrun simctl spawn <udid> log stream --style ndjson --level debug --predicate 'process == "<AppName>" OR eventType == logEvent'`** | Structured NDJSON with exact timestamps, subsystem, category, process name, and `messageType` (`Default`, `Info`, `Error`, `Fault`) |

#### 2. Physical iPhone over USB (macOS Native + Cross-Platform Path)

| Stream | macOS Native (Recommended) | Cross-Platform (Windows / Linux) |
| :--- | :--- | :--- |
| **Discovery** | `xcrun devicectl list devices --json-output <tmp>/devices.json` (Xcode 15+ CoreDevice) or `pymobiledevice3 usbmux list` | `pymobiledevice3 usbmux list` (pure Python, works on Win/Linux/macOS) |
| **Screen Video** | **Native macOS `AVFoundation` + `CoreMediaIO`**: Enable `kCMIOHardwarePropertyAllowScreenCaptureDevices = 1` on `kCMIOObjectSystemObject`, then select the connected iPhone as an `AVCaptureDevice` (`muxed` media type) and record via `AVCaptureMovieFileOutput` — the exact same 60fps zero-latency pipeline QuickTime Player uses! | `pymobiledevice3` / `go-ios` screenshot/QuickTime-USB muxer (or AirPlay receiver fallback); full native capture is macOS-first |
| **Host Microphone** | Same `AVCaptureSession` (or dedicated `AVAudioEngine`) → `<tmp>/mic.wav` | Host `cpal` / `ffmpeg` mic capture |
| **Live Device Logs** | **`pymobiledevice3 syslog live`** (supports iOS 17+ RSD tunnels over USB/Wi-Fi, filterable by `--match <AppName>`) or **`idevicesyslog`** (`libimobiledevice`) | **`pymobiledevice3 syslog live`** (identical CLI across OSes) |

---

## 3. Synchronized Timeline & Clock Alignment Algorithm

A common pitfall when merging host audio + device video + device logs is **clock skew** (the phone's wall clock may differ from the Mac/PC clock by 0.5–3 seconds, or drift slightly).

### Sync Anchor Protocol (`t = 0.000s`)

1. **Pre-Roll Sync Anchor (immediately before starting capture)**:
   - Record host monotonic + wall clock: `T_host_start = Date().timeIntervalSince1970`.
   - Query device wall clock once at start:
     - **Android**: `adb -s <id> shell date +%s.%N` → `T_device_start`.
     - **iOS Simulator**: Shares host macOS clock (`skew = 0.0s`).
     - **Physical iPhone**: Compare `T_host_start` against the timestamp of the first incoming `syslog` packet (`T_first_log_device` vs `T_first_log_host_received`).
   - Compute clock offset:
     ```text
     clock_skew = T_device_start - T_host_start
     ```
2. **Start All 3 Streams Together**:
   - Launch `log_stream` first (buffers ~2s pre-roll so early events aren't missed).
   - Start `device_video` and `host_mic` simultaneously; record exact host start timestamp `T_rec_start` (and adjust by ~150ms if `scrcpy` prints its first frame timestamp / `AVCaptureFileOutput` invokes `didStartRecording`).
3. **Unified Timeline Conversion**:
   - Every **Whisper speech segment** is already in host-mic relative seconds: `t_speech = [startSec, endSec]`.
   - Every **video frame** is in device-video relative seconds: `t_video = t_speech` (since `device_video` and `host_mic` start together).
   - Every **device log line** with device epoch timestamp `T_log_device` maps cleanly onto the unified timeline:
     ```text
     t_log = (T_log_device - clock_skew) - T_rec_start
     ```

---

## 4. Moment-Anchored Context Extraction (Frames + Logs)

For each coalesced spoken feedback moment at timestamp `t` (start/midpoint of the user's comment):

1. **Mobile Multi-Offset Frame Comparison** *(reuses ReelBrief's existing engine)*:
   - Extract phone frames from `device.mp4` at **`t - 6s`, `t - 3s`, `t - 1s`, and `t`**.
   - Run the same downsampled visual diff (`Low` / `Medium` / `High` sensitivity), ignoring the top mobile status bar (~5% height) so battery/clock/signal changes don't trigger false visual diffs.
   - If the screen changed (e.g., tapping Checkout → error toast/modal appears), stitch a crisp **side-by-side portrait comparison PNG** (`BEFORE · 00:18` | `AFTER · 00:24`) — portrait mobile frames look especially great side-by-side!
   - If static, save a single crisp full-res portrait PNG (deduplicated against the previous moment).

2. **Synchronized Log Window Slicing (`[t - 8s, t + 2s]`)**:
   - Why `[t - 8s, t + 2s]`? People typically trigger a bug on their phone, see it fail, and speak 2–6 seconds later. Looking 8s back and 2s forward captures the triggering tap, the network request, the exception/crash, and the immediate aftermath.
   - **Smart Log Filtering & Ranking (100% Local, Zero LLM)**:
     1. **App-scope filter**: Prefer lines matching the target app's package/process name (user-selectable or auto-detected from foreground app via `adb shell dumpsys window | grep mCurrentFocus`).
     2. **Noise stripping**: Drop known noisy OS subsystems (`SurfaceFlinger`, `Choreographer` frame-skip spam unless severe, `AudioTrack`, `SpringBoard` idle pings, duplicate consecutive lines collapsed as `... (repeated 14x)`).
     3. **Severity & Pattern Highlighting**: Automatically promote and tag lines matching:
        - `FATAL EXCEPTION`, `UncaughtException`, `SIGABRT`, `EXC_BAD_ACCESS`, `ANR in`
        - Log level `E` / `F` (Android) or `Error` / `Fault` (iOS)
        - HTTP `4xx` / `5xx`, `TimeoutException`, `NSURLErrorDomain`, `JSONDecodingError`
     4. **Budget cap**: Include up to **25 most relevant lines** per moment inline in `FEEDBACK.md`, and write the full filtered window to `logs/moment-02.log` + full session log to `logs/device-full.log`.

---

## 5. Upgraded Mobile `FEEDBACK.md` Output Format

Coding agents get the **spoken feedback**, **before/after phone UI**, and **exact synchronized logs** in a single concise file:

```markdown
# ReelBrief Mobile Session — 2026-12-06 14:22:10

- **Device**: Pixel 9 Pro (Android 16 · USB) — `com.acme.shop`
- **Duration**: 00:48 · **Moments**: 2 · **Errors Captured**: 1 Crash, 1 HTTP 500
- **Full Logs**: [`logs/device-full.log`](logs/device-full.log) · **Transcript**: [`transcript.md`](transcript.md)

---

## 1. `[00:14]` — `[Visual Change Detected]` · `[1 Error in Log Window]`

> "When I tap Place Order with an empty promo code, the spinner freezes for a second and then shows this generic unknown error banner."

![Before and after comparison at 00:14](screenshots/moment-01-diff.png)

<details open>
<summary>Synchronized Device Logs (00:06 – 00:16 · 4 relevant lines)</summary>

```text
[+00:11.402] I/CheckoutVM: submitOrder(cartId=8821, promoCode="")
[+00:11.845] E/OkHttp:     <-- 500 Internal Server Error https://api.acme.dev/v2/orders (441ms)
[+00:11.849] E/CheckoutVM: OrderSubmitException: promo_code must be null or >= 3 chars
[+00:11.855] W/ToastUI:    Showing fallback error banner ("Something went wrong")
```
</details>
```

---

## 6. Menu Bar UX Integration

In ReelBrief's macOS Menu Bar (and future Windows/Linux tray):
- **Source Selector** expands seamlessly from displays to include connected devices:
  - `Displays` → Built-in Retina Display, External Monitor
  - `Mobile Devices (Detected)` → `📱 Pixel 9 Pro (Android USB)`, `📱 iPhone 16 Pro (USB)`, `📱 iPhone 16 Simulator (Booted)`
- Selecting a mobile device automatically enables:
  - **Target App Filter** (Auto-detect foreground app, or pick from installed/running apps)
  - **Capture Device Logs** toggle (default `ON`)
  - **Record Host Microphone** toggle (default `ON`)
- Same global hotkey (`Cmd+Shift+9`), same 3 recording modes, same `feedback/latest/` folder + "Copy AI Assistant Prompt" button!

---

## 7. Phased Implementation Roadmap

| Phase | Target | Key Deliverables |
| :--- | :--- | :--- |
| **Phase 1: Android USB + iOS Simulator MVP (macOS)** *(1–2 weeks)* | macOS `ReelBrief.app` + `FeedbackCore` | Device discovery (`adb devices`, `xcrun simctl list`), `scrcpy --no-window --record` & `simctl io recordVideo`, host mic capture, `adb logcat -v epoch,usec` & `simctl log stream --style ndjson`, `LogTimelineAligner.swift` + `LogWindowFilter.swift`, upgraded `FEEDBACK.md` + `session.json` with `logSnippet` & `errorCount`. |
| **Phase 2: Physical iPhone USB Support (macOS)** *(1–2 weeks)* | macOS `ReelBrief.app` | Native `CoreMediaIO` (`kCMIOHardwarePropertyAllowScreenCaptureDevices`) + `AVCaptureSession` 60fps iPhone screen capture, `xcrun devicectl` discovery, and `pymobiledevice3 syslog live` / `idevicesyslog` streaming with automatic RSD tunnel check & friendly setup guide. |
| **Phase 3: Cross-Platform Mobile Mode (Windows & Linux)** *(1–2 weeks)* | `reelbrief-core` + Tauri v2 | Reuse identical Android `scrcpy` + `adb logcat` pipeline on Windows 11 and Linux, plus `pymobiledevice3` iOS log capture. |
| **Phase 4: Smart Mobile Diagnostics (100% Local)** *(1 week)* | `FeedbackCore` / `reelbrief-core` | Optional `adb shell dumpsys` / View-hierarchy snapshot at moment `t`, automatic crash-symbolication hook (`ndk-stack` / `atos`), and clickable deep-link from `FEEDBACK.md` to exact line numbers in `logs/device-full.log`. |
