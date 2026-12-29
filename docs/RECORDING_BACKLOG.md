# Recording and device support backlog

2026-12-29 · Windows, macOS and Arch Linux · Source reviewed at `c67b7b7`

The Arch package 1.1.0 ships the notes editor, the Android phone picker and one-click speech setup (#11, #12).
The other issues are open for prioritization. Detailed plans:

- [Linux shortcuts, window capture and the recording pill](LINUX_CAPTURE_PLAN.md) (#13, #15, #16)
- [Video subtitles and Android over USB and Wi-Fi](ANDROID_AND_SUBTITLES_PLAN.md) (#14, #17)
- [Physical iPhone](IPHONE_CAPTURE_RESEARCH.md) (#18, #19, #20)

The notes further down are the first assessment, from before 1.1.0. Where they differ, the plans are newer.

| Decision | Current position | Proposed next step |
|---|---|---|
| Arch preview | Both are in the 1.1.0 package. A live phone recording on Arch is still to be tested | [#11 Verify and publish the editor and phone picker](https://github.com/vokativ/reelbrief/issues/11) |
| Arch speech | 1.1.0 installs Whisper and offers the speech file in Setup | [#12 Guide setup and verify readiness](https://github.com/vokativ/reelbrief/issues/12) |
| Linux shortcuts | The desktop controls activation | [#13 Assign and test both actions in Setup](https://github.com/vokativ/reelbrief/issues/13) |
| Video subtitles | Mac supports both kept-video modes | [#14 Add Video mode SRT on Windows and Linux](https://github.com/vokativ/reelbrief/issues/14) |
| Linux capture scope | A user-selected window is feasible on some desktops | [#15 Compare Wayland and X11](https://github.com/vokativ/reelbrief/issues/15) |
| Recording pill | Results depend on capture path and compositor | [#16 Test exclusion and fallback controls](https://github.com/vokativ/reelbrief/issues/16) |
| Android | USB recording exists in source on all three hosts | [#17 Add guided wireless pairing and verify both transports](https://github.com/vokativ/reelbrief/issues/17) |
| Physical iPhone by cable | The Mac picker currently supports iOS Simulator | [#18 Prototype Mac USB capture](https://github.com/vokativ/reelbrief/issues/18) |
| iPhone on Windows and Linux | Tools exist for video and logs, with different prerequisites | [#19 Test a real phone on both hosts](https://github.com/vokativ/reelbrief/issues/19) |
| iPhone on the local network | Mirroring and paired logging are separate connections | [#20 Compare wireless paths](https://github.com/vokativ/reelbrief/issues/20) |

## Arch preview and speech

**Which features can a viewer install?** The [1.0.0 package](https://github.com/vokativ/reelbrief/releases/tag/v1.0.0)
uses the [older desktop UI](https://github.com/vokativ/reelbrief/tree/v1.0.0/cross-platform/desktop/src/qml).
It can generate briefs and copy the prompt. Current source adds [Check Your Notes](../cross-platform/desktop/src/qml/ReviewWindow.qml),
the [source picker](../cross-platform/desktop/src/qml/SourcePicker.qml), Setup and Settings.
Use footage of the review or phone UI on Linux only with the build identified until the updated package is available.

For #11, build the Qt app and Rust CLI from one tested revision. The [Arch recipe](../cross-platform/packaging/linux/PKGBUILD)
names 1.1.0 but still carries the [1.0.0 archive checksum](https://github.com/vokativ/reelbrief/blob/76d1e88/cross-platform/packaging/linux/PKGBUILD).
Choose the release tag, recompute the checksum and verify the installed version. Test a fresh install and upgrade from
1.0.0 through the launcher. Edit a note, save, reopen and check the prompt. Then record an authorized Android phone
and confirm that screenshots, narration and logs all came from the intended session. Test missing tools and unplugging.

**Is Whisper already set up?** On the Omarchy development host, the current `reelbrief-cli doctor --json` returned
`ready: false` with only `whisper-cli` missing. The English voice model, optional silence detector, FFmpeg and
decoders passed. ADB and scrcpy were found. This is a dependency check, independent of live recording.
The missing executable affects spoken notes, voice flags and captions. Plain video can still be recorded.
Whisper is an optional Arch package dependency. Windows bundles its English engine and model, and macOS 26+
can use supported Apple speech languages locally.

For this specific result, the [Arch whisper-cpp package](https://archlinux.org/packages/extra/x86_64/whisper-cpp/files/)
provides the missing executable. The model can be reused. From the repository root, the repair and current source check are

```sh
sudo pacman -S --needed whisper-cpp
cargo run --locked --manifest-path cross-platform/Cargo.toml -p reelbrief-cli -- doctor --json
```

For #12, consider making `whisper-cpp` a standard dependency of the Arch desktop package. Keep the model a
separate, explicit download. Use [doctor](../cross-platform/crates/reelbrief-core/src/deps.rs) in Setup to show the
specific missing piece, verify a staged download before replacing a file, then recheck. Test a cold install, a
valid existing model, interrupted download, damaged model and offline Video mode. Finish with a spoken test brief.

## Linux shortcuts

**Why manual setup?** Wayland desktops mediate global shortcuts. A successful request can register actions while
leaving their keys unassigned. On the tested Hyprland setup, both actions registered, the preferred keys were
ignored, and a configured binding delivered the activation. The [current Setup window](../cross-platform/desktop/src/qml/SetupWindow.qml)
only explains how to bind two commands. The [T5 experiment](../spikes/linux-recorder/README.md) demonstrates a better flow.

1. Identify the installed app as `com.reelbrief.app`. If explicit host registration is needed, register once on the
   same D-Bus connection before any other portal call, including theme reads. Recreate the session on a portal restart.
   [Registry API](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.host.portal.Registry.html)
2. Offer **Set up shortcuts**. Create a session, list prior bindings, then bind the two actions once per session.
   Suggest Ctrl+Shift+9 for Record/Stop and Ctrl+Shift+8 for Flag. Show the desktop's reported keys and listen for
   changes. Use `ConfigureShortcuts` on version 2 when the user wants to change them.
   [GlobalShortcuts API](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.GlobalShortcuts.html)
3. Where actions have no keys, show compositor-specific help. On Omarchy, offer copyable bindings using the
   actual registered action IDs from T5. With no portal, offer the existing `reelbrief-desktop --toggle` and
   `reelbrief-desktop --flag` commands for desktop keyboard settings. Let users skip, retry or reconfigure.
4. In a test mode, ask the user to focus another app and press both shortcuts. Confirm each action without
   recording. Handle conflicts, cancellation, duplicate triggers and restart. Keep the buttons usable.
   On native X11, evaluate direct key grabs only if needed. Another client can own a combination.
   [XGrabKey](https://www.x.org/archive/X11R7.5/doc/man/man3/XGrabKey.3.html)

## Subtitles for kept videos

**Why do captions differ?** The [Mac controller](../Sources/FeedbackRecorderApp/MenuBarController.swift)
uses live words or a transcription fallback for Video. On Windows and Linux, Brief + Video already runs
the [Rust processor](../cross-platform/crates/reelbrief-core/src/lib.rs). Plain Video takes a separate
[save path](../cross-platform/desktop/src/controller.cpp) that ends after saving the movie.

For #14, save the MP4 first. When the subtitle setting and microphone were enabled, run a background
subtitle-only job using the same language, microphone selection, transcription and [SRT writer](../cross-platform/crates/reelbrief-core/src/subtitles.rs).
Bind the job to the finished recording, including separate phone narration if applicable. Publish a matching
`.srt` atomically when there are words. Keep existing files safe on retries and report failures separately.
The job should create no brief or screenshots. Check timing during playback, silence, system audio alone,
missing tools, write failure, cancellation and starting a second recording. Recheck Brief + Video on both hosts.

## Linux capture scope and the recording pill

**Can we do both Wayland and X11?** Start with **One window** and one shared UI. Each backend must be able to
restrict capture to the selected window. Following every window, popup and dialog of an app is a larger feature.
App ownership, child surfaces and grouping differ by desktop. Defer that decision until #15 has evidence.

| Path | What to try | Why it needs testing |
|---|---|---|
| Wayland | Check `AvailableSourceTypes` for `WINDOW` (2), request one window only, and validate the returned stream type where available. | [ReelBrief](../cross-platform/desktop/src/recorder.cpp) delegates the picker and session restore to gpu-screen-recorder. Its generic portal switch alone gives the UI no proof of window-only capture. Compare a direct portal/PipeWire session if necessary. [ScreenCast API](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.ScreenCast.html) |
| Native X11 | Pick a fixed window ID. Test the installed recorder's window target and compare FFmpeg `x11grab` with `window_id`. | Targeting is simpler. Resize, minimization, occlusion and separate menus can change or end the recording. Following focus can expose an unrelated app. [FFmpeg X11 capture](https://ffmpeg.org/ffmpeg-devices.html#x11grab) |

Test Hyprland, Plasma and GNOME on Wayland, an XWayland app, and a native X11 desktop. Check unrelated windows
and notifications in actual frames. Keep screen and window restore tokens separate. On cancellation, loss of the
target or unverifiable scope, stop or ask again. Never widen to the desktop silently. Label system sound independently
because narrowing video does not isolate audio.

**Will the pill disappear cleanly?** The [Hyprland T4 results](../spikes/linux-recorder/README.md) show a
black rectangle with `no_screen_share` through the portal. Direct KMS monitor capture still showed the pill.
Neither result restores the pixels behind it. The standard ScreenCast interface offers source selection without
a portable per-surface exclusion switch.

For #16, compare KWin's [screencast exclusion](https://kde.org/announcements/changelogs/plasma/6/6.5.5-6.5.90/)
on regular and layer-shell windows. Test GNOME and X11 separately. Prefer a verified clean exclusion, a single
target window or controls on a known uncaptured display. Otherwise offer **Hide controls while recording** only
with a reachable Stop action and a Flag path. Verify shortcuts first or keep accessible controls available.
Test a moving pattern behind the pill at multiple scales, including the first and last frames and brief screenshots.
Record each outcome as clean, masked or visible.

## Phones and synchronized logs

**Android over USB and Wi-Fi.** Both the [Qt recorder](../cross-platform/desktop/src/androidrecorder.cpp)
and [Swift discovery](../Sources/FeedbackRecorderApp/DeviceDiscovery.swift) use ADB serials. An already paired
wireless phone may appear today. The [Windows test](WINDOWS_HANDOFF.md) covered USB. Wireless capture still
needs a real-device test on each host.

For #17, keep the USB authorization path. Offer Android 11+ wireless debugging on the same network. Pair using
the displayed pairing address and one-time code. Discover the connection or ask for its address if discovery
fails. The connection port can differ from the pairing port. Show the transport, handle duplicate devices and
pass the same serial to scrcpy and logcat. On connection loss, preserve the clip and ask before changing sources.
[Android wireless debugging](https://developer.android.com/tools/adb) · [scrcpy selection](https://github.com/Genymobile/scrcpy/blob/master/doc/connection.md)

**Does a physical iPhone require a Mac?** A Mac is the best first USB prototype. Windows and Linux have
credible tools for both logs and video. The setup cost and supported iOS versions need separate measurements.
These are candidate paths for testing. ReelBrief currently records the iOS Simulator on Mac.

| Host and connection | Prototype | Decision before shipping |
|---|---|---|
| Mac USB · #18 | Use a trusted phone and verify its screen in QuickTime. Test CoreMediaIO screen-device discovery with AVFoundation, host mic and the existing mobile recorder. | Distinguish the screen from a camera. Check permissions, developer tools, rotation, lock, unplug and recovery. Measure frame rate and latency. [Apple recording guide](https://support.apple.com/guide/quicktime-player/record-a-movie-qtp356b55534/mac) · [CoreMediaIO](https://developer.apple.com/documentation/coremediaio/cmiosystemobject-properties) |
| Windows and Linux USB · #19 | Pin a pymobiledevice3 release. Test its live stream and device-side MP4 export independently. The upstream guide lists iOS 27+, Developer Mode and a mounted developer image for live mirroring. Its silent MP4 path calls for an Xcode 27.3+ developer image and transfers the file at Stop. | Verify actual tool availability, drivers, older iOS versions, interruption recovery and distribution constraints. A disconnect can leave device recording active. Compare setup effort with the Mac path. [Upstream capture guide](https://github.com/doronz88/pymobiledevice3/blob/master/docs/guides/screen-mirroring.md) |
| Local network · #20 | Probe wireless CoreMediaIO discovery on Mac. Compare user-initiated AirPlay to Mac and a local receiver such as UxPlay on Linux and Windows. Separately test paired Wi-Fi logging. | Verify a recordable isolated stream, approved sender, first-time cable needs, dropped connections, latency and log identity. If receiver capture is unreliable, decide whether a companion app merits the extra setup. [AirPlay](https://support.apple.com/en-us/102661) · [UxPlay](https://github.com/FDH2/UxPlay) · [Network device commands](https://github.com/doronz88/pymobiledevice3/blob/master/docs/guides/cli-recipes.md) |

**Can we record epochs?** Android provides Unix time via `adb logcat -v epoch,usec`. For iPhone, test
`pymobiledevice3 syslog live` with structured output and compare `idevicesyslog`. These tools run on all
three hosts. A timestamp on a relayed record can describe when it was sent. A raw Mach timestamp needs
conversion to a common clock before it can be compared with Unix seconds.
[Android logcat](https://developer.android.com/tools/logcat) · [iOS log fields](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/cli/syslog.py) · [Relay timing](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/services/os_trace.py) · [libimobiledevice](https://github.com/libimobiledevice/libimobiledevice)

1. Normalize iPhone records into the existing simulator format. Map message, level and subsystem to
   `eventMessage`, `messageType` and `subsystem`. Emit `timestamp` as ISO 8601 with fractional seconds and an
   explicit offset for [Swift](../Sources/FeedbackCore/LogSlicer.swift) and [Rust](../cross-platform/crates/reelbrief-core/src/logs.rs).
   Confirm the source time zone and event semantics before converting.
2. Estimate device minus host clock offset with repeated timed samples where possible. Align video to the
   first frame and measure mic start separately. For device event epochs, compute
   `seconds into clip = device event epoch − clock offset − first frame host epoch`. For delayed MP4 export,
   use a visible calibration event to validate the recording start. File arrival is too late.
3. Trigger visible changes with matching log IDs near the start and end of a test clip. Measure error and drift
   over USB and Wi-Fi, including jitter and reconnects. If alignment or device identity is uncertain, keep
   video and narration and omit misleading per-note logs. Record the tested host, OS, tool version and error.
