# Android connections and Video subtitles

Plan for [#14 Video subtitles](https://github.com/vokativ/reelbrief/issues/14) and [#17 Android pairing](https://github.com/vokativ/reelbrief/issues/17). Source reviewed at `5189b77`, 2026-12-29.

## Summary

| | #14 · Video subtitles on Windows and Linux | #17 · Android USB and Wi-Fi |
| --- | --- | --- |
| **Recommendation** | Build this first. Save the MP4 as today, then run a separate subtitle job on the saved file. | Fix the wrong-source and lost-footage bugs first. Then test an externally paired phone. Build the pairing sheet last. |
| **Difficulty** | Medium. Speech, track choice and SRT layout already exist in Rust. The work is the background job, stopping it cleanly and telling the user the result. | Hard overall. The bug fixes are small to medium. Pairing in two front ends and measuring sync on real phones are the hard parts. |
| **Needs** | `whisper-cli`, the English speech file and FFmpeg on the computer. Two shared fixes listed below: stopping child programs on Windows and removing temporary voice files. | adb, scrcpy, an Android 11+ phone, a trusted network and all three hosts. |
| **Does not need** | #17, a phone or a new download. | #14. The new Arch build is tracked in #11. |

The two can ship separately. They meet in one test: an Android Video recording with narration from the computer's microphone.

### What the evidence is

- **Tested here (Linux, synthetic files, no phone).** The current CLI with a stand-in for `whisper-cli` wrote a correct `.srt`, left a voice file behind when stopped, and moved late speech too early. FFmpeg kept the `Microphone` track name in an MP4. mpv 0.42.0 and VLC 3.0.24 found a matching `.srt` by themselves. Player results come from their logs, without looking at the picture.
- **Tested earlier.** The [parity tracker](PLATFORM_PARITY.md) records one Windows Store-package USB run with an Android 11 OPPO.
- **Read in source.** All other statements about ReelBrief's code. Links point to the files.
- **Not tested.** Real speech recognition for this plan (`whisper-cli` is not installed on this computer), anything on Windows or macOS, any phone over USB or Wi-Fi, and every proposed design below.

### Bugs found in the current code

| Bug | Evidence | Belongs to |
| --- | --- | --- |
| If the chosen phone disappears, Qt and Mac silently select the computer screen. Record then films the wrong thing. | Read in source. The Qt [UI tests](../cross-platform/desktop/tests/ui_tests.cpp) expect it. | #17 |
| Both device lists drop a wireless phone whose adb serial contains a space, such as `adb-… (2)._adb-tls-connect._tcp`. adb prints this after a name clash. | Read in source. The adb format is documented in [Flutter](https://github.com/flutter/flutter/issues/189972) and [.NET Android](https://github.com/dotnet/android/issues/14344) reports. | #17 |
| Mac without scrcpy deletes the recording from the phone even if copying it failed. | Read in [MobileRecorder.swift](../Sources/FeedbackRecorderApp/MobileRecorder.swift). | #17 |
| On Mac, if opening the microphone file throws after phone capture has started, capture keeps running and later phone recordings are refused. | Read in the same file and its caller. | #17 |
| If the phone video can't be finished in Qt, the message names the MKV but not the saved microphone and log files. | Read in [androidrecorder.cpp](../cross-platform/desktop/src/androidrecorder.cpp) and [controller.cpp](../cross-platform/desktop/src/controller.cpp). | #17 |
| Stopping a brief leaves `audio_16k.wav`, the person's voice, in the temporary folder. | Tested on Linux with SIGTERM, the signal the app sends. | #14, shared |
| Stopping a brief on Windows ends only `reelbrief-cli`. A running FFmpeg or Whisper is not stopped. | Read in [briefrunner.cpp](../cross-platform/desktop/src/briefrunner.cpp). Not run on Windows. | #14, shared |
| If the microphone track starts after the picture, transcript and subtitle times are too early. A track starting 1 second late lost that second. | Tested with FFmpeg and the arguments in [media.rs](../cross-platform/crates/reelbrief-core/src/media.rs). How often real recordings do this is unknown. | #14, shared |
| Qt names a plain Video after the time it was saved. Mac and briefs use the time Record was pressed. The parity tracker (4.8) says they match. | Read in `controller.cpp`. | #14 |
| Brief + Video ignores a failed subtitle write and says nothing. | Read in [lib.rs](../cross-platform/crates/reelbrief-core/src/lib.rs). | #14 |

## What people may need to download

ReelBrief should say why each item is needed before a download starts. Show only what is missing for the chosen feature. Pressing Record or Stop for Video must never start a download. Recordings stay on the computer.

### Cross-platform tool discovery & on-demand download (note for Windows & Linux)

On **macOS** (implemented 2026-12-30), `adb` and `scrcpy` are checked in this order before offering the on-demand download:
1. User-installed SDK / package locations: `$ANDROID_HOME/platform-tools`, `$ANDROID_SDK_ROOT/platform-tools`, `~/Library/Android/sdk/platform-tools` (Android Studio), `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, and `PATH`.
2. ReelBrief's verified on-demand helper folder (`~/Library/Application Support/ReelBrief/tools/android/`), fetched from pinned `Genymobile/scrcpy` `v5.2` (~13 MB arm64 / ~14 MB x86_64, self-contained with `adb`, `scrcpy`, and `scrcpy-server`, checked by SHA-256).
3. Cold-install testing on a dev machine without uninstalling anything: set `REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1`.
4. Weekly CI version-check: `.github/workflows/check-android-tools.yml`.

When bringing this to **Windows and Linux** later, follow the same order — check Android Studio's SDK folder (`%LOCALAPPDATA%\Android\Sdk\platform-tools` on Windows, `~/Android/Sdk/platform-tools` on Linux) and `$ANDROID_HOME` / `$ANDROID_SDK_ROOT` / package-manager installs first, then fall back to a pinned, SHA-256-verified on-demand `scrcpy` download.

| Item | Why it is needed and what it does | How people get it |
| --- | --- | --- |
| **English speech file**, 148 MB, from Hugging Face | Whisper needs it to recognise English words. Without it there are no spoken notes or subtitles. Video still works. | **Windows Store:** included. **Linux:** press **Download English speech file** in Setup. ReelBrief checks the file before using it. **Other Windows builds:** copy the command shown in Setup. **Mac:** only when Apple's speech recognition can't be used. Press **Download** in the panel, or let the first brief get it. |
| **Whisper** (`whisper-cli`) | The program that turns your voice into words, on your computer. It uses the speech file above. | **Windows Store:** included. **Arch:** installed with the current package recipe. **Other Linux and Windows builds:** follow the hint in Setup. Some Linux systems have no ready package. **Mac:** only when Apple's speech recognition can't be used. |
| **FFmpeg** (`ffmpeg`, `ffprobe`) | Finishes the video file and reads its sound. The Windows and Linux app needs it for every recording, even without subtitles. | **Windows Store:** included. **Arch:** installed with the package. **Others:** copy the command from Setup. |
| **Apple speech language**, managed by macOS | Lets macOS 26 or later recognise the language you speak. | macOS downloads it once if that language is missing. |
| **Pause detector**, under 1 MB, optional | Helps Whisper place words correctly around silence. | **Windows Store:** included. **Mac:** comes with the speech file. **Linux:** `reelbrief-cli doctor` prints a command. Setup does not offer it. |
| **adb**, optional | Connects the computer to an Android phone and reads its log. Only phone recording needs it. | **Windows:** comes with scrcpy. **Arch:** `sudo pacman -S --needed android-tools scrcpy`. **Mac:** `brew install --cask android-platform-tools`. Or use [Google's download](https://developer.android.com/tools/releases/platform-tools). |
| **scrcpy**, optional | Records the phone's screen. Only phone recording needs it. | **Windows:** `winget install -e --id Genymobile.scrcpy`. **Arch:** command above. **Mac:** `brew install scrcpy`. Other systems: [Windows](https://github.com/Genymobile/scrcpy/blob/master/doc/windows.md), [Linux](https://github.com/Genymobile/scrcpy/blob/master/doc/linux.md), [macOS](https://github.com/Genymobile/scrcpy/blob/master/doc/macos.md). |
| **Phone maker's USB driver**, Windows, sometimes | Lets Windows talk to some phones over a cable. | [Google's list of drivers](https://developer.android.com/studio/run/oem-usb). Try the phone first. |

The Linux button is in [SetupWindow.qml](../cross-platform/desktop/src/qml/SetupWindow.qml). It appears when the person's own speech file is missing or damaged. [voicedownload.cpp](../cross-platform/desktop/src/voicedownload.cpp) checks size and SHA-256, and replaces the old file only after both pass. Its current text already explains the source, size, purpose and privacy. Keep it.

Setup shows its phone section on every computer, with install hints until adb and scrcpy are found. Add the connection help from #17 there and in the source picker. Don't suggest another copy of a tool that works. If a bundled Windows file is damaged, say “Repair or update ReelBrief”.

**Suggested text when speech tools are missing.** “ReelBrief needs two things to write subtitles. Whisper turns your voice into words. The speech file teaches it English. You can skip both and still save videos.”

## #14 · Subtitles for Video on Windows and Linux

### How it works today

**Mac.** With subtitles and the microphone on, a computer recording is [transcribed while it runs](../Sources/FeedbackRecorderApp/MenuBarController.swift). If that gives no words, or for a phone recording, ReelBrief transcribes the microphone after Stop. It then saves the movie, writes the `.srt` and shows one message. The app stays busy throughout, so subtitles delay both the saved video and the next recording. The Whisper path never downloads a model here. The Apple path can ask macOS to fetch a missing language, through [SpeechTranscription.swift](../Sources/FeedbackCore/SpeechTranscription.swift).

**Windows and Linux.** `Controller::onFinished` sends Video to `saveVideo`, which never calls `reelbrief-cli`. Brief + Video does get an `.srt`. The Settings switch “Save subtitles with videos” is on by default, so its text promises more than plain Video delivers.

**Phone sound in Qt.** This is confirmed in `controller.cpp`:

- When FFmpeg adds the microphone successfully, ReelBrief deletes the separate WAV, the original phone video and the log.
- When adding it fails, or FFmpeg is missing, the silent video is saved and the WAV is moved beside it as `<video name>-microphone.wav`. If that move fails, the WAV stays where it was.

A subtitle job must therefore use the files that exist **after** saving, never the paths the recorder reported.

### Proposed design

Save first, exactly as now. Once the video has its final name, start `reelbrief-cli subtitles` in the background.

```text
reelbrief-cli subtitles <saved video> [--audio <microphone.wav>] [--language <code>]
```

It finds the voice track, runs Whisper, writes the `.srt` and prints one JSON object such as `{"version":1,"outcome":"written","path":"…"}`. The other outcomes are `noSpeech`, `noMicrophone`, `toolsMissing` with the tool's name, and `alreadyExists`. Real errors use a non-zero exit code. It never creates a `feedback` folder, notes or screenshots, and never moves or edits the video. A subcommand suits this better than the brief command, which requires a project and always makes a session.

| File | Change |
| --- | --- |
| [lib.rs](../cross-platform/crates/reelbrief-core/src/lib.rs) | Add the subtitle job from the existing track lookup, WAV extraction and `transcribe_words`. Share the private work folder code. Report a failed subtitle write in Brief + Video too. |
| [subtitles.rs](../cross-platform/crates/reelbrief-core/src/subtitles.rs) | Keep the cue rules. Replace the direct `fs::write` with a safe write that never replaces a file. |
| [media.rs](../cross-platform/crates/reelbrief-core/src/media.rs) | Keep the silence before a late track, for example with [`aresample=async=1:first_pts=0`](https://ffmpeg.org/ffmpeg-resampler.html). This restored the missing second in the test here. Recheck briefs, which share this code. |
| [reelbrief-cli main.rs](../cross-platform/crates/reelbrief-cli/src/main.rs) | Add the subcommand, JSON outcomes and argument tests. |
| New `subtitlerunner.h/.cpp` beside [briefrunner.cpp](../cross-platform/desktop/src/briefrunner.cpp) | Run one job at a time. Share the code that stops the CLI and its children. On Windows use a [Job Object](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects). |
| [controller.h/.cpp](../cross-platform/desktop/src/controller.cpp) | Queue a job from both save paths. Name the video after the recording start. Keep subtitle state separate from the recording phase. |
| `PanelWindow.qml`, `tray.cpp`, `CMakeLists.txt` | Show the state, add Stop and Try again, register the new files. |
| CLI, `brief_tests.cpp`, `ui_tests.cpp`, [PLATFORM_PARITY.md](PLATFORM_PARITY.md) | Add the tests below. Correct rows 1.8 and 4.8 after they pass. |

**When a job starts.** All of these must be true: the mode was Video, the video was saved, the subtitle switch was on, and a microphone was recorded. Copy the switch and language when recording starts, so later changes don't affect this video.

**Which sound is used.** Only the person's microphone. Computer sound is never transcribed.

| Recording | Source for subtitles |
| --- | --- |
| Computer screen | The track named exactly `Microphone` in the saved MP4. Require the exact name. The brief's looser rule accepts an unnamed track. |
| Phone, sound added | The same track in the saved MP4. The WAV is already gone. |
| Phone, sound not added | The WAV at its final place, passed with `--audio`. Its sound is held back until ReelBrief sees the phone video start, so its times should fit. Measure the difference on a real phone. |
| Microphone off, or computer sound only | No job. The app shows the message itself. |

If the microphone was lost partway, use what was recorded and keep the existing warning.

**Language.** Use the existing setting. The standard speech file knows English only and always runs as English, so other languages give wrong words. Settings already says this. Don't add another download as part of #14.

**Safe writing.** Write a temporary file in the video's folder, flush it, then give it the final name without replacing anything. `publish_receipt_bytes` in `lib.rs` already does this. Before publishing, check that the video still exists. When choosing the video's name, require that both `<name>.mp4` and `<name>.srt` are free. Otherwise an old `.srt` could appear on a new video. If an `.srt` appears during the job, keep it.

**Stopping and errors.** The video is finished before the job starts, so no subtitle failure may move, rename or delete it. Stop ends the CLI and its children and leaves no `.srt`. Give each job a private temporary folder (`TMPDIR` on Linux, `TMP` and `TEMP` on Windows) and let the app delete it afterwards. Apply this to briefs too, because it fixes the leftover voice file.

**A second recording.** The app returns to Ready as soon as the MP4 is saved. If Record is pressed during a job, stop the job, put it back in the queue and restart it when the app is idle. This keeps Whisper from competing with recording or with a brief. It costs some repeated work. Every job carries its own video path, so results can't reach the wrong video.

**Quit.** Quit during a job stops it and keeps the video. Quit during a Video recording saves the video, then waits for its subtitles, as the app already does for notes. A second Quit stops them. Unfinished jobs are not resumed at the next start.

**Missing speech tools.** The job checks for `whisper-cli` and a valid speech file and returns `toolsMissing`. It never downloads. Today the CLI contains no download code, and the Qt app's only download is the Setup button. Video must not require `doctor` to report ready, because that also covers speech.

### What people see

Show this as one line in the **Latest video** card. Use the problem sound and tray message only for a failure. Missing tools should not interrupt every recording.

| Situation | Text | Button |
| --- | --- | --- |
| Working | “Video saved. Writing subtitles…” | Stop |
| Paused by a recording or brief | “Video saved. Subtitles will continue afterwards.” | None |
| Done | “Subtitles saved next to your video.” | Show in Folder |
| Nothing heard | “No speech was heard, so there are no subtitles.” | None |
| Microphone off | “The microphone was off, so there are no subtitles.” | None |
| No microphone sound in the file | “No microphone sound was recorded, so there are no subtitles.” | None |
| Tools missing | “Video saved. To get subtitles, add the speech tools in Setup.” | Open Setup |
| Failed | “Your video is saved, but the subtitles couldn't be written.” Add the reason if it helps, such as a full disk. | Try again |
| Stopped | “Subtitles stopped. Your video is saved.” | Try again |
| `.srt` already there | “A subtitle file with this name already exists. It was not changed.” | Show in Folder |

With subtitles turned off, say nothing about them. After Setup is complete, the **Tools missing** line should offer **Try again** for that video.

### Acceptance tests

**Automated, with stand-in tools**

1. Each row of both tables above gives the right source, text and files. Include a file with only computer sound and one with an unnamed track. No `.srt` may appear for either.
2. Phone save: sound added, FFmpeg failure, FFmpeg missing, and a WAV that can't be moved.
3. An existing `.srt`, a read-only folder, a full disk, and a video deleted or renamed during the job. The MP4's checksum stays the same and no partial `.srt` remains.
4. Missing program, missing speech file and damaged speech file. Video still saves and there is no network request.
5. Stop, Quit and Record while Whisper runs. No child program, voice file or `.srt` remains on either system. The queued job later finishes for the right video.
6. Microphone tracks that start at 0, 0.5 and 1 second. Every cue is within 50 ms of the stand-in word time.
7. Brief + Video still gives the same subtitles as before, except for corrected late starts.

**Real recordings on installed Windows Store and Arch builds**

1. Record two minutes with a clock on screen. Say a number near the start, middle and end, with one long pause. Also record silence, music from the computer alone, microphone off, and an Android phone with narration.
2. Check that each cue starts within 500 ms of the spoken number and does not drift. This limit is a proposal. If it fails, compare the raw Whisper times before changing cue rules. Whisper can invent words during silence, so test with and without the pause detector.
3. Turn off the network and repeat one recording.
4. Start a second recording while subtitles are being written. Compare dropped frames with a normal recording.

**Players.** Open the real MP4 with its `.srt` beside it. Look at the picture and listen.

| Player | Check | Status |
| --- | --- | --- |
| VLC, Windows and Linux | Subtitles load by themselves and match the voice at three points, also after seeking. | Linux: file found and loaded. Text on screen not checked. Windows (2026-12-30): auto-detected and loaded UTF-8 sidecar `Test čü clip.srt` (priority 4, 2 cues) via VLC verbose log; visual playback not checked. |
| mpv, Linux | Same check with default settings. The [manual](https://github.com/mpv-player/mpv/blob/master/DOCS/man/options.rst) says a matching name loads by default. | File found and selected. Text on screen not checked. |
| Media Player, Windows 11 | Record whether it loads by itself or must be picked by hand. | Not tested. |
| YouTube, private upload | The [SRT file](https://support.google.com/youtube/answer/2734698) is accepted without edits and stays in time. | Not tested. Upload only with the owner's permission. |

Also check a file name with spaces and accented letters, and text with characters such as “č” and “ü”.

## #17 · Android USB and Wi-Fi on macOS, Windows and Linux

### First prove what works today

Before changing the pickers, take the same Android 11+ phone and build through the following test on each host. Record the installed app version, phone OS, tool paths and versions, and a sanitized description of the serial format. Keep codes, actual identifiers and addresses out of the report.

1. Make the USB reference brief described under **Device acceptance** below. Stop, unplug and confirm the USB row has gone.
2. With the same adb the app uses, pair outside ReelBrief using `adb pair <pair-address:port>`. Type the code at the prompt. Check `adb devices -l`. If needed, run `adb connect <connection-address:port>` using the main Wireless debugging page. Follow [Google's pairing instructions](https://developer.android.com/tools/adb).
3. Refresh the unmodified picker. Select the exact connected row and repeat the brief. Try both automatic service-name discovery and a manual IP connection. Compare the list, capture, microphone, logs and output against USB. If the terminal works but the app fails, compare executable paths, server and serial before touching capture.
4. Repeat with the cable also connected. Both rows currently show only the phone's model, so they look the same. Check which transport each one records and observe selection after removing one **without starting an unintended recording**. Reproduce the desktop fallback with fakes.

The likely working path is narrow. Both scanners split each `adb devices -l` line on spaces, take the first part as the serial and pass it to both tools. An authorized wireless serial without spaces can pass through today. One with a clash suffix, such as `adb-… (2)._adb-tls-connect._tcp`, is dropped without a message. If the phone is missing from the list, check for this first. A device appearing in a list alone proves neither successful recording nor alignment.

### End-user flow

Add **Connect Android phone** next to Refresh in both source pickers, including empty and error states. Open a keyboard-accessible sheet with **USB**, **Wi-Fi** and **Already paired**. Explain that debugging gives this computer access to the phone, including potentially sensitive logs. Ask people to use a computer and network they trust.

- **USB.** Unlock the phone. In Settings, open Developer options and turn on USB debugging. If hidden, [tap Build number seven times](https://developer.android.com/studio/debug/dev-options). Connect a data cable, approve the computer on the phone, press Refresh and choose the USB row. If approval was dismissed, unlock and reconnect. If offline, reconnect and refresh. For “no permissions” show distro-specific USB rules and login instructions. On Ubuntu check `plugdev` membership and `android-sdk-platform-tools-common`. Keep USB available on older Android versions.
- **Wi-Fi, Android 11 or later.** Put both devices on the same trusted network. In Developer options, turn on Wireless debugging, then open **Pair device with pairing code**. In ReelBrief choose the matching discovered address or enter the **Pairing address and port** shown in that dialog. Enter the six digits and press **Pair**. Keep the dialog open. If it expires or the code is rejected, reopen it and use the new details.
- **Already paired or just paired.** Refresh for an automatic connection. If the phone is absent, show “Go back one screen on your phone. Enter the IP address and port on the main Wireless debugging page.” This **Connection address and port** is a separate field. Never copy the pairing port into it. Press **Connect**. If the network blocks connections, offer USB or another trusted network. A paired device can be disconnected.
- **Record.** Pick a ready row such as “Pixel 8 · Wi-Fi” or “Pixel 8 · USB”. Show a short distinguishing suffix locally when needed. The pill confirms the chosen phone and connection. The computer microphone supplies narration. Computer and phone playback are excluded. In Brief modes, remind people to review log excerpts before sharing.
- **Disconnect.** Offer this on the specific Wi-Fi row while idle. Explain that the connection is shared with other adb tools, and adb may reconnect. To remove trust, open Wireless debugging → Paired devices → this computer → **Forget** on the phone. Turning off Wireless debugging stops wireless access. Unplugging is the USB equivalent of disconnecting.

### Implementation order

**A. One command adapter per front end.** Keep the native Swift and Qt process owners. Share text fixtures and expected state transitions across tests. No new Android app, Rust capture service, network scanner or pairing protocol is necessary.

- Swift code is under [Sources/FeedbackRecorderApp](../Sources/FeedbackRecorderApp). Extend `DeviceDiscovery.swift`, where `discoverAndroidDevices` currently drops non-ready rows and `runQuickCommand` has null stdin and no timeout. Introduce an asynchronous Android command runner with a dedicated input pipe for pairing. Keep simulator discovery independent. Wire `MenuBarPopoverView.swift` and `MenuBarController.swift` to it.
- Qt code is under [cross-platform/desktop/src](../cross-platform/desktop/src). Extend `AndroidDevice`, `parseAdbDevices` and `AndroidDeviceScanner` in `androidrecorder.*`. Keep its five-second scan timeout. A failed or timed-out scan currently publishes an empty list, which also clears the chosen phone. Use a separate `QProcess` for each connection action, a controller-owned state model and a sheet launched from `qml/SourcePicker.qml`. Register new files in the desktop CMake targets. Distinguish scan failure from an empty list.
- Resolve one absolute adb path for discovery, pair, connect, preflight, scrcpy and logcat. Qt's `findAdb` prefers the executable beside scrcpy and sets [scrcpy's ADB override](https://github.com/Genymobile/scrcpy/blob/master/FAQ.md). Set it on Swift's child too. Rust doctor looks up adb separately and starts with the app folder and `PATH`, so Setup can report a different adb from the one Qt uses. Make them agree. If the bundled neighbor lacks pairing, allow selecting an installed, compatible Platform Tools path for **all** actions, then rescan. Show the actual client and server versions. Check support for `pair`, `mdns` and the existing scrcpy flags. Older USB-only setups should continue to work.
- Use absolute executables and argument arrays. Drain both pipes asynchronously with bounded buffers. Keep one connection operation in flight and ignore stale generations after close, cancel, refresh or tool changes. Suggested limits are 5 seconds for discovery, 20 seconds for pair/connect and 10 seconds for post-pair polling. Stop only the owned client on timeout. Never reset the shared adb server. Keep scans on open, Refresh and bounded connection transitions.

**B. Keep discovery, trust and readiness separate.** Use the [ADB command reference](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/docs/user/adb.1.md) and [wireless service definitions](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/docs/dev/adb_wifi.md).

| Action | Command and result handling |
| --- | --- |
| Discover | `adb mdns check`, then `adb mdns services` while the sheet is open. Parse service instance, type and endpoint, tolerating trailing dots, extra fields, CRLF and banners. Offer `_adb-tls-pairing._tcp` only for Pair and `_adb-tls-connect._tcp` only for Connect. Ignore legacy `_adb._tcp`. Keep manual entry available even when discovery fails. Treat advertisements as suggestions requiring user selection. |
| Pair | Run `adb pair <endpoint>`. Write the six ASCII digits, including leading zeroes, followed by a newline to stdin and close the pipe. [ADB reads a line when the code argument is omitted](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/client/commandline.cpp#1802). Use a Swift secure field and a masked Qt input with prediction disabled. Clear the field and transient buffers on submit, cancellation, close and error. |
| Confirm | Classify the sanitized pair reply, including explicit failure text even on exit zero. On success show “Paired. Looking for your phone.” Refresh `adb devices -l` for a matching ready transport. If ambiguous ask the person to choose. An unrelated existing device must never satisfy this transition. |
| Connect | Run `adb connect <endpoint>` only on explicit selection or submission. Accept an already-connected result, then require the matching row in state `device`. Retry with the current address after a port or network change. Offer re-pairing after trust is revoked. |
| Disconnect | Run `adb disconnect <specific-target>` for the selected network transport. Use its exact supported network serial or a uniquely matched current connection endpoint. If mapping is uncertain, ask for the endpoint. Requery and say if it reappears. Never issue an empty disconnect, disconnect USB or reset all offline devices. |

Validate manual host and port separately. Support IPv4 and bracketed IPv6 as accepted by the installed adb. Require an explicit decimal port from 1 to 65535. Reject control characters, extra arguments, URLs and empty hosts. Do not enable legacy `adb tcpip 5555`. Probe capabilities at runtime. [Android 17 and Platform Tools 37 introduce newer discovery behavior](https://developer.android.com/studio/run/device). Include these versions and older service formats in fixtures. Use `adb server-status` where supported for diagnostics.

Never place the code in arguments, environment, settings, history, analytics, clipboard helpers, logcat fixtures from real users or error strings. Do not forward raw pair stdout/stderr, even on failure. Disable inherited `ADB_TRACE` for launched clients and avoid remote adb server overrides for pairing. The [ADB client](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/client/commandline.cpp#1811) forwards the code in its server request. A separately running traced adb server is outside ReelBrief's control. Warn against enabling tracing during pairing. Keep diagnostics to a typed reason and tool version.

**C. Bind recording to the choice.** Read the serial as everything before the state word (`device`, `offline`, `unauthorized` and so on), including any spaces. Keep it unchanged as one argument. Carry state, model, transport kind and optional `transport_id` separately. Classify emulator, USB metadata, known network endpoint and TLS service name. When metadata is absent, query the selected transport or show “Connection unknown” until confirmed. Do not parse a serial by splitting at a colon. Show separate rows for one phone on USB and Wi-Fi. Never merge by model or infer identity by trimming a service name. Use transport IDs to detect replacement within one server lifetime. Block ambiguous duplicate serials that scrcpy cannot address uniquely.

- Swift's `refreshSourcesLazily` clears missing selections and `currentCaptureSource` returns desktop. Qt's `rebuildSources` clears the ID, `effectiveSource` picks the first screen and `recorderForSelection` also maps null to desktop. Preserve a missing-phone selection with Refresh, Reconnect and an explicit screen choice. Key by source kind and serial independently of changes to the display name. Update both the UI and the actual start methods.
- Capture the selected identity before any mode or microphone prompt. Recheck after the prompt, immediately before launch, using a fresh listing and `adb -s <serial> get-state`. Reject missing, offline, unauthorized, replaced or ambiguous devices from panel, tray, shortcut and Qt socket. Block overlapping start attempts. Freeze the chosen serial and tools through Stop. Never switch transport mid-recording.
- Use `scrcpy -s <serial> --no-window --no-audio` with each recorder's existing output flags and `adb -s <serial> logcat -v epoch,usec -T 1` for that session. Preserve serial spelling for all fallback, pull and cleanup calls. See [scrcpy selection](https://github.com/Genymobile/scrcpy/blob/master/doc/connection.md) and [logcat timestamps](https://developer.android.com/tools/logcat). Keep addresses and serials out of saved source labels when the model is unknown.

**D. Preserve footage and measure alignment.**

- Qt's `AndroidRecorder` starts a paused host WAV, begins writing at `noteStart` on scrcpy output or MKV existence, then remuxes to MP4. Preserve `androidRecordingsDir` for MSIX, console interruption on Windows and SIGINT on Linux. Exercise `onScrcpyFinished` during Starting as well as Recording. Before `fail` removes temporaries, retain nonempty or uncertain outputs, including side files. If remux fails, the MKV, WAV and log are already kept, but only the MKV is named. Name all three. The disconnect warning already survives a successful brief or Video save. Keep it when a later step fails too, where another message currently replaces it.
- Swift's `MobileRecorder.swift` takes the epoch before launch, discards scrcpy output, starts audio immediately and checks only file existence on Stop. Add a startup deadline, a readiness signal, a process termination handler and one idempotent finish path shared by Stop, disconnect and startup failure. Drain scrcpy output, check mic startup, stop mic/logcat promptly and let scrcpy finalize MP4. Verify readable frames with AVFoundation before processing. Preserve uncertain files in a recovery folder and say where. Keep MP4 compatible with `MediaReader`. Test abrupt loss before considering an MKV dependency on Mac.
- Preserve Swift's USB-only fallback option when scrcpy is missing. Explain the short duration limit and temporary file on the phone. Today `screenrecord` is followed by a pull and unconditional remote removal. Check pull exit and readable local video first. On failure retain the remote path and offer retry on the same phone. Require scrcpy for the new Wi-Fi flow to avoid stranding remote recordings. An early logcat exit alone should warn about partial logs while the picture continues.
- [scrcpy timestamps frames on the device](https://github.com/Genymobile/scrcpy/blob/master/doc/recording.md). File creation and process output are estimates of first frame arrival. Measure startup lag separately from clock skew. Use one host monotonic origin for mic, flags and elapsed time plus its wall-clock epoch for logs. If needed, bracket several `adb -s <serial> shell date +%s.%N` samples with host times, discard malformed samples and take the shortest round trip. Estimate offset as device time minus host midpoint. Correct only Android log subtraction to `deviceEpoch - (hostStartEpoch + offset)`. Pass a dedicated offset into Swift `LogSlicer` and Rust `logs.rs` via the processing config and CLI. Keep the original start time for naming. If sampling fails, retain the current calculation and report uncertain sync. Avoid a fixed Wi-Fi delay.

### Device acceptance

1. Add shared fake adb/scrcpy transcripts. Test banners, serials with spaces, authorization refusal and recovery, offline/no permissions, missing tools, retries, wrong or expired code, leading zero, zero-exit failure, late response, cancellation, timeout, blocked mDNS, stale ports, IPv6 and disconnect of just one target. Assert stdin bytes with a synthetic secret and check argv, logs, errors and preferences for leaks.
2. Extend `desktop/tests/android_tests.cpp` and `ui_tests.cpp`. Replace both tests that expect the main screen after unplugging. Test two identical models, both transports, emulator, missing during a prompt, hotkey after loss, frozen selection, dropped logcat, failed remux and simultaneous Stop/disconnect. Put pure Swift parsing and selection logic in a testable target. The current `Package.swift` test target imports only FeedbackCore. Add matching Swift fixtures, process fakes and skew tests for both log slicers.
3. **Run six paired comparisons** across the three hosts, USB and Wi-Fi once per host before changes and again after changes. Include an installed MSIX, an installed Linux build and a launched Mac app. Use Qt's opt-in `REELBRIEF_LIVE_PHONE=<serial>` test for file checks, then produce real Brief + Video outputs. Include Android 11 and a current phone across the matrix.
4. Use a test app whose tap changes the screen to a numbered color and writes the same number to an epoch-stamped error log. Say the number and flag it near the beginning, middle and end of a two-minute take. Measure first changed frame presentation time, corrected log time, audio onset, word time and flag. Record offsets in milliseconds, startup delay, drift and missing events per run. Proposed gate is every marker in the right note's existing −8/+2 second window, correct before/after images, absolute frame/log error ≤500 ms and drift ≤250 ms over the take. Report human speech delay separately. Repeat outliers before choosing a correction.
5. Pull USB or disable Wi-Fi during startup and mid-take. Confirm no host screen, no orphan mic or logger, one completion, playable saved portion when recoverable, truthful recovery paths otherwise and a successful next recording. Repeat with reconnection, a changed port and a second phone still online.
