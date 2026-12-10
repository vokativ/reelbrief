# ReelBrief desktop shell (Qt Quick)

The Linux and Windows front end of ReelBrief: tray icon, the recording pill, the panel, a single-instance
control socket. C++ and QML, built with CMake into one binary, `reelbrief-desktop`. It looks like the Mac app on
purpose (same tokens as `Sources/FeedbackRecorderApp/Theme.swift`, see `docs/DESIGN_LESSONS.md` §4).

The Rust brief engine (`../crates`) stays separate: after a recording the app runs its `reelbrief-cli` as a worker
process (see "After Stop"); nothing in here links it. Recording is real on both systems: Linux through
gpu-screen-recorder, Windows through a native recorder (Desktop Duplication, WASAPI, Media Foundation), and an Android
phone on either (scrcpy + adb); see "Recording and sound". The app also has the Setup, Settings, Check Your Notes and
"which mode?" windows, the Mac's sound cues and "Brief Ready" notifications, and on Windows global hotkeys and opt-in
click logging.

| | |
|---|---|
| ![pill](docs/shots/pill-flagged.png) | ![panel](docs/shots/panel-idle-light.png) |
| pill: 12:34, 3 flags, key caps lit by a hotkey flag | panel, idle, light |

More in `docs/shots/` (`pill-recording.png` = 00:42 with no flags, `panel-{idle,recording}-{light,dark}.png`).
The panel has two switches under the mode cards, **Microphone** and **Computer sound** (both on by default).
These are rendered offscreen by `reelbrief-desktop --screenshot docs/shots` (see below).

## Build, run, test

Needs Qt 6.4 or newer (developed on 6.12; the Windows target is 6.8.3): Core, Gui, Widgets, Qml, Quick, QuickShapes
and Multimedia (the phone's microphone, `QAudioSource`) at run time, and CMake 3.21. Optional: `QtDBus` (Linux only: light/dark, UI font and reduced motion from the xdg
Settings portal) and LayerShellQt (Wayland layer surfaces for the pill and panel). Without LayerShellQt both are
plain frameless always-on-top windows. On Arch: `qt6-base qt6-declarative qt6-wayland qt6-multimedia qt6-multimedia-ffmpeg layer-shell-qt`.
Recording on Linux needs the programs `gpu-screen-recorder` and `ffmpeg` at run time (nothing is linked; the
tests never need them). On Windows the recorder is built in and needs only `ffmpeg`, which the MSIX carries (from a
build folder: next to the exe, in a `tools` folder there, or on `PATH`). Phone mode needs `adb` and `scrcpy` on both.

```sh
bin/build                    # configure + build into build/   (JOBS=2 bin/build on a shared machine)
bin/test                     # build, then every ctest test offscreen   (bin/test -V, bin/test -R ui)
./build/reelbrief-desktop    # tray only; a second launch opens the panel of the running one
```

Never run the app from a script without backgrounding it and killing it after (`--quit`).

### Commands

Each command is one line to the running instance and one line back. The client side creates only a
`QCoreApplication`, so these work without a display and return in a few ms.

| Command | Reply (stdout) | Exit code |
|---|---|---|
| `reelbrief-desktop` / `--panel` | `ok` (panel opens/closes). Without a running instance a plain launch becomes the instance | 0 |
| `--toggle` | `ok recording` (started at once) / `ok starting` (capture is being set up; the pill and the clock begin at the first frame) / `ok asking` (the setting "Ask before recording" is on: the question is open, its answer starts the recording) / `ok stopped` / `error: <plain sentence>` when this computer cannot record or the last recording is still being saved | 0 / 1 |
| `--flag` | `ok flags=N` (lights the key caps like the hotkey does) / `error: not recording` / `error: flags are not used in Video mode` | 0 / 1 |
| `--status` | `ok idle` / `ok starting` / `ok recording MM:SS flags=N` (`H:MM:SS` after an hour) / `ok saving` (finishing the file after Stop) / `ok processing` (the notes are being made) | 0 |
| `--last` | `ok <path>`: the `FEEDBACK.md` of the last brief, the `.mp4` in the videos folder after a Video recording, or the recording itself when no brief could be made (this run only) / `error: no recording yet` | 0 / 1 |
| `--copy` | `ok` (the AI prompt of the last finished brief to the clipboard; the sample prompt until there is one) | 0 |
| `--quit` | `ok`. While the notes are being made this stops the notes tool (see "After Stop") and the recording stays | 0 |
| `--screenshot DIR` | prints the written PNG paths, one per line; no instance needed | 0 / 1 |
| `--mic-probe [FILE]` | one line of JSON with what Windows says about this app's microphone access (see "Microphone access"); no instance needed. FILE: also written there (a program started inside the MSIX package has no console) | 0 |
| `--mic-status` / `--mic-request` | debugging: `ok <state> rungs=<n>,<n> settings=<n> told=<n>`; `--mic-request` also asks like a click on Allow microphone (see "Microphone access") | 0 |
| `--help`, `--version` | usage / `reelbrief-desktop 1.1.0`, no display needed | 0 |

Exit code 2 and `reelbrief-desktop is not running` on stderr when a command finds no instance.

Socket: `$XDG_RUNTIME_DIR/reelbrief.sock` when that folder belongs to you and isn't writable by others; otherwise
`~/.cache/reelbrief/run/reelbrief.sock` (created 0700). On Windows the named pipe `reelbrief`.
`REELBRIEF_SOCKET` replaces it (tests, a second instance): a bare name goes into that private folder; a path's folder must
belong to you and not be group- or other-writable. That folder is resolved once (links and `..` followed by the system, not
by text) and checked as resolved; the same resolved path is bound and connected to. On Linux/macOS a client also checks that
the program on the other end of the socket runs as you before sending anything. One instance per socket (`flock` on `<socket>.lock`).

### stderr contract

On the first show of the pill the app prints exactly one line to stderr, `pill-surface: layer-shell` or
`pill-surface: window` (frameless always-on-top fallback), once per process. Nothing else is printed in normal
use: scripts can wait for the line, tests assert that stderr is exactly that line. `REELBRIEF_DEBUG=1` adds the
Hyprland rule replies.

### Environment hooks

| Variable | Effect |
|---|---|
| `REELBRIEF_NO_HIDE=1` | leave the pill visible to screen capture: no Hyprland `no_screen_share` rule (grim honours it too and would capture a black box), no Windows capture exclusion. The pill then also shows in recordings. Ignored by the installed (MSIX/Store) Windows app, which always hides the pill |
| `REELBRIEF_FORCE_SCHEME=light\|dark` | pin light/dark instead of the portal value |
| `REELBRIEF_REDUCED_MOTION=0\|1` | pin reduced motion (no pulsing dot, no key bounce) |
| `REELBRIEF_LAYER_SHELL=0\|1` | force layer-shell off/on on Wayland (try the frameless fallback) |
| `REELBRIEF_SOCKET=name` | control socket name (in the private folder) or path (folder must be private) |
| `REELBRIEF_CONFIG_DIR=dir` | read/write the settings file in `dir` instead of the user's config directory (tests, screenshots) |
| `REELBRIEF_GSR_CAPTURE=monitor` | Linux: capture the focused monitor (`hyprctl`, else the first one gpu-screen-recorder lists) instead of the portal, for unattended runs: no share picker |
| `REELBRIEF_FAKE_RECORDER=1\|unavailable` | tests: no capture at all (starts and stops at once, writes nothing) / behave like a computer that cannot record |
| `REELBRIEF_FAKE_MICROPHONE=...` | tests (with `REELBRIEF_FAKE_RECORDER`): what "Windows" answers about the microphone, read at every use: empty = allowed; `user`/`app` = off for ReelBrief; `system`/`all` = off for all apps; `none` = no microphone; `prompt` = not asked yet and no question can be asked; `prompt:allow` / `prompt:deny` = the first request is answered by a person; `prompt:allow2` = the first request does nothing, the second is answered (allow); `prompt:hang` = a request that never ends; `flip:<ms>:<state>` = allowed, then `<state>` after `<ms>` |
| `QT_LOGGING_RULES=reelbrief.mic.debug=true` | logs every question to Windows about the microphone and its answer (stderr) |
| `REELBRIEF_CLI=file` | the `reelbrief-cli` to run after Stop instead of the one next to the app / on `PATH` (tests use a fake) |
| `REELBRIEF_VERIFY_HOLD=file` | tests: park the receipt check after the CLI exited, until the file is gone |
| `REELBRIEF_LIVE_CAPTURE=1` | Windows `winrecorder` test: also record the real screen (needs a desktop session and ffmpeg) |
| `OMARCHY_LOOK_SCREENSHOT=file.png` | render the panel to that file and exit (what `omarchy agent look app -- ./build/reelbrief-desktop` uses) |

### Recording and sound

Two settings, **Microphone** and **Computer sound**, both on by default, shown as switches in the panel and locked
(with the lock note) from Record until Stop, like the mode. They are stored with `QSettings` (org `ReelBrief`, app
`ReelBrief`, ini format: `~/.config/ReelBrief/ReelBrief.ini` on Linux) as `captureMic` and `captureSystemAudio`,
the same names as the Mac app. Every other setting (the `Prefs` singleton, `src/prefs.*`: the Mac app's keys and defaults, written at once) is in the same file; `REELBRIEF_CONFIG_DIR` moves it.

The two sources are recorded as **separate audio tracks, never mixed**, microphone first. The file contract, shared
with macOS and Windows:

* audio streams carry the title `Microphone` / `Computer sound`; the microphone is the first audio track when present
  and the default one. In the `.mp4` the text is in the stream `handler_name` (the MP4 muxer drops `title`), in
  Matroska in `title`; readers look at `title`, then `handler_name`;
* notes, transcript and subtitles use only the Microphone track; computer sound is never transcribed. A reader picks
  the audio stream titled `Microphone` (case-insensitive), else the only audio stream, else the first;
* with the Microphone switch off there is no Microphone track and no transcript.

Linux (`src/gsrrecorder.*`): `gpu-screen-recorder -w portal -restore-portal-session yes -portal-session-token-filepath
<data>/gsr_restore_token -f 30 -k h264 -fm cfr -q medium -ac aac -write-first-frame-ts yes [-a default_input]
[-a default_output] -o <data>/recordings/reelbrief-<time>.mkv`. The screen share picker shows the first time only; the
token is reused. `<file>.ts` (first frame, wall clock) tells the app that capture really began: that is when the pill
shows and the clock starts (`--status` says `ok starting` until then). Stop sends SIGINT, then `ffmpeg -map 0 -c copy`
remuxes to `.mp4` with the track titles and deletes the `.mkv` (it is kept if the remux fails). A missing or broken
first-frame file does not throw a capture away: the encoder writes video without it, so a non-empty `.mkv` that `ffprobe`
shows a video stream in (or cannot judge) is kept and finished without a start time; a start or retry that died after
filming keeps its `.mkv` and the notice says where. A file is deleted only when `ffprobe` ran, exited 0 and listed its
streams without a video one (or the file is empty): a failing, crashing, hanging or unreadable probe never deletes
anything, on stop, on a failed start and before a retry.
A recording's name (`<data>/recordings/reelbrief-<time>[-N].reserved` claim, taken exclusively and checked again once held)
stays claimed after the result is handed on, until the app has finished with the recording (the notes are made, or it
gave up): a second instance never gets that name meanwhile, and the app only removes its own file. An
`org.freedesktop.ScreenSaver` inhibit is held while recording. Quitting while recording finishes the file first.
Without gpu-screen-recorder or ffmpeg, Record answers `Recording needs gpu-screen-recorder on this computer for now.`
(tray notification, panel note and the `--toggle` reply); nothing fake is recorded. KMS capture
(`REELBRIEF_GSR_CAPTURE=monitor`) is black when the app's parent has `no_new_privs` (sandboxes); the portal path is not.
While the display is asleep (DPMS off) gpu-screen-recorder lists no monitors: `--list-monitors` prints nothing and `-w <monitor>` fails with `display not found`, so `REELBRIEF_GSR_CAPTURE=monitor` retries three times and gives up. Wake the display first (checked on gpu-screen-recorder 6.2.0, Hyprland: with it awake the monitor capture, both audio tracks and the flag timing all worked).
Windows (`src/winrecorder.*`, `src/winmedia.*`): nothing to install and no permission for the screen. The chosen
monitor (`RecordingOptions::screen`, the GDI name such as `\\.\DISPLAY1`; the primary one when empty) is read with
Desktop Duplication at 30 fps, the pointer drawn in, a turned monitor stood upright, and encoded to H.264 by Media
Foundation into `<data>/recordings/reelbrief-<time>.video.mp4`. The microphone and the computer's sound (WASAPI
loopback) go to `.mic.wav` and `.sound.wav`, each lined up with the first video frame and padded with silence to the
video's length. At Stop one ffmpeg run copies the video and encodes both sounds to AAC as the titled tracks (microphone
first) into `.partial.mp4`, renamed to `.mp4` only after it worked; the intermediates are removed only then, and when
the mux fails they stay and the message says where. The wall-clock time of the first frame is the start time. Sleep
and display-off are blocked while recording. "Only this app" (`RecordingOptions::onlyAppPath`) shows only that
program's visible windows; everything else is black, and an app with no visible window gives a black picture, not a
stop. No microphone, or microphone access off in Windows, is dealt with before the recording starts (see "Microphone
access"). Quitting while recording keeps the intermediates without muxing. The pill is excluded from capture (see
"Platform notes").

Sources: the panel's source picker lists every screen and every Android phone `adb devices -l` shows (phones that are
not ready show why, e.g. USB debugging not allowed yet). On Windows "Only this app" is chosen in the panel or in
Settings from the apps that have a visible window (`AppWindows`, `src/appwindows.*`).

Android phone, Windows and Linux (`src/androidrecorder.*`, `src/micrecorder.*`): scrcpy records the phone's screen
(no window, no phone sound) into `reelbrief-phone-<time>.mkv`, `adb logcat -v epoch,usec` writes `.logcat.txt` from the
same moment, and this computer's microphone goes to `.mic.wav`; ffmpeg copies the `.mkv` into a video-only `.mp4`.
Only the Microphone switch applies. The brief runs with `--audio <wav> --logs <logcat> --log-format android
--start-epoch <first frame> --source-label "Android · <model>"`, so the app's log lines land next to each note. A phone
unplugged while recording ends the recording with the video so far and a notice. `adb` and `scrcpy` are the user's own
installs: looked for next to the app, in `tools`, on `PATH`, in the usual places (on Windows also winget's package
folder); the `adb` beside `scrcpy` wins, so the two never fight over the adb server. Click logging is not used with a phone.

Global hotkeys (Windows, `src/hotkeys.*`): `RegisterHotKey` on a message-only window. **Ctrl+Shift+9** starts and
stops; **Ctrl+Shift+8** flags and is registered only while recording. When another app owns a key the app still works
and `App.hotkeyProblem` says so in plain words (Setup and the panel show it). Linux has no grab: Setup tells people to
bind `reelbrief-desktop --toggle` / `--flag`.

Click logging (Windows, off by default: Settings → Advanced → "Add my clicks as steps", `src/inputlog.*`): a low-level
mouse hook and `SetWinEventHook(EVENT_SYSTEM_FOREGROUND)` log clicks (video pixels, app, window title) and app
switches, no permission needed. "Name the buttons I click" adds the clicked control's UI Automation name, e.g.
`"Save" button`. Never logged: keystrokes (there is no keyboard hook), what a text field holds (only "text field"),
anything in a password field, clicks on ReelBrief itself or outside the recorded monitor. The events are added to
`events.json` with `videoWidth`/`videoHeight` and `accessibilityLabels`. Linux: not planned.

### Microphone access (Windows)

Windows decides per app whether it may hear the microphone, asks once per app identity (a package's family name), and
never again. The app therefore asks Windows instead of reading the registry (which Windows ignores when it is changed
by hand): `MicrophoneGate` (`src/setupcheck.*`) holds one `AppCapability` for `microphone` (Windows Runtime through
WRL), reads `CheckAccess()` fresh at every click and every Record, and listens to `AccessChanged`. The registry
consent store is only the fallback when Windows Runtime fails; a packaged app with no decision there is "not asked
yet", never "allowed".

What the panel does, by what Windows says (`App.microphoneState`):

| State | Microphone chip | Click on the chip | Record in the panel | Shortcut, `--toggle`, tray |
|---|---|---|---|---|
| `allowed` | accent | turns the microphone off | starts | starts |
| `prompt` (not asked yet) | orange | asks Windows (below) | asks, then starts only on a yes | does not start, shows the panel with the sentence and "Allow microphone"; `error: <sentence>` |
| `asking` | orange | ignored | disabled: "WAITING FOR WINDOWS…" | same `error` |
| `denied` (off in Settings, by a person's "no", or by policy) | orange | opens Windows Settings and watches | does not start: the panel offers "Open Settings" and "Record without microphone" | same as `prompt` |
| `nodevice` | orange | says so | does not start: "Record without microphone" | same |

Asking (only from a click on the UI thread, never blocking; Windows asks once, so the ladder detects a request that did
nothing): 1. `AppCapability.RequestAccessAsync`; when that comes back in under 400 ms without an answer, 2.
`MediaCapture.InitializeAsync` for audio (documented to bring up the consent prompt); when that does nothing either,
3. Windows Settings (`ms-settings:privacy-microphone`) is opened and watched every second for up to two minutes. A
person's answer ends the ladder, whatever it was. "Waiting" is escapable (Cancel; also after three minutes). Nothing
starts by itself when access arrives later: the panel says "Microphone is ready." The shortcut and the socket never
ask: there is no window to show the question in.

Windows turning the microphone off during a recording (`AccessChanged`, with a 2 s poll under it) does not stop it:
the panel says it, a tray message too, and the result carries "Windows turned the microphone off at MM:SS; the rest
has no voice." The microphone chip's "Record without microphone" switches the microphone off (the switch stays off).

Looking at it: `reelbrief-desktop --mic-probe` prints one JSON line with every oracle: `appCapability` (`CheckAccess`),
`deviceAccessInformation`, the consent store's values, the package family name, and what opening the default
microphone returns (`wasapi`). `--mic-status` and `--mic-request` talk to the running instance (`told` counts the
times Windows said by itself that the setting changed). A package with a name of its own has a decision record of its
own: `packaging\windows\build-msix.ps1 -IdentitySuffix Probe1 -Install` builds and installs a throwaway
`NemanjaG.ReelBriefProbe1`, beside the real one.

### After Stop: notes and videos

The mode chosen at Record (the three cards in the panel; remembered as the setting `mode`: 0 Brief, 1 Brief + Video,
2 Video) decides what Stop makes. While the notes are being made the state is `processing` (`--status`:
`ok processing`, the panel says `Creating your notes & screenshots…`); a new recording has to wait.

| Mode | What happens after a recording that finished cleanly |
|---|---|
| Brief | `reelbrief-cli <recording> --project <save folder> --start-epoch <first frame, Unix seconds> --events <events.json> --receipt <receipt.json> --job <id>` plus the settings `--language`, `--sensitivity`, `--no-subtitles`, and for a phone `--audio --logs --log-format --source-label`; the recording is deleted once the CLI exited with 0 **and** its receipt checks out (below) |
| Brief + Video | the same plus `--keep-video --keep-copy` (the CLI copies the recording into `<save folder>/feedback/<session>/` and never moves or deletes it); the original is deleted once the receipt's `video` is a regular file inside that session folder, not the recording itself, with exactly the recording's bytes |
| Video | no CLI: the recording moves to `<videos folder>/ReelBrief_<yyyy-MM-dd_HH-mm-ss>.mp4` |

* `events.json` (next to the recording, removed after a successful brief) holds the flags the app recorded, in the
  schema `RecordingEventLog` reads: `{"version":1,"events":[{"timeSec":12.5,"kind":"flag","flagSource":"hotkey|button"}]}`,
  times counted from the first video frame.
* Folders are settings in the same ini: `saveFolder` (default `~/Documents/ReelBrief`) and `videosFolder` (default
  `~/Videos/ReelBrief`), the XDG directories of the user on Linux. They are changed in Setup and Settings; the panel's
  project picker switches the notes folder and remembers the last eight (`Prefs::recentProjects`).
* `reelbrief-cli` is looked for next to the app binary, then on `PATH`; `REELBRIEF_CLI=<file>` is the only candidate when set.
* **The job.** Every run gets a fresh id of its own (`--job <UUID without braces>`, 1 to 64 of `A-Za-z0-9-`). The CLI writes
  it, with no newline, to `<session>/.reelbrief-job` right after it claims the session folder, and puts it in the receipt
  (`"job"`, receipt version 2). The app knows which folder is this run's from that, not from what the receipt says alone.
* **The receipt.** The CLI's only answer is a JSON file at the `--receipt` path, written last and only on full success:
  `{"version":2,"job","input","session","report","video" (a path or null),"prompt"}`, absolute paths. The app gives it a
  fresh path in a new private folder (`<temp>/ReelBrief-XXXXXX`, mode 0700 on Unix) that is removed with the job; what the
  CLI prints is not read. Exit code 0 alone proves nothing. The app believes the run when the receipt is version 2, its
  `job` is this run's id, its `input` is this recording (same canonical path), its `session` is a folder directly under `<save folder>/feedback/` that
  is no link and not `latest`, did not exist before the job and was written after it started, holds this run's id in
  `.reelbrief-job` (a regular file, exactly those bytes: a right recording paired with another run's fresh session is
  refused, and both runs' files stay), its `report` is
  `<session>/FEEDBACK.md`, a regular, non-empty, readable file, and (Brief + Video) its `video` is a regular file inside
  the session that is neither the recording nor a link or hard link to it and holds the same bytes (compared in chunks
  on a worker thread, so the app stays responsive). Paths are read with forward slashes on every platform.
* Nothing is deleted unless all of that holds. If the CLI is missing, fails, exits 0 without a good receipt, or is
  stopped, the recording and its `events.json` stay (the CLI never moves or deletes the recording), the app goes back to
  idle and says where the video is (tray notification, the panel note, and `--last`; if the file is no longer there
  the notice says that instead). If only the kept video cannot be confirmed, the notes are offered as usual and the
  recording stays. After a failed remux (the `.mkv`
  is kept) no brief is made at all: without track titles nobody can tell which audio track is the microphone.
* **Stopping the notes.** The CLI runs in its own process group (Unix). Quit while the notes are being made, or the tray
  entry "Stop Making Notes", sends SIGTERM to the group, SIGKILL after 3 seconds, keeps the recording and its events,
  goes back to idle and says where the video is; the app then leaves if it was asked to. Stopping covers the whole
  handoff, also the moment after the CLI exited while the receipt and the kept video are checked: the check stops at
  its next chunk, and the recording is deleted only if nobody stopped it by then (decided on the UI thread, right
  before the delete), so Quit never waits on the comparison. On Windows the CLI is killed at
  once. A Quit while recording saves the recording first and then makes the notes as before; a second Quit stops them.
* **AI prompt.** The receipt's `prompt` is kept for the last finished brief (also in the ini: `lastPrompt`, with
  `lastPromptReport`; used after a restart while that report still exists) and is what the panel, the tray and `--copy`
  put on the clipboard. Before any brief exists they copy the sample prompt.
* **After the brief.** "Brief Ready" (tray notification worded like the Mac's, with the note, flag and picture counts)
  and its sound; the Check Your Notes window opens for the new session unless the setting "Check notes after each
  recording" is off. Saving there runs `reelbrief-cli review <session> --notes edits.json` and replaces the prompt
  that is copied. The window can be opened again for the last brief from the panel or the tray.
* `--last` prints the `FEEDBACK.md` of the last brief, the `.mp4` in the videos folder after a Video recording, or the
  recording itself when the brief could not be made.

### Tests (ctest, all offscreen with the software scene graph)

| ctest name | Binary | What it checks |
|---|---|---|
| `ui` | `test_ui` | The real QML windows load with the real `Theme`, `App` and `Desktop` singletons in light/dark, idle/recording, and **any Qt/QML warning fails the test**. Theme tokens equal the Mac ones. **No jumping:** the pill's window, capsule, timer box, key caps, FLAG key, badge and Stop key keep their exact geometry (and the Stop key its exact pixels) for every elapsed text from `00:00` to `99:59:59` and every flag count from 0 to 999, with key caps lit and while the key bounces; same for the panel in idle/recording and every mode. Hotkey flags light the key caps, clicks do not. The sound switches default to on, are remembered, flip by click and are locked (setting and panel) while recording; a computer that cannot record says so plainly. |
| `control` | `test_control` | Starts the real binary, round-trips `--toggle`, `--flag`, `--status`, `--panel`, `--copy`, `--quit`, error replies and exit codes, stale-socket cleanup, and that stderr is exactly `pill-surface: window` (offscreen has no layer-shell). |
| `brief` | `test_brief` | The brief runner's pure parts: the `reelbrief-cli` arguments (`--project`, `--start-epoch`, `--events`, `--receipt`, `--keep-video --keep-copy`), the `events.json` schema, the Mac video file name, every way a receipt can fail (no file, not JSON, wrong version (also the old version 1), another job's id or session, a missing or inexact `.reelbrief-job`, empty `FEEDBACK.md`, another recording, an old or `latest` session, a kept video that is empty, short, differs in one byte, lies outside the session, or is a link to the recording), stopping the CLI with its children, where the CLI is looked for. `control` and `ui` also drive a fake CLI (the test binary itself, `tests/fake_cli.h`): Brief deletes the recording only after the CLI exited with 0, a failing or missing CLI keeps it, Brief + Video keeps a verified copy with the notes before the recording goes, Video moves it into the videos folder, `--status` says `ok processing` meanwhile; an exit 0 with no receipt, a bad one, an empty report, another recording's receipt, an old session's or the `latest` report, or a kept video that is the recording itself, empty, outside the session or the same length with other bytes keeps the recording; stopping the notes after the copy was made leaves the recording intact and says where it is; Quit stops a hung CLI and its child; the recording name stays claimed while the notes are made; the copied prompt is the generated one; a socket path through `link/..` is checked where it really leads. |
| `screenshot` | `test_screenshot` | `--screenshot` writes the six PNGs, same pill size with and without flags, orange key caps only in the flagged one, **byte-identical output on a second run**. |
| `recorder` | `test_recorder` | The recorder's pure parts: the gpu-screen-recorder command line for all four switch combinations and for monitor mode, the ffmpeg remux arguments (track titles, handler names, default track), the first-frame file, monitor picking, the claim on a recording name (checked again once held, kept until released), and, against a stand-in gpu-screen-recorder and the real ffmpeg, that picture without a time file is kept while a capture that `ffprobe` itself says has no video is deleted, and that a stand-in `ffprobe` that fails, crashes, hangs or says something unreadable never deletes a capture (on stop, on a failed start and on the monitor retry). |
| `android` | `test_android` | Phone mode's pure parts: parsing `adb devices -l` (phones that are not ready keep their state; daemon lines, CRLF, nothing connected), the scrcpy, logcat and remux command lines, scrcpy's complaints in plain words, the phone's video size from ffprobe, the adb beside scrcpy, WAV headers. |
| `review` | `test_review` | The Check Your Notes model (reading the Mac's `session.json`, edits, only what changed goes into `edits.json`, suggestions, a save that is not believed without a receipt, pictures only from inside the session), the setup check (`doctor --json`, also with noise around it and other versions), and that the Setup, Settings and Review windows load without QML warnings in light and dark. |
| `inputlog` | `test_inputlog` | Click logging's pure parts: screen to video pixels (monitor left of the primary, scaling, clamping), the label rules (a password field never described, a text field only as its kind, names collapsed and cut at 60), the `events.json` entries and their order; on Windows also start/stop of the real hooks. |
| `winrecorder` (Windows only) | `test_winrecorder` | The Windows recorder's pure parts: mux arguments for every switch combination, clock conversions, lining sound up with the first frame (late start padded, gaps placed exactly), WAV headers, colour conversion, "Only this app" regions and black rectangles, rotation, scaling and letterboxing, a screen that is gone. With `REELBRIEF_LIVE_CAPTURE=1` it also records the real screen and checks the files with ffprobe. |
| `qmllint` | `qmllint` | Zero qmllint warnings on the QML module. |

Qt's own `all_qmllint` target only prints warnings; the `qmllint` test fails on them.

### Looking at it

* `reelbrief-desktop --screenshot DIR` renders offscreen (it sets `QT_QPA_PLATFORM=offscreen`, the software scene graph and a 2x
  scale itself, before the app starts) and writes `pill-recording.png`, `pill-flagged.png`, `panel-idle-light.png`,
  `panel-idle-dark.png`, `panel-recording-light.png`, `panel-recording-dark.png`, composited on a flat grey so the
  transparent windows are visible. Only the embedded fonts are used (the body text falls back to JetBrains Mono
  there; the real app uses the desktop's UI font), so the files are the same on every machine.
* `tools/live-shots.sh [dir]` (Hyprland only) runs the real app with layer-shell, drives it through the socket and
  crops only the app's own layers from `hyprctl layers` with grim. It uses the fake recorder, its own settings folder
  and socket, and an empty workspace (put back afterwards), and refuses while a display is asleep. The pictures in
  the top-level README (`docs/screenshots/linux/`) come from it.

## Layout

```text
CMakeLists.txt         static library reelbrief-ui (C++ + QML module "ReelBrief" + fonts + sounds), the app, the tests
src/main.cpp           command line, single instance, screenshot mode
src/controller.*       App singleton: recording state, flags, mode, sources, sound switches, windows, control commands, after-Stop flow
src/prefs.*            Prefs singleton: the Mac app's settings, project recents; the one settings file
src/recorder.*         Recorder interface, the pure command-line builders, the fake recorder (tests)
src/briefrunner.*      after Stop: reelbrief-cli arguments, events.json, video file name, finding the CLI, the process that runs it
src/gsrrecorder.*      Linux backend: gpu-screen-recorder + ffmpeg remux + ScreenSaver inhibit
src/winrecorder.*      Windows backend: capture session, ffmpeg mux, intermediates (Windows only)
src/winmedia.*         Windows capture: Desktop Duplication, Media Foundation H.264, WASAPI, audio timeline (Windows only)
src/androidrecorder.*  phone mode (Windows and Linux): device scan, scrcpy + logcat + microphone, remux
src/micrecorder.*      the host microphone to a WAV (QAudioSource)
src/hotkeys.*          global hotkeys (Windows only; no-ops elsewhere)
src/inputlog.*         click and app-switch logging with UI Automation names (Windows only; no-ops elsewhere)
src/appwindows.*       the apps with visible windows, for "Only this app" (Windows only)
src/tools.*            where ffmpeg, ffprobe, adb and scrcpy are looked for
src/setupcheck.*       the Setup window's checks: `reelbrief-cli doctor --json`, microphone
src/reviewmodel.*      the Check Your Notes model: session.json, edits, suggestions, save through `reelbrief-cli review`
src/sounds.*           the Mac's sound cues (assets/sounds/*.wav)
src/platform.*         Desktop singleton: light/dark, reduced motion, UI font, layer-shell/fallback placement, capture hiding
src/control.*          the one-line socket protocol (QLocalServer: Unix socket or Windows named pipe)
src/tray.*             QSystemTrayIcon (needs QApplication, so it is outside the library)
src/screenshot.*       offscreen rendering for --screenshot and the look hook
src/qml/Theme.qml      singleton with the Mac tokens: meaning colours, graphite, fonts, tracking
src/qml/*.qml          PillWindow, PanelWindow (SourcePicker, ProjectPicker), SetupWindow, SettingsWindow, ReviewWindow, RecordingPromptWindow, TimerReadout (fixed-width digits), Keycap, ModeCard, SoundSwitch, ...
assets/fonts/          Barlow Condensed + JetBrains Mono (OFL texts next to them), compiled into the binary
assets/sounds/         the Mac app's sound cues as .wav, compiled in as :/sounds/<name>.wav
tests/                 ui, control, screenshot, recorder, brief, android, review, inputlog, winrecorder tests, fake_cli.h, run_qmllint.cmake
```

Design rules that the code keeps: display numbers are Barlow Condensed ExtraBold in per-digit cells as wide as the
widest digit; labels are JetBrains Mono semibold, uppercase, 0.9 px tracking; colour only for meaning (`rec`,
`flag`, `ready`, `voice`, `screen`); the pill and the RECORD key are always graphite. The pill never changes size:
the timer has a fixed box (past one hour the glyphs shrink to fit it), the flag count is a badge over the FLAG
key's corner, the key caps and FLAG share exactly one width.

## Platform notes

* **Layer-shell (Linux, optional at configure time).** Properties go on `LayerShellQt::Window::get(window)` before the
  first `show()`. Pill: OVERLAY, scope `reelbrief-pill`, anchored bottom, exclusive zone -1, no keyboard focus.
  Panel: TOP, anchored top+right, exclusive zone 0 (the compositor places it clear of the bar), on-demand keyboard
  focus; losing focus or Esc closes it.
* **Hidden from capture.** Hyprland: a runtime layer rule `reelbrief-pill` with `no_screen_share` added at start and
  removed on exit (also on SIGINT/SIGTERM). Windows: `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)` on the pill,
  so Desktop Duplication leaves it out. Elsewhere there is nothing to do and the recorder has to exclude the window itself.
* **No layer-shell** (GNOME, X11, Windows): frameless `Qt::Tool` window with `WindowStaysOnTopHint |
  WindowDoesNotAcceptFocus`, bottom-centre of `availableGeometry()`; the panel is a frameless window top-right.
  GNOME ignores always-on-top for Wayland clients; that is a platform limit.
* **Light/dark, UI font, reduced motion:** the xdg Settings portal on Linux (live), `QStyleHints::colorScheme()`
  everywhere else. Qt does not know any of these without a platform theme plugin, which Omarchy does not set.
* **Tray:** `QSystemTrayIcon` (StatusNotifierItem on Linux, Shell_NotifyIcon on Windows). The icon is painted at
  run time. Skipped on the offscreen platform.
* **Clipboard:** Qt owns the selection, so the copied prompt disappears when the app quits unless a clipboard
  manager keeps it.
* **Windows:** QtDBus, hyprctl and the signal pipe are compiled out; the socket is a named pipe; the GUI-subsystem
  exe attaches to the parent console so `--toggle` can print. `gsrrecorder.*` is not compiled; `winrecorder.*`,
  `winmedia.*`, `hotkeys.*`, `inputlog.*` and `appwindows.*` are. Built and tested on Windows 11 with MSVC 2022 and
  Qt 6.8.3; the MSIX also installs `reelbrief-cli` as an app execution alias (one alias per app in the Store). On Windows Qt's
  `QScreen::name()` is the monitor's friendly name, so the controller asks the monitor for its GDI device name
  (`\\.\DISPLAY1`) before passing the screen to the recorder.

## Measurements

Numbers from the Qt Quick prototype this shell grew out of (binary size, start-up, RSS, CPU, dependency chain, AT-SPI) are in
[`docs/LINUX_WINDOWS_FEASIBILITY.md`](../../docs/LINUX_WINDOWS_FEASIBILITY.md) §4. In short: tiny binary with the fonts
embedded, tray visible in tens of milliseconds, ~37 MB idle with no window and ~100 MB once a Qt Quick window exists
(`QT_QUICK_BACKEND=software` roughly halves it for these small surfaces). They have not been re-measured for this
version.

## CI

`.github/workflows/desktop.yml` runs on pushes and pull requests that touch `cross-platform/desktop/**` (and on demand):

| Job | Where | What |
|---|---|---|
| `linux` | `archlinux:latest` container, current Qt 6 + LayerShellQt + Qt Multimedia | `bin/test` (build + every ctest test except `winrecorder`, offscreen), then `--screenshot`; PNGs uploaded as `screenshots-linux` |
| `linux-qt64` | Ubuntu 24.04, Qt 6.4.2 from apt (with `qt6-multimedia-dev`) | `bin/test`; guards the Ubuntu 24.04 / Linux Mint 22 floor |
| `windows` | `windows-latest`, MSVC + Qt 6.8 with the `qtmultimedia` module (install-qt-action), Ninja | build, every ctest test offscreen (including `winrecorder`; its live capture only runs on request), `--screenshot` (`screenshots-windows`), then `tools/stage-windows.ps1` (`windeployqt --qmldir`, Visual C++ runtime, licence texts) into a staging folder that is smoke-tested without the Qt environment and uploaded as `reelbrief-desktop-windows-x64`. `packaging/windows/fetch-tools.ps1` then fetches the bundled FFmpeg, whisper.cpp and models, and `packaging/windows/build-msix.ps1 -DesktopStage -ToolsDir` packs everything into the MSIX (release tags and manual runs of `cross-platform.yml`) |

Both Linux jobs set `XDG_RUNTIME_DIR` (Qt warns on stderr without it, and the `control` test requires a clean stderr).
