# Toolkit spike: C++ + Qt Quick (QML), CMake

Same prototype as the other toolkit spikes: tray icon + menu, recording pill, panel, single-instance Unix-socket
control. Built the way Omarchy's own apps are (C++ `QObject` owns state, QML owns layout, CMake, one binary),
minus the parts a spike does not need (theme/i18n/tests). Everything runs on Hyprland 0.57 here;
other desktops are code paths that are written but not run.

Screenshots (`shots/`, taken with `grim -g` on the app's own layer geometry, 1.6 scale, so 352x102 px for a 220x64 pill):

| | |
|---|---|
| `pill-dark.png`, `pill-light.png` | recording pill (always dark; dot caught mid-pulse in one) |
| `panel-dark.png`, `panel-light.png` | panel idle, follows the portal colour scheme |
| `panel-dark-recording.png`, `panel-light-recording.png` | panel while recording: cards locked + red note, STOP |
| `panel-dark-keyboard.png` | Tab/Space keyboard use: second card selected by keys, focus ring on RECORD |

## Build / run

```sh
cmake -S . -B build -G "Unix Makefiles" && cmake --build build -j 2     # needs qt6-declarative, qt6-wayland, layer-shell-qt
./build/reelbrief-qtquick                # tray only; a second plain launch (or --panel) opens the panel of the running one
./build/reelbrief-qtquick --panel        # open/close panel
./build/reelbrief-qtquick --toggle       # start/stop recording   (exit 2 when no instance is running)
./build/reelbrief-qtquick --flag         # +1 flag                (exit 1 when not recording)
./build/reelbrief-qtquick --copy         # same as tray "Copy AI Prompt" (added so it can be tested without clicking the menu)
./build/reelbrief-qtquick --quit
```

Socket: `$XDG_RUNTIME_DIR/reelbrief-spike-qtquick.sock` (one text line per command, one line reply). The client path
creates only a `QCoreApplication`, so `--toggle` works without touching the display and returns in a few ms.

Test hooks (env): `REELBRIEF_NO_HIDE=1` skips the no_screen_share rule (grim honours it too, so screenshots of the pill
would be black boxes); `REELBRIEF_FORCE_SCHEME=light|dark` and `REELBRIEF_REDUCED_MOTION=0|1` override the portal values;
`REELBRIEF_LAYER_SHELL=0|1` overrides layer-shell detection (to try the frameless fallback). `tools/shots.sh` regenerates
the screenshots, `tools/measure.py` the runtime numbers below.

## What is implemented

| Requirement | Status |
|---|---|
| Tray (`QSystemTrayIcon` -> SNI) | **Works.** Registered with the Quickshell watcher; dbusmenu exports `Start Recording/Stop Recording`, `Flag` (disabled when idle), `Copy AI Prompt`, separator, `Quit` (checked with `busctl`). Icon is painted at runtime (5 sizes of raw pixmaps): light ring idle, red #FF3B30 dot while recording (checked in the SNI `IconPixmap`). Left click = `Activate` -> panel (`Activate` call verified over D-Bus; I did not click the real tray). |
| Pill | **Works.** `LayerShellQt`, layer OVERLAY, scope `reelbrief-pill`, anchor bottom only (centred), 16 px margin, keyboard interactivity none. `hyprctl layers`: `reelbrief-pill`, 220x64 at the bottom centre. Pulsing dot (off with reduced motion), `REC · DESKTOP`, tabular `mm:ss` in Barlow Condensed ExtraBold, orange FLAG key with count badge (click = +1), round Stop key. The timer wakes exactly on second boundaries (no polling). |
| Panel | **Works.** Layer TOP, anchors top+right, margin 8, exclusive zone 0, so the compositor places it clear of the bar (here the bar is a vertical strip on the right: panel at x=2024 = 2400 - 28 - 8 - 340). On-demand keyboard focus: Hyprland gave it focus on show; `wtype Escape` closes it, and moving focus to another window closes it. Light/dark from the portal. Cards disabled with a red note while recording, big RECORD/STOP key, `Ctrl ⇧ 9` keycap, mono footer. |
| Single instance + control | **Works.** `--toggle`, `--flag`, `--panel`, `--copy`, `--quit` over the socket; stale socket removed on start. |
| Meaning colours | Only #FF3B30 (recording: dot, STOP key, lock note, tray), #FF9500 (FLAG). Green is not used by this prototype (no "ready" state). |
| Fonts | The three shared OFL files are compiled into the binary (qrc, 407 KB) and registered with `QFontDatabase::addApplicationFont`; nothing installed. |
| System UI font, light/dark, reduced motion | Read from the xdg Settings portal (`ReadOne` + `SettingChanged`): `org.freedesktop.appearance color-scheme` (live), `org.gnome.desktop.interface font-name` (here "Adwaita Sans 11") and `enable-animations`. The portal on this machine has **no** `reduced-motion` key (tried first), so the GTK backend's `enable-animations` is the fallback. |
| Hide pill from capture | At start: `hyprctl eval 'hl.layer_rule({ name = "reelbrief-pill", match = { namespace = "reelbrief-pill" }, no_screen_share = true })'` -> reply **`ok`**; on exit (`aboutToQuit`, also SIGINT/SIGTERM through a self-pipe) the `enabled = false` form -> reply `ok`. Portal capture was not run. |
| Non-Hyprland fallback | Written, not run: with no layer-shell the pill is a frameless `Qt::Tool` window with `WindowStaysOnTopHint | WindowDoesNotAcceptFocus`, positioned bottom-centre from `availableGeometry()`; panel is a frameless window top-right. Tried only by code reading. |

## Measurements

Machine: 4 cores shared with other builds, Intel GPU, DP-1 3840x2160 at scale 1.6 (not the eDP-1 of the brief), 60 Hz.

| Measure | Result |
|---|---|
| Clean release build (configure + `-j 2`, load average ~4 from other agents: indicative) | **19 s** wall (no warnings) |
| Stripped binary | **783 KB** (1.03 MB unstripped); 407 KB of that is the three embedded fonts. Qt itself is not included (shared libs) |
| Runtime shared libs (`ldd`) | 82 lines, **49 distinct Arch packages**. Notable: Qt6 Core/Gui/Widgets/DBus/Qml/Quick/OpenGL/WaylandClient, **Qt6Network** (pulled in by QtQml; drags curl/krb5/openssl...), libLayerShellQtInterface, EGL/GLX/OpenGL (libglvnd), wayland-client, icu, harfbuzz/freetype/fontconfig, libdbus-1 |
| Startup to tray visible (spawn -> `StatusNotifierItemRegistered`, 3 runs) | **24-29 ms** |
| Idle RSS, tray only, no windows | **36.9 MB** RSS / 16.4 MB PSS, 0.0 % CPU |
| RSS with pill visible | **100.8 MB** RSS / 43.6 MB PSS (QML engine + GL context; stays at 100.9 MB after hiding it again). Panel open: 115.9 MB. First pill show 160 ms (engine + fonts + scene graph), later shows 37 ms, panel first show 89 ms |
| CPU while pill visible and pulsing | **3.3-4.0 % of one core** (default OpenGL RHI, 60 fps full-window redraw for a dot). Reduced motion (no animation): **0.15 %**. With `QT_QUICK_BACKEND=software`: 2.7 % CPU and 56.9 MB RSS (28 MB PSS), i.e. the software renderer is cheaper for a 220x64 surface |
| Source lines | **1128** total: C++ 713 (incl. headers: controller 319, platform 232, control 82, main 80), QML 370, CMake 45. Not counted: `tools/` 123 |
| Dependencies | Direct: 2 `find_package` (Qt6 with 6 components, LayerShellQt) = 3 Arch packages (`qt6-base`, `qt6-declarative`, `layer-shell-qt`) + `qt6-wayland` at run time. Nothing vendored, no package manager of its own. Total: the 49 packages above |
| Fractional scale 1.6 | **Sharp.** Qt's Wayland client uses `wp_fractional_scale` + viewport; the screenshots are 352x102 for the 220x64 pill with crisp text and capsule edges |
| Accessibility | **AT-SPI is exposed**. Dumped with `Atspi` while running: the pill is a `frame` with a `label` "Recording 00:01, 0 flags" and `button`s "Flag" / "Stop recording"; the panel `frame` has three `radio button`s (checked state, Toggle/Press actions) and a `button`. Qt only activates the bridge when `org.a11y.Bus IsEnabled` is true (it was false here, so I forced it with `QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1`; normal Orca use flips that flag). Keyboard: Tab / Space / Enter / Esc work with a visible focus ring on cards and the record key; the pill is deliberately not focusable. The title text is not an exposed node (it has no `Accessible` role) |

## Findings: what was hard or broken

1. **`QSystemTrayIcon` is a Widgets class.** It needs `QApplication` and `QMenu`; with it the app links Qt6Widgets and has 37 MB idle RSS. Omarchy's own apps use `QGuiApplication`; `Qt.labs.platform.SystemTrayIcon` (QML, no Widgets) exists in qt6-declarative but is a "labs" module I did not try. It worked on first try with the SNI host here.
2. **No tray icon theming.** SNI hosts get raw pixmaps; there is no way to know if the bar is light or dark, so the idle icon is a fixed light ring. A symbolic icon name would be recoloured by hosts that support it, but then the icon has to be installed in an icon theme.
3. **Qt does not know the desktop's UI font or colour scheme unless a platform theme plugin is active.** `QT_QPA_PLATFORMTHEME` is unset on Omarchy, so Qt would use fontconfig's default. I read font, colour scheme and animation preference from the portal directly (~60 lines). That is the right layer for ReelBrief; it also means "looks native" is something we implement per desktop, not something Qt gives us. Qt Quick Controls is not used: the panel is custom-drawn (Rectangles/Text), so there is no KDE/GNOME/Windows control look to match, only the system font and colours.
4. **LayerShellQt rules.** Properties must be set on `LayerShellQt::Window::get(window)` before the first `show()`; the layer surface is destroyed on `hide()` and recreated on `show()` (the properties persist). Keyboard `OnDemand` on Hyprland gave focus on show, so Escape works; **focus-loss close** relied on `Window.activeChanged`, which fired when focus moved to another window (guarded so a late first focus does not close it). `exclusiveZone 0` on the panel is what puts it below the bar; the pill uses -1 so it ignores bars.
5. **Hyprland `no_screen_share` also blanks `grim`** (the pill is a black box in screenshots), so screenshots need `REELBRIEF_NO_HIDE=1`. Other spikes use the same rule name and the same pill geometry, so screenshots were black while another spike's pill window was on screen; I retook them when it was gone.
6. **Idle memory is dominated by the graphics stack, not by the app code.** Showing any QML window costs ~64 MB RSS (GL context + QML engine) and it is not given back after hiding. Creating the QML engine lazily on first show keeps the tray-only state at 37 MB. If this matters, `QT_QUICK_BACKEND=software` halves it for these small surfaces and the pulse still runs.
7. **Pulse costs a continuous 60 fps.** A Qt Quick animation redraws the whole scene every frame (3-4 % of a core). Not a problem, but a 20 fps pulse (`Timer` + stepped opacity) or the software backend would reduce it; reduced motion drops it to 0.15 %.
8. **Clipboard** set from a non-focused process worked on Hyprland (`wl-paste` returned the prompt), but Qt owns the selection, so the text disappears when the app quits unless a clipboard manager keeps it. Same for any toolkit that does not shell out to `wl-copy`.
9. **CMake/QML ergonomics**: QML files outside the CMake root need `qt_policy(SET QTP0004 NEW)`; components must be created through `QQmlComponent` + `QQuickWindow` for lazy loading; teardown order matters (windows, then engine, then the context object) or bindings log `TypeError ... of null` on exit. `qmllint` is clean.

## How the Rust engine would be called

`reelbrief-core` is coarse-grained: `process_session(&ProcessConfig) -> ProcessResult` (with a progress-callback variant), `agent_prompt(..)`, plus serde models; there is already a `reelbrief-cli` binary.

| Option | Cost to maintain | Notes |
|---|---|---|
| **Subprocess** (`QProcess` running `reelbrief-cli`, JSON lines on stdout for progress/result) | **Lowest.** One protocol (clap args + JSON) that the CLI already needs; no FFI, no shared build system; the same wire format works from any other toolkit and from Windows. Crash in capture/whisper cannot kill the tray app. | Costs a process start per call, and an extra long-lived "recorder" child if capture needs to keep state across start/stop. Binary must be shipped next to the app. Qt side: ~40 lines of `QProcess` + `QJsonDocument` + signals. |
| **cbindgen C API** (`reelbrief-ffi` crate, `staticlib/cdylib`, header generated by cbindgen, linked by CMake, e.g. with Corrosion) | Medium. Each Rust API change means hand-written `extern "C"` glue, ownership/free functions, and a C callback marshalled onto the Qt thread (`QMetaObject::invokeMethod`). Surface is small here (3-4 calls), so it is bearable. | One binary, no IPC; but the Rust toolchain becomes a build dependency of the Qt build (CMake + cargo), and ABI breaks are silent. |
| **cxx-qt** | Highest. Generates QObjects from Rust, so the engine would know about Qt types; needs matching Qt/cxx-qt versions and a Qt-aware cargo build (long builds). | Makes the Rust crate depend on Qt, which fights the "engine independent of toolkit" goal. Only attractive if the whole app were to move into Rust+Qt. |

I would use the subprocess for the recorder and brief generation, and a tiny cbindgen layer only if something must be called synchronously and often (nothing in core's current API is).

## Carrying this code to other desktops

* **Windows.** `QSystemTrayIcon` is native (Shell_NotifyIcon, no Widgets difference); menu and activation code unchanged. Pill: same QML `Window` with `Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool | WindowDoesNotAcceptFocus` (already in `Platform::configurePill`), then one `SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)` from `window->winId()` in the same function. Fonts: bundled fonts are loaded the same way; the system UI font would be Segoe UI via `QFontDatabase::systemFont`, and a `Bahnschrift` variant for the timer is a font-family string change. Colour scheme: `QStyleHints::colorScheme()` is native on Windows 11 (replace the portal read behind `#ifdef`). Unix socket becomes a `QLocalServer` named pipe (Qt abstracts it: `QLocalServer` already is what is used). Needs `windeployqt` and a ~25-40 MB Qt runtime in the installer.
* **KDE.** Same layer-shell code (KWin supports `wlr-layer-shell`); LayerShellQt is KDE's own library. SNI native. Platform theme integration is the best here (Breeze palette/fonts for free if Qt Quick Controls are used).
* **GNOME (Wayland).** No layer-shell: `m_layerShell` is false, so the frameless always-on-top fallback is used; GNOME ignores always-on-top for Wayland clients unless the window is a dialog, so the pill would need an extension or to stay as a normal small window (this is a platform limit for every toolkit). Tray needs the AppIndicator extension. Colours/fonts/animation from the portal as already coded.
* **X11.** Fallback path is correct (override hints work; `_NET_WM_WINDOW_TYPE_DOCK`-style). Qt xcb is mature. Panel focus-loss close works through `activeChanged`.

## Verdict

**Strengths.** Lowest-risk match for the "native on each desktop" requirement among the options that can do layer-shell: first-class `wlr-layer-shell` (via KDE's LayerShellQt), SNI tray, fractional scaling, AT-SPI, and the same codebase on Windows with the Windows-specific lines being ~5. Fast to iterate in QML (the whole UI was written in ~370 lines and looks identical to the brief), tiny binary (783 KB), 25 ms to tray, 37 MB idle with the engine created lazily, and the Omarchy ecosystem already uses this stack (packaging, theme, i18n scaffolding exist and can be copied). No vendored dependencies: it depends on distro Qt.

**Risks.** (1) "Looks at home" is not automatic: Qt gives no look without a platform theme; here custom-drawn QML reads colours/fonts from the portal, so each desktop's native feel is our code. (2) Heavier shared-library footprint and ~100 MB RSS as soon as a window exists (GL stack); fine for a recorder, noticeable for an always-resident tray app unless the software backend or a lazy engine is kept. (3) Shipping Qt on Windows and on distros with older Qt, and the `Qt6Network`-sized dependency chain. (4) Two languages and two build systems (cargo + CMake) with FFI or an IPC boundary to the Rust engine, versus a pure-Rust UI. (5) `QSystemTrayIcon` ties the app to Widgets unless Labs platform is used. (6) The fallback paths (GNOME/X11/Windows) are written but unrun.
