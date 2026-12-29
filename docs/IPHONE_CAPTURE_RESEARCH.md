# Physical iPhone capture research

Evidence reviewed 2026-12-29. This is a test plan for [#18](https://github.com/vokativ/reelbrief/issues/18), [#19](https://github.com/vokativ/reelbrief/issues/19) and [#20](https://github.com/vokativ/reelbrief/issues/20). No phone, Mac, Xcode or Windows bench runs were performed. All combinations below are **unverified**. The estimates are relative research difficulty. They imply no delivery date or release commitment.

**Start with a cable on Mac.** Establish a QuickTime reference, check the installed Xcode recorder, then compare direct CoreMediaIO capture on a Mac without Xcode. Test logs independently. A correctly timed video with optional host narration and flags is useful even if no trustworthy logs exist. Run the Windows/Linux study independently. Only pursue LAN capture if it keeps the selected phone isolated and survives the timing and disconnect tests.

| Question | First evidence worth collecting | Difficulty and decision |
| --- | --- | --- |
| #18 Mac USB video | A playable physical-device MP4 from Xcode, then a direct AVFoundation clip | Low effort to probe the CLI, medium to high to qualify capture, rotation and Stop. Prefer a reliable built-in route with the fewest user prerequisites. |
| #18 Mac diagnostics | One identifiable test event in Console and a scoped archive, then a live programmatic source if available | Medium for post-processing, high for reliable live event time. Make logs optional. |
| #19 Windows and Linux USB | Same phone, separate live stream, file transfer and log results on each host | High. Resolve drivers, image availability, timing and redistribution before proposing integration. |
| #20 LAN | Repeat the successful tests with the cable physically removed, then try an isolated receiver | High. A phone companion is a separate, very high effort project. Defer if isolation, consent or recovery fails. |

The [earlier mobile plan](MOBILE_DEVICE_MODE_PLAN.md) is a set of hypotheses for physical hardware. Do not assume 60 fps, zero latency, a stable identifier shared by capture and logs, or a clock offset derived from the first packet.

## #18 — macOS over USB

### What Apple documents

- [QuickTime Player](https://support.apple.com/guide/quicktime-player/record-a-movie-qtp356b55534/mac) can save the picture on a connected device as a movie. This establishes a manual reference. It gives no guarantee about third-party access, formats, frame rate or timing.
- [Device Hub interaction](https://developer.apple.com/documentation/xcode/interacting-with-your-app-in-device-hub) includes **View Screen** for physical devices. Opening it can change the behavior of apps using the phone camera or microphone. Calls can end the session. Apple's [capture guide](https://developer.apple.com/documentation/xcode/capturing-screenshots-and-videos-from-devices) explicitly covers physical screenshots. A recent-activity note mentions physical video, but the recording procedure is under simulated devices. Test the actual controls and CLI separately.
- [Apple's command-line reference](https://developer.apple.com/documentation/xcode/xcode-command-line-tool-reference) requires full Xcode selected as the developer directory for `devicectl` and `simctl`. Finding `xcrun` alone is insufficient. [Xcode 27.3 (27C47)](https://developer.apple.com/news/releases/release-20261214h) [requires macOS 26.6 or later](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_3-release-notes). Its iOS 17+ debugging range does not establish recorder support. ReelBrief's [deployment target](../Package.swift) is macOS 15.
- [CoreMediaIO](https://developer.apple.com/documentation/coremediaio/cmiosystemobject-properties) exposes wired and wireless screen-capture discovery properties. Apple also documents [AVFoundation discovery](https://developer.apple.com/documentation/avfoundation/avcapturedevice/discoverysession) and [capture sessions](https://developer.apple.com/documentation/avfoundation/setting-up-a-capture-session). Whether an iPhone screen appears and delivers usable frames through those APIs is an experiment.

### Bench sequence

1. **Separate prerequisites.** Use a macOS 15 host with no Xcode first, then a current compatible Mac with Xcode 27.3. Include an earlier compatible Xcode build for comparison. Use iOS 27.x and a pre-27 phone such as iOS 26.x, ideally with different connectors. Record exact builds, model, cable/hub and whether Wi-Fi is off. Disable wireless fallback during cable tests. Start with an unlocked test phone, data cable and user-approved trust. Test before Xcode pairing and before enabling [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device). Repeat after each setup change. Track trust, developer pairing, Developer Mode, mounted developer disk image (DDI), privileges and privacy prompts **per operation**. Use a preinstalled fixture so deploying it does not silently prepare the phone.
2. **Get the control movie.** In QuickTime choose File → New Movie Recording and select the iPhone screen in the source menu. Confirm the changing test pattern, choose the Mac mic separately, rotate twice, stop, save and reopen. Check for a physical screen versus a Continuity Camera lens feed. Quit QuickTime between runs to release the device. In Device Hub record whether View Screen, screenshot and Record each work, including the resulting files and whether the phone remains usable by touch.
3. **Check the public CLI before building anything.** Use [Apple's documented help and JSON workflow](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line) in an empty private test directory. Save versioned JSON and exit status locally. Identify a connected physical iPhone by identifier, transport and state. Exclude simulators, offline pairings and duplicate names. The last two help commands are capability probes and may fail.

   ```sh
   sw_vers
   xcode-select -p
   xcodebuild -version
   xcrun --find devicectl
   xcrun devicectl help device
   xcrun devicectl list devices --json-output devices.json
   xcrun devicectl device info details --device "$ID" --json-output details.json
   xcrun devicectl help device capture
   xcrun devicectl help device capture screen-record
   ```

   Set `ID` from the selected physical device before requesting details. A [third-party report of the Xcode CLI](https://github.com/rPlayAI/rPlayHub/blob/main/doc/COREDEVICE-SCREEN-STREAMING.md) describes `screen-record` and a device that could take screenshots yet rejected recording. Only if installed help confirms the syntax, try `xcrun devicectl device capture screen-record --device "$ID" --destination "$PWD/probe.mp4" --duration 10`. Record advertised capability, DDI version, exact rejection or output, codec, sound tracks, first playable frame and whether bytes arrive during capture or only after Stop. Then test an open-ended recording with the documented stop mechanism, cancellation and immediate restart. A fixed-duration success alone cannot power ReelBrief's Stop button. Never substitute `simctl io … recordVideo`, screenshot polling, private frameworks or scripted UI clicks.
4. **Test the public API separately in a later isolated probe.** Inspect the installed SDK headers and availability. Compare enumeration before and after enabling `kCMIOHardwarePropertyAllowScreenCaptureDevices` on `kCMIOObjectSystemObject`. Check presence, writability, return status and hot-plug notifications. Inspect external devices and both muxed and video media, formats, ports, transport and opaque IDs. Require a positive screen classification and a user-confirmed changing preview. Reject ambiguous devices, built-in cameras and Continuity Camera. Compare two identically named phones, swap ports, unplug one and reconnect. Never infer a hardware UDID from an AVFoundation unique ID.
5. **Measure real capture.** Try `AVCaptureDeviceInput` → `AVCaptureSession` → `AVCaptureMovieFileOutput`. Verify which tracks can be excluded, container and transform. If frame timing or rotation is opaque, compare video sample buffers with presentation timestamps (PTS) and a timestamp-preserving writer. Check finalization callbacks and partial files. Test [media authorization](https://developer.apple.com/documentation/avfoundation/requesting-authorization-to-capture-and-save-media) on a signed build under a fresh standard account. [Info.plist](../Resources/Info.plist) declares mic and screen usage. Check camera usage description and entitlements before attempting camera-class access. Record which prompts actually appear for direct video, window capture and narration. Denying mic must leave video available.
6. **Exercise the eventual ReelBrief handoff.** [DeviceDiscovery](../Sources/FeedbackRecorderApp/DeviceDiscovery.swift) currently offers Android and booted simulators. [MobileRecorder](../Sources/FeedbackRecorderApp/MobileRecorder.swift) tracks a child process, samples the start epoch before launch and records a separate 16 kHz mono WAV. Check native session lifecycle separately from process lifetime. Preserve its optional host mic and optional log URL. Confirm no phone audio or duplicate mic track. Check [flag anchors](../Sources/FeedbackRecorderApp/MenuBarController.swift), playable Video output, and a brief with a spoken note, manual flag, upright portrait and landscape screenshots, transcript and matching session metadata. Verify the saved output after cleanup.

**Gate for #18.** Prefer direct capture if it passes on the macOS 15 baseline without developer setup. If only the CLI passes, report the exact Xcode/iOS/DDI combinations as a developer option. If only QuickTime works, retain a manual recording reference and defer the integrated picker. Reject any route that can accidentally record a camera, another phone or an unrelated window.

### Mac logs in order of preference

1. In [Console](https://support.apple.com/en-ca/guide/console/cnsl1012/mac) select the phone, click Start and find the fixture's subsystem and sequence number. Compare Xcode's run console with the fixture started manually. This is the visibility control. A launch command's console output, crash report, or diagnostic bundle does not establish live unified logging for an already-running app.
2. Inspect `/usr/bin/log help collect`, `help show` and `help stream`, plus installed `devicectl` help. Check explicitly for a targetable physical-device stream. If present, test its field schema, privilege requirements and dropped records. Never attribute the Mac's default stream to the phone. [OSLogStore](https://developer.apple.com/documentation/oslog/oslogstore) can read a local store or archive. It establishes no remote subscription.
3. Try Apple's [post-session collection workflow](https://developer.apple.com/videos/play/wwdc2020/10168/) on the test phone. Confirm selectors against the installed [log manual](https://man.freebsd.org/cgi/man.cgi?manpath=macOS+27.0&query=log&sektion=1). For a short run, if supported, use `/usr/bin/log collect --device-udid "$UDID" --last 2m --output probe.logarchive` and `/usr/bin/log show --archive probe.logarchive --style ndjson --predicate 'subsystem == "org.example.captureprobe"'`. Use the verified hardware UDID, never the first paired device. Adjust the interval to cover longer runs and trim to consented session bounds. Measure collection delay, archive size, missing levels, redaction and non-admin access. Filtering on read leaves a broad archive on disk. Restrict this test to synthetic devices and delete it after comparison.
4. If Apple tools expose no suitable live stream, compare the two opt-in paired sources in #19 on Mac as well. Test logs both alone and during capture. Admit post-session excerpts only if collection scope, cleanup, device identity and event timing pass. Otherwise deliver the brief without logs and state the reason. Never request elevated privileges automatically.

## #19 — Windows and Linux over USB

Independent feasibility study. Use an isolated user installation of [pymobiledevice3 11.84.0](https://pypi.org/project/pymobiledevice3/11.84.0/) pinned as `pymobiledevice3==11.84.0`. Record Python, package hash, dependencies, driver/service and `idevicesyslog --version` or exact build commit. Start with a clean native desktop and ordinary account. Time setup and list each admin, reboot, trust and download step.

| Planned host | Planned phone | First setup test | Live video / exported MP4 / mic / logs | Observed versions, effort and decision |
| --- | --- | --- | --- | --- |
| Windows 11 x64 | iOS 27.x | Apple Mobile Device Service, USB driver | All untested | Pending |
| Windows 11 x64 | iOS 26.x | Same, older phone | All untested | Pending |
| Ubuntu 24.04 LTS x86-64 | iOS 27.x | Distro usbmuxd, USB permissions | All untested | Pending |
| Ubuntu 24.04 LTS x86-64 | iOS 26.x | Same, older phone | All untested | Pending |

1. Follow the pinned [platform notes](https://github.com/doronz88/pymobiledevice3/blob/v11.84.0/docs/installation.md). Compare the documented Windows iTunes service with a machine using only Apple Devices. On Linux check daemon state and user access. Confirm `pymobiledevice3 usbmux list`, user trust and explicit target selection. Start with logs before enabling development services. Then check Developer Mode, a legitimately available compatible DDI, mounting after reboot and the [iOS 17+ developer tunnel matrix](https://github.com/doronz88/pymobiledevice3/blob/v11.84.0/docs/guides/ios17-tunnels.md). The project describes unprivileged USB tunnels from 17.4. If testing 17.0–17.3, record the additional privileged daemon and Windows driver separately. Tunnel availability alone says nothing about screen support.
2. Compare the pinned [screen paths](https://github.com/doronz88/pymobiledevice3/blob/v11.84.0/docs/guides/screen-mirroring.md) on both phones. Check command help for explicit device selection. Use one isolated phone if targeting is unavailable, then fail the multi-phone gate.
   - **Live.** The guide requires iOS 27+, Developer Mode and a mounted DDI for mirroring. Use `developer core-device display serve-web` only as a loopback viewing control. Test `developer core-device display start-video-stream probe.rtp --duration 10` for RTP/HEVC timing, packet loss, keyframes and decoding. Verify a seekable host file can retain real timestamps through rotation. Raw packets or playback at an assumed fps do not pass.
   - **Export.** Try `developer core-device screen-capture record probe.mp4 --duration 10 --codec h264`, then manual Stop. The project describes silent phone-side encoding, transfer after Stop and an Xcode 27.3+ DDI. Verify actual iOS support separately from mirroring, especially pre-27. Measure free space on both ends, transfer time and recoverability. The guide warns recording can continue after disconnect. Check phone indicators and user-accessible stop/recovery before any interruption trial. Reject a route that leaves uncontrolled recording or requires killing a system service.
3. Compare `pymobiledevice3 syslog live --format json` with `idevicesyslog -u "$UDID" --style ndjson` when local help supports it. Select the same UDID explicitly in both. [Upstream idevicesyslog](https://github.com/libimobiledevice/libimobiledevice/blob/master/tools/idevicesyslog.c) has structured and legacy paths. Packaged versions may differ. Check malformed lines, multiline text, severity, identity, timestamps, interruptions and reconnect banners. Treat unresolvable dates or legacy text as diagnostic evidence only.
4. Repeat the shared protocol below, including unplug during capture and separately during file transfer. Compare ordinary use after reboot with initial provisioning. Inventory Python/runtime size, signed binaries, codec and driver availability, Windows Store constraints, Linux package versions and update burden. [pymobiledevice3 declares GPL-3.0-or-later](https://github.com/doronz88/pymobiledevice3/blob/v11.84.0/pyproject.toml). Review every tool, dependency and Apple image's distribution terms before considering bundling. Keep user-installed experiments separate from distribution decisions.

**Gate for #19.** Fill each row independently with measured versions, setup minutes and results. Choose video plus validated logs, video with optional narration only, or defer. If only logs work, record that finding separately. No screen claim from screenshots or successful pairing. No dependence on #18 passing.

## #20 — local network, no cable during recording

Run each row on the same current and older phones as the cable tests. Record first-time setup separately from routine reconnect. Start with a phone never paired to this host, then compare a previously USB-paired phone. Unplug before discovery and keep the cable out through Stop, log retrieval and export. Record exact host, iOS and receiver versions, network path, setup minutes and separate video, host mic, logs and recovery results. All rows are pending.

| Host and candidate | What to prove |
| --- | --- |
| Mac with Xcode | Pairing, physical recording, file delivery and log retrieval each work over Wi-Fi. |
| Mac with CoreMediaIO | A specific wireless screen input survives rotation and reconnect without a camera or cable. |
| Mac as AirPlay Receiver | An independently capturable phone surface exists and stays isolated. |
| Linux with UxPlay | A restricted receiver yields timed frames or an isolated window on the target desktop. |
| Windows with UxPlay | A native installation has working discovery, decoder, isolated capture and ordinary-user restart. |
| Windows and Linux with paired developer services | For each OS, prove which of live video, export and logs still works without USB, including initial provisioning. |

1. **Apple developer path.** [Xcode 27 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes) and [Device Hub pairing](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) describe Pair Nearby Device for iOS 27+. For earlier iOS, pair by cable first and try same-network Wi-Fi with IPv6 enabled. Record approval, Developer Mode and revocation. Repeat #18's CLI probe and log tests independently over LAN. Test View Screen alone and, if available, a user-selected isolated Device Hub window as a separate assisted workflow. Verify real taps still work. Record camera/mic conflicts on the phone separately from the host mic.
2. **Mac without a receiver.** Repeat discovery with the wired property alone, then with `kCMIOHardwarePropertyAllowWirelessScreenCaptureDevices` enabled. Log property status, source changes and actual sample delivery before and after pairing. Test a fresh session with Device Hub and QuickTime closed. Check that a wireless Continuity Camera never qualifies.
3. **User-initiated mirroring.** Enable [AirPlay Receiver](https://support.apple.com/en-mt/guide/mac-help/mchld7e543a0/mac) with restricted access and a password. Start Screen Mirroring from the unlocked phone. Inspect shareable content, try [ScreenCaptureKit's single-window filter](https://developer.apple.com/documentation/screencapturekit/sccontentfilter) and verify decoded pixels. Cover the receiver with a marked test window, change Spaces, resize, rotate, interrupt and close it. Reject black frames, controls obscuring the app, desktop pixels or a switch to another source. Never fall back to recording the entire desktop. [iPhone Mirroring](https://support.apple.com/en-ca/120421) keeps the phone locked, so it cannot validate a hands-on-phone session.
4. **Windows and Linux receivers.** Pin an exact [UxPlay](https://github.com/FDH2/UxPlay) release or commit per host. Inventory GStreamer plugins, decoder, discovery service, firewall rules and Windows MSYS2/MinGW requirements versus distro packages. Use an access-controlled receiver with a fresh PIN. Disable audio playback to avoid mic echo. Compare a timestamped media output if available with capture of only its window. Measure render delay and check saved PTS. Review GPL, plugin and codec distribution obligations and maintenance effort. A working player window alone fails the recording test.
5. **Paired services and logs.** Try #19's developer tunnel over Wi-Fi independently of the receiver. Inspect the pinned [network options](https://github.com/doronz88/pymobiledevice3/blob/v11.84.0/docs/guides/cli-recipes.md) for `syslog live --mobdev2` and check `idevicesyslog -n -u "$UDID"`. Verify Wi-Fi pairing requirements on each host. Do not infer iPhone cable-free setup from Apple TV instructions. Compare logs alone and alongside each video route. An AirPlay PIN authorizes a sender but does not bind its picture to a developer log service. Require a verified paired identifier mapping or a fresh challenge visible on the selected phone and in its scoped logs. With no reliable match in a normal session, leave logs off.
6. **Isolation and failure.** Use a private test LAN with WAN and cellular egress disabled after provisioning. Record any earlier sign-in, download or personalization dependency. Confirm media and logs still arrive, and distinguish same-LAN traffic from peer-to-peer paths. Repeat with multicast blocked, client isolation, denied local network permission, congested Wi-Fi, sleep, roaming, short and prolonged outages, revoked pairing and a second sender attempting to join. Measure dropout duration, stale frames, audio delay and partial clip recovery. Stop on source replacement, require fresh consent to resume, and verify the listener closes.

**Gate for #20.** Prefer a passing paired Apple path on Mac. Consider a receiver per host only if it isolates a single sender, works locally and meets timing and recovery limits. If these fail, separately scope an opt-in phone companion using Apple's [iOS 27+ ScreenCaptureKit sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios) and evaluate [ReplayKit](https://developer.apple.com/documentation/replaykit) for older systems. Budget for user-started sharing, background operation, authenticated local transfer, timestamps, signing, distribution and user-visible Stop. Such a companion cannot be assumed to read other apps' logs. Defer if that scope is unjustified.

## Shared measurement and decision protocol

### One reproducible run

1. Use a test app with a unique run ID and counter. Each trigger changes the screen to a numbered high-contrast pattern, emits the same public synthetic identifier and severity through unified logging, and produces a short audible cue for the host mic. Record actual display and audio delays with an independent reference recording of the physical phone and host preview. If mirroring redirects audio, use an external click captured by both reference and host. Speak the number and flag the moment separately. Human speech timing is not the clock reference.
2. For each route run three cold starts, a short 30-second clip and a ten-minute session. Trigger markers near 5 seconds, every minute, just before and after rotation, and five seconds before Stop. Include scrolling with a moving counter, static UI, foreground switches, a private/redacted message and a burst of events. Use two same-name phones with disjoint counters. Compare mic on/off, logging on/off and a denied permission.
3. Capture host monotonic and wall-clock pairs at Record and Stop, process launch, first valid frame, first audio sample or measured offset, flag times, last frames, finalization and transfer completion. Track source video PTS, frame arrival and presentation separately. Measure startup, glass-to-glass delay, unique frames per second during motion, frame gaps, orientation, audio offset, accumulated drift, file size and stop-to-playable time. Inspect decoded clips and extracted frames rather than relying on metadata.
4. Reject trust, lock mid-run, unplug, interrupt export, simulate low disk space, stop twice and start again. Check phone recording indicators, playable prefix and missing tail, orphan processes, open listeners, temporary data and wrong-source substitution. Explicitly mark partial output. Respect protected or blank content. No automatic resume onto a new source.

### Map events to the brief

Keep three timestamps distinct. **Event time** is when the phone logged the event. **Relay time** is when a service forwarded it. **Arrival time** is when the host received it. Buffering can move an entire burst together. The pinned [trace decoder](https://github.com/doronz88/pymobiledevice3/blob/v11.84.0/pymobiledevice3/services/os_trace.py) identifies its wall timestamp as relay time and keeps a separate Mach timestamp. Its [JSON formatter](https://github.com/doronz88/pymobiledevice3/blob/v11.84.0/pymobiledevice3/cli/syslog.py) emits a local date without a guaranteed UTC offset. Check the same semantics for each idevicesyslog build even if the field names match Apple's.

- Use the first retained video frame as zero. Map host mic samples and flags to that origin, accounting for trimming and the actual capture start. Compare the encoded timeline with the external reference, especially for video delivered after Stop.
- Establish phone clock units, boot identity, timebase and offset independently. For hardware ticks require a verified conversion and clock anchor. Use repeated paired clock readings bracketed by host monotonic times, or independently timed markers, to estimate offset and drift. Report round-trip uncertainty. Fit early and late calibration points and check **different** markers for residual error. Repeat with clock skew, a time-zone change, backlog and reconnect. A method requiring a fixture in every app cannot qualify arbitrary apps.
- For a valid mapping, compute session seconds as mapped host monotonic event time minus host monotonic video zero. Express the normalized timestamp as video-zero epoch plus session seconds. Supply that same epoch as `recordingStartEpoch` to both parsers. Keep raw clock fields and calibration uncertainty only in restricted test evidence. Never treat raw ticks as Unix time or use the first arriving line as zero.
- Compare [Swift LogSlicer](../Sources/FeedbackCore/LogSlicer.swift) and [Rust logs](../cross-platform/crates/reelbrief-core/src/logs.rs) with the same sanitized NDJSON. Map `message` to `eventMessage`, `level` to `messageType`, `label.subsystem` and `label.category` to flat fields, and a verified process path from `filename` to `processImagePath`. Preserve missing fields and redactions. Skip non-log activity. Prefer subsystem for matching because category fallback differs. For example, with video zero at 12:00:00 UTC, this synthetic event must land at +5.250 s.

  ```json
  {"timestamp":"2026-12-29 12:00:05.250000+0000","messageType":"Error","subsystem":"org.example.captureprobe","category":"marker","processImagePath":"/Test/Probe","eventMessage":"run A marker 01"}
  ```

- Check [SessionProcessor's actual anchor](../Sources/FeedbackCore/SessionProcessor.swift), including the first planned frame or note end. Test events exactly on and just outside the inclusive `[anchor − 8 s, anchor + 2 s]` window, a flag without speech and more than 25 candidates. Compare order, severity, noise handling and the 25-line cap. Inspect both Markdown and JSON for incorrect associations.

### Proposed go/no-go criteria

These are initial research thresholds for review, not measured performance.

| Capability | Pass condition | Failure response |
| --- | --- | --- |
| Video | All three starts and stops yield seekable clips. Correct phone, both orientations, readable motion, no unexplained freeze over 1 s during motion, no unrelated pixels. | Reject route on source leakage or uncontrolled recording. Otherwise document the failed combination and defer it. |
| Narration and flags | After correction, independent cue-to-frame error at most 250 ms and drift at most 100 ms over ten minutes. Flags select the expected UI state. | Keep raw measurements. Do not promise synchronized briefs. |
| Log excerpts | Verified phone, process and event clock. All held-out markers within 500 ms of the corresponding frame, no cross-phone lines, no unresolved clock jumps or silent gaps in the selected window. | Omit uncertain windows or all logs if identity or calibration fails. Keep video and optional narration. Missing evidence never means zero errors. |
| Recovery and privacy | Stop ends capture, restart works, partial files are identified, no unintended sender or retained broad archive. | Block the route until resolved. |

For every combination report the observed versions, transport, setup steps and minutes, privilege level, pairing and DDI state, prompt outcomes, clip metrics, marker residuals, interruptions, sanitized evidence and decision. Distinguish unsupported, failed and untested. Use only synthetic data, explicit opt-in and app-scoped excerpts. Remove temporary archives, pairing identifiers and unfiltered logs from shared evidence. Review [ReelBrief's privacy policy](../PRIVACY.md) and existing retention paths before any implementation or release, especially LAN use and logs saved with a kept video.

## Bench results (2026-12-30)

Tested on macOS 27.2.1 (Apple silicon), Xcode 27.3 (`27C47`), with a paired physical iPhone 14 (`iPhone14,7`, iOS 27.2.1) over USB and a Pixel 7 (Android API 37.2) over wireless ADB on the local network. No personal identifiers, UDIDs, serials, ECIDs, or LAN addresses are included here.

### Mac USB video (#18)

| Path | Setup & permissions | Start lag | Stop lag | Output (5 s probe) | Reliability notes |
| --- | --- | --- | --- | --- | --- |
| CoreMediaIO + `AVCaptureMovieFileOutput` | No Xcode, no Developer Mode; **requires Camera TCC** | `0.986 s` / `1.124 s` | `2.515 s` / `2.750 s` | `1170×2532` H.264 Main `.mov` (video-only), 262 / 121 frames | Pass 2 container reported `duration=0.100s` despite 121 frames (`3.69 MB`). Rejected. |
| CoreMediaIO + `AVCaptureVideoDataOutput` + `AVAssetWriter` | No Xcode, no Developer Mode; **requires Camera TCC** | `1.047 s` | **`0.050 s`** | `1170×2532` H.264 High `.mp4`, `4.23 s` / 169 frames (`~39.9 fps`), `6.08 Mbps`, `3.22 MB` | Exact `ptsSpan=4.215s`, exact frame-0 wall clock, clean restart. Exposes opaque `deviceUID`, not hardware UDID. **Selected.** |
| `xcrun devicectl device capture screenrecording` (open-ended SIGINT) | Requires full Xcode + Developer Mode; no Camera TCC | `0.743 s` / `0.216 s` | `0.273 s` (Pass 1) | `1170×2532` H.264 High `.mp4`, `5.05 s` / 206 frames (`~40.8 fps`), `14.1 Mbps`, `8.97 MB` | File is written only after Stop. Pass 2 hung ~10 min during cleanup and failed (`Mercury error 1001`, no file). Deferred. |

Note: the actual Xcode 27.3 subcommand is `devicectl device capture screenrecording` (not `screen-record`). Before Camera permission was granted, `AVCaptureMovieFileOutput` failed with `-11805 "Cannot Record"`. Because macOS groups iOS screen-capture muxed devices under Camera permission, ReelBrief explains this in plain English before triggering Apple's prompt and never accesses the Mac's webcam.

### Mac USB logs (#18)

| Method | Privileges | Result | Notes |
| --- | --- | --- | --- |
| `/usr/bin/log collect --device-udid` | Standard user (no `sudo`) | Blocked (`rc=77`: `"Must be root to collect logs from attached device"`) | Not usable from a standard desktop app. |
| `idevicesyslog` (`libimobiledevice 1.4.0`) | Unprivileged, zero prompts | `3,267` lines in `3.01 s` (`~1,089 lines/s`, `630 KB`) | Omits year and timezone (`MMM dd HH:mm:ss.SSSSSS`). Normalized into `iosNdjson` by `IOSSyslogNormalizer`; treated as strictly optional so video + voice work with nothing extra installed. |

Because CoreMediaIO exposes an opaque `deviceUID` rather than a hardware UDID, ReelBrief attaches `idevicesyslog` only when there is an unambiguous single connected iPhone (`1` CoreMediaIO iOS device and `1` `idevice_id -l` entry).

### Android wireless sanity check (#17)

- `scrcpy -s <ip>:<port> --no-window --no-audio --record` exited cleanly (`rc=0`, stop lag `0.340 s`), pushing `scrcpy-server` over Wi-Fi at `32.7 MB/s` (`0.021 s`) and saving a valid `1080×2400` H.264 `.mp4`.
- Simultaneous `adb logcat -v epoch,usec -T 1` captured `664` lines aligned to host time (`+0.107 s` start / `-0.098 s` end).
- On macOS 15+, LAN access requires Local Network privacy permission; `Info.plist` now declares `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_adb-tls-connect._tcp`, `_adb-tls-pairing._tcp`).

### Wireless iPhone check (#20, cable unplugged)

Tested on the same macOS 27.2.1 host / iPhone 14 (iOS 27.2.1) with the USB cable physically disconnected:

- **CoreMediaIO wireless** (`kCMIOHardwarePropertyAllowWirelessScreenCaptureDevices = 1`): returned `0` devices (both `muxed` and `video`).
- **`idevice_id -n` / `idevicesyslog -n`**: empty list / `0` lines (`"Waiting for device ... to become available"`).
- **`xcrun devicectl`**: connected over `localNetwork` TCP tunnel and advertised `screenrecording` + `viewdevicescreen`, confirming developer-paired Wi-Fi reachability — however, the 5 s capture probe failed immediately (`rc=1`, `com.apple.dt.CoreDeviceError 30002`: `"A screen recording is already in progress"`), left over from the earlier dropped USB `devicectl` Pass 2 session. This reinforces avoiding `devicectl` as the primary path until on-device orphaned-session recovery is reliable.

**Decision for physical iPhone on macOS:** **USB cable only.** Wireless iPhone capture is not supported based on these results; ReelBrief clearly states that a cable is required.

