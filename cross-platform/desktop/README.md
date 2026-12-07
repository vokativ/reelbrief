# ReelBrief desktop shell (Qt Quick)

The Linux and Windows front end of ReelBrief: tray icon, the recording pill, the panel, a single-instance
control socket. C++ and QML, built with CMake into one binary, `reelbrief-desktop`. It looks like the Mac app on
purpose (same tokens as `Sources/FeedbackRecorderApp/Theme.swift`, see `docs/DESIGN_LESSONS.md` §4).

The Rust brief engine (`../crates`) stays separate and will be called as a worker process; nothing in here
links it yet. Recording is real on Linux (gpu-screen-recorder, see "Recording and sound" below); on Windows the
panel and the switches exist but recording says `Recording isn't available on Windows yet.`

| | |
|---|---|
| ![pill](docs/shots/pill-flagged.png) | ![panel](docs/shots/panel-idle-light.png) |
| pill: 12:34, 3 flags, key caps lit by a hotkey flag | panel, idle, light |

More in `docs/shots/` (`pill-recording.png` = 00:42 with no flags, `panel-{idle,recording}-{light,dark}.png`).
The panel has two switches under the mode cards, **Microphone** and **Computer sound** (both on by default).
These are rendered offscreen by `reelbrief-desktop --screenshot docs/shots` (see below).

## Build, run, test

Needs Qt 6.4 or newer (developed on 6.12; the Windows target is 6.8): Core, Gui, Widgets, Qml, Quick, QuickShapes
at run time, and CMake 3.21. Optional: `QtDBus` (Linux only: light/dark, UI font and reduced motion from the xdg
Settings portal) and LayerShellQt (Wayland layer surfaces for the pill and panel). Without LayerShellQt both are
plain frameless always-on-top windows. On Arch: `qt6-base qt6-declarative qt6-wayland layer-shell-qt`.
Recording on Linux needs the programs `gpu-screen-recorder` and `ffmpeg` at run time (nothing is linked; the
tests never need them).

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
| `--toggle` | `ok recording` (started at once) / `ok starting` (capture is being set up; the pill and the clock begin at the first frame) / `ok stopped` / `error: <plain sentence>` when this computer cannot record or the last recording is still being saved | 0 / 1 |
| `--flag` | `ok flags=N` (lights the key caps like the hotkey does) / `error: not recording` | 0 / 1 |
| `--status` | `ok idle` / `ok starting` / `ok recording MM:SS flags=N` (`H:MM:SS` after an hour) / `ok saving` (finishing the file after Stop) | 0 |
| `--last` | `ok <path>` of the last finished recording (the .mp4; this run only) / `error: no recording yet` | 0 / 1 |
| `--copy` | `ok` (AI prompt to the clipboard) | 0 |
| `--quit` | `ok` | 0 |
| `--screenshot DIR` | prints the written PNG paths, one per line; no instance needed | 0 / 1 |
| `--help`, `--version` | usage / `reelbrief-desktop 0.1.0`, no display needed | 0 |

Exit code 2 and `reelbrief-desktop is not running` on stderr when a command finds no instance.

Socket: `$XDG_RUNTIME_DIR/reelbrief.sock` (temp dir when unset); on Windows the named pipe `reelbrief`.
`REELBRIEF_SOCKET` replaces the name (tests, a second instance).

### stderr contract

On the first show of the pill the app prints exactly one line to stderr, `pill-surface: layer-shell` or
`pill-surface: window` (frameless always-on-top fallback), once per process. Nothing else is printed in normal
use: scripts can wait for the line, tests assert that stderr is exactly that line. `REELBRIEF_DEBUG=1` adds the
Hyprland rule replies.

### Environment hooks

| Variable | Effect |
|---|---|
| `REELBRIEF_NO_HIDE=1` | do not add the Hyprland `no_screen_share` rule for the pill (grim honours it too and would capture a black box) |
| `REELBRIEF_FORCE_SCHEME=light\|dark` | pin light/dark instead of the portal value |
| `REELBRIEF_REDUCED_MOTION=0\|1` | pin reduced motion (no pulsing dot, no key bounce) |
| `REELBRIEF_LAYER_SHELL=0\|1` | force layer-shell off/on on Wayland (try the frameless fallback) |
| `REELBRIEF_SOCKET=name` | control socket path/name |
| `REELBRIEF_CONFIG_DIR=dir` | read/write the settings file in `dir` instead of the user's config directory (tests, screenshots) |
| `REELBRIEF_GSR_CAPTURE=monitor` | Linux: capture the focused monitor (`hyprctl`, else the first one gpu-screen-recorder lists) instead of the portal, for unattended runs: no share picker |
| `REELBRIEF_FAKE_RECORDER=1\|unavailable` | tests: no capture at all (starts and stops at once, writes nothing) / behave like a computer without gpu-screen-recorder |
| `OMARCHY_LOOK_SCREENSHOT=file.png` | render the panel to that file and exit (what `omarchy agent look app -- ./build/reelbrief-desktop` uses) |

### Recording and sound

Two settings, **Microphone** and **Computer sound**, both on by default, shown as switches in the panel and locked
(with the lock note) from Record until Stop, like the mode. They are stored with `QSettings` (org `ReelBrief`, app
`ReelBrief`, ini format: `~/.config/ReelBrief/ReelBrief.ini` on Linux) as `captureMic` and `captureSystemAudio`,
the same names as the Mac app.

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
remuxes to `.mp4` with the track titles and deletes the `.mkv` (it is kept if the remux fails). An
`org.freedesktop.ScreenSaver` inhibit is held while recording. Quitting while recording finishes the file first.
Without gpu-screen-recorder or ffmpeg, Record answers `Recording needs gpu-screen-recorder on this computer for now.`
(tray notification, panel note and the `--toggle` reply); nothing fake is recorded. KMS capture
(`REELBRIEF_GSR_CAPTURE=monitor`) is black when the app's parent has `no_new_privs` (sandboxes); the portal path is not.
Windows: no recorder yet, `Recording isn't available on Windows yet.`

### Tests (ctest, all offscreen with the software scene graph)

| ctest name | Binary | What it checks |
|---|---|---|
| `ui` | `test_ui` | The real QML windows load with the real `Theme`, `App` and `Desktop` singletons in light/dark, idle/recording, and **any Qt/QML warning fails the test**. Theme tokens equal the Mac ones. **No jumping:** the pill's window, capsule, timer box, key caps, FLAG key, badge and Stop key keep their exact geometry (and the Stop key its exact pixels) for every elapsed text from `00:00` to `99:59:59` and every flag count from 0 to 999, with key caps lit and while the key bounces; same for the panel in idle/recording and every mode. Hotkey flags light the key caps, clicks do not. The sound switches default to on, are remembered, flip by click and are locked (setting and panel) while recording; a computer that cannot record says so plainly. |
| `control` | `test_control` | Starts the real binary, round-trips `--toggle`, `--flag`, `--status`, `--panel`, `--copy`, `--quit`, error replies and exit codes, stale-socket cleanup, and that stderr is exactly `pill-surface: window` (offscreen has no layer-shell). |
| `screenshot` | `test_screenshot` | `--screenshot` writes the six PNGs, same pill size with and without flags, orange key caps only in the flagged one, **byte-identical output on a second run**. |
| `recorder` | `test_recorder` | The recorder's pure parts: the gpu-screen-recorder command line for all four switch combinations and for monitor mode, the ffmpeg remux arguments (track titles, handler names, default track), the first-frame file, monitor picking. No process is started. |
| `qmllint` | `qmllint` | Zero qmllint warnings on the QML module. |

Qt's own `all_qmllint` target only prints warnings; the `qmllint` test fails on them.

### Looking at it

* `reelbrief-desktop --screenshot DIR` renders offscreen (it sets `QT_QPA_PLATFORM=offscreen`, the software scene graph and a 2x
  scale itself, before the app starts) and writes `pill-recording.png`, `pill-flagged.png`, `panel-idle-light.png`,
  `panel-idle-dark.png`, `panel-recording-light.png`, `panel-recording-dark.png`, composited on a flat grey so the
  transparent windows are visible. Only the embedded fonts are used (the body text falls back to JetBrains Mono
  there; the real app uses the desktop's UI font), so the files are the same on every machine.
* `tools/live-shots.sh [dir]` (Hyprland only) runs the real app with layer-shell, drives it through the socket and
  crops only the app's own layers from `hyprctl layers` with grim.

## Layout

```text
CMakeLists.txt         static library reelbrief-ui (C++ + QML module "ReelBrief" + fonts), the app, the tests
src/main.cpp           command line, single instance, screenshot mode
src/controller.*       App singleton: recording state, flags, mode, sound switches, windows, control commands
src/recorder.*         Recorder interface, the pure command-line builders, the fake recorder (tests)
src/gsrrecorder.*      Linux backend: gpu-screen-recorder + ffmpeg remux + ScreenSaver inhibit
src/platform.*         Desktop singleton: light/dark, reduced motion, UI font, layer-shell/fallback placement, capture hiding
src/control.*          the one-line socket protocol (QLocalServer: Unix socket or Windows named pipe)
src/tray.*             QSystemTrayIcon (needs QApplication, so it is outside the library)
src/screenshot.*       offscreen rendering for --screenshot and the look hook
src/qml/Theme.qml      singleton with the Mac tokens: meaning colours, graphite, fonts, tracking
src/qml/*.qml          PillWindow, PanelWindow, TimerReadout (fixed-width digits), Keycap, ModeCard, SoundSwitch, ...
assets/fonts/          Barlow Condensed + JetBrains Mono (OFL texts next to them), compiled into the binary
tests/                 ui_tests.cpp, control_tests.cpp, screenshot_tests.cpp, recorder_tests.cpp, run_qmllint.cmake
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
  removed on exit (also on SIGINT/SIGTERM). Windows: `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)` on the pill
  (written, not yet run on Windows). Elsewhere there is nothing to do and the recorder has to exclude the window itself.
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
  exe attaches to the parent console so `--toggle` can print. `gsrrecorder.*` is not compiled (the recorder reports that recording is not available yet). Not built or run on Windows yet.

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
| `linux` | `archlinux:latest` container, current Qt 6 + LayerShellQt | `bin/test` (build + all five ctest tests, offscreen), then `--screenshot`; PNGs uploaded as `screenshots-linux` |
| `linux-qt64` | Ubuntu 24.04, Qt 6.4.2 from apt | `bin/test`; guards the Ubuntu 24.04 / Linux Mint 22 floor |
| `windows` | `windows-latest`, MSVC + Qt 6.8 (install-qt-action), Ninja | build, ctest offscreen, `--screenshot` (`screenshots-windows`), then `windeployqt --qmldir` into a staging folder that is smoke-tested without the Qt environment and uploaded as `reelbrief-desktop-windows-x64` (the input for MSIX packaging) |

Both Linux jobs set `XDG_RUNTIME_DIR` (Qt warns on stderr without it, and the `control` test requires a clean stderr).
