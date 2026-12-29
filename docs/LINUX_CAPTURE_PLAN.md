# Linux recording controls and capture scope

Research and implementation plan, 29 December 2026. App source reviewed at `5189b77`. No new desktop recording tests were run for this plan.

Evidence labels: **Measured** means the [Omarchy spike](../spikes/linux-recorder/README.md) and its [raw results](../spikes/linux-recorder/results/omarchy-2026-12-07.json). **Read in source** means the linked upstream code says so, which tells us what to test but cannot certify footage. **Untested** means nobody has checked.

## Short answer: can we record a window and its “daughter” windows?

Linux does track which program started which other program, but that is a family tree of programs, not of windows: one program can own two unrelated documents, and a file chooser that looks like part of your app can belong to a different program. Desktops do keep a separate “this dialog belongs to that window” link, but when you share one window on Wayland, the desktop alone decides what goes into the picture. ReelBrief can only record what it is handed, so some menus will be included and separate dialogs often will not. If dialogs matter, record the whole screen.

## Recommended decisions

| Backlog | First deliverable | Difficulty and main risk |
| --- | --- | --- |
| [#13 Guide Record and Flag shortcuts](https://github.com/vokativ/reelbrief/issues/13) | Offer shortcut setup, show what the desktop assigned, then test both actions from another app without recording. Keep buttons and manual commands. | Medium. Desktop policies vary. Registration can succeed without either key working. |
| [#15 Choose what to capture](https://github.com/vokativ/reelbrief/issues/15) | Offer **One window** and **Whole screen** only. Use the desktop picker on Wayland and a fixed window ID on native X11. Defer app-wide grouping. | Medium on native X11 with GPU Screen Recorder (GSR). High on Wayland because we need control of the portal selection and a production encoder path. |
| [#16 Keep the pill out of footage](https://github.com/vokativ/reelbrief/issues/16) | Keep controls visible by default. Offer **Hide pill while recording** after verifying a way to stop and flag. Prefer leaving the pill off the captured surface over masking pixels. | Low to suppress the pill, medium to make hidden controls safe, high to certify visible overlays across compositors. |

Ship #13 independently. Research #15 and #16 together using the same moving test scene. The portable hidden mode can follow #13 without waiting for a new recorder. Gate each capture backend separately. Estimates assume the current Qt Quick desktop app and existing brief pipeline.

Suggested source picker copy

- **One window** — “Choose a window each time. Some menus may appear. Separate dialogs and other windows may be missing.”
- **Whole screen** — “Use this when moving between windows. Keep them on the screen you share. Other apps and notifications on that screen may appear.”
- **Computer sound** — “Records sound from other apps too, even when sharing one window.” Keep the microphone and computer sound switches independent.

Here, Whole screen means one selected display on Wayland. On X11, ReelBrief passes `-w screen`, and GSR 6.2.0 [resolves that to the first monitor it finds](https://git.dec05eba.com/gpu-screen-recorder/tree/src/recorder/capture_setup.c?h=6.2.0#n151), not all displays and not necessarily the one in use. List the outputs by name and pass the chosen one. Never imply one display is private without verifying the output boundary.

## Why a child process cannot tell us which windows to include

Linux tracks who started a process. [getppid(2)](https://man7.org/linux/man-pages/man2/getppid.2.html) reports the current parent, which can change on reparenting. A single process can own several unrelated document windows. A browser can use several child processes to draw one tab. An existing desktop service can display a file chooser for another program. Walking the process tree can accidentally include a second document and miss the chooser.

The display server tracks a different set of relationships.

| What the user sees | What the display server knows | Expectation for One window |
| --- | --- | --- |
| An in-page modal or a menu painted into the same buffer | Already part of the selected pixels | Included while drawn. There is nothing separate to discover. |
| An embedded native view | An actual [X child window](https://www.x.org/guide/concepts/) or Wayland [subsurface](https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_subsurface) has a parent in the surface tree. | May be included when rendering that tree. Verify with a child containing moving content. |
| An X11 dialog or menu | [ICCCM §4.1.2.6](https://www.x.org/releases/current/doc/xorg-docs/icccm/icccm.html) defines `WM_TRANSIENT_FOR` as a hint relating a top-level window to another. Menus can instead be override-redirect windows. [`_NET_WM_PID`](https://specifications.freedesktop.org/wm/latest/ar01s05.html) is optional client metadata. | A separate transient has its own drawable. Recording the main window's texture does not automatically add it. A window manager can stack them together without merging their pixels. |
| A Wayland dialog, dropdown or context menu | [xdg-shell](https://wayland.app/protocols/xdg-shell) allows `xdg_toplevel.set_parent` for a separate dialog. An `xdg_popup` is a distinct short-lived surface positioned relative to its parent. | Some compositors explicitly render associated popups. A parented top-level dialog can still be absent. Neither relationship gives ReelBrief a second authorized stream. |
| A second document, detached tab or new main window | Independent top-level, potentially the same process, class or app ID | Outside the requested scope. Never follow focus, enumerate relatives into the stream or silently add an overlay. |

The [ScreenCast portal](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.ScreenCast.html) offers monitor, window and virtual sources. It has no “include descendants” switch. A window stream contains whatever the compositor renders for that selection. Whole screen records visible composition within the display boundary, including ordinary visible dialogs and overlapping windows, subject to compositor filtering. It cannot recover obscured content or windows on another display.

### What upstream implementations tell us

- **Hyprland 0.57.2** calls [renderWindow with all passes](https://github.com/hyprwm/Hyprland/blob/v0.57.2/src/managers/screenshare/ScreenshareFrame.cpp#L338-L356). Its [popup pass](https://github.com/hyprwm/Hyprland/blob/v0.57.2/src/render/Renderer.cpp#L828-L868) traverses eligible native popups and skips that branch for X11 windows. Check clipping outside the window and repeat with XWayland.
- **Plasma / KWin 6.8.4** explicitly [adds transient popups and expands the bounding rectangle](https://github.com/KDE/kwin/blob/v6.8.4/src/plugins/screencast/windowscreencastsource.cpp) as they appear. 6.7.0 does the same. An ordinary dialog does not qualify just by having a parent. Opening a menu can change stream dimensions.
- **GNOME / Mutter 50.0** [captures the selected window actor](https://github.com/GNOME/mutter/blob/50.0/src/compositor/meta-window-actor.c#L1413-L1557). The [51.2 window stream](https://github.com/GNOME/mutter/blob/51.2/src/backends/meta-stream-window.c) has no step that adds popups or dialogs, so expect separate ones to be missing. Test GTK, Qt and a browser independently.
- **Native X11** GSR 6.2.0 [uses XComposite for a fixed window](https://git.dec05eba.com/gpu-screen-recorder/plain/src/capture/xcomposite.c?h=6.2.0), applies a resize after one second without further changes, and requests a stop on destruction. There is no transient-window traversal in that path. XWayland apps on a Wayland desktop still go through the Wayland picker.

App-wide capture would require identifying related windows, dealing with new and destroyed surfaces, authorization, stacking, clipping, scaling and timing across streams. Even correct process metadata would leave those problems. Defer it entirely.

## #13 — Assign and test shortcuts

### Current behavior and evidence

On Linux [GlobalHotkeys](../cross-platform/desktop/src/hotkeys.cpp) is a stub. [Setup](../cross-platform/desktop/src/qml/SetupWindow.qml) prints commands and [Controller](../cross-platform/desktop/src/controller.h) exposes fixed key labels. Wayland desktops decide how global keys are granted and assigned. Knowing the distro alone cannot tell us whether the portal exists, whether a combination conflicts, or whether the user has bound either action.

T5 measured a missing-app-ID failure, then successful registration with an installed test launcher. Both action IDs bound, both trigger descriptions were empty, and the subsequent list was empty. Dispatching `toggle` via Hyprland Lua delivered an activation. Both test binds appeared in the compositor, and entries remained listed after session close. This proves neither a physical key press nor a working Flag key.

### Proposed flow

1. **Identify the running app.** In [main.cpp](../cross-platform/desktop/src/main.cpp) only the primary GUI instance owns shortcuts. Use a dedicated session-bus connection so Qt or [Platform's Settings reads](../cross-platform/desktop/src/platform.cpp) cannot race registration. For native packages make [Registry.Register](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.host.portal.Registry.html) the first portal call on that connection, once per portal owner, with `com.reelbrief.app` and empty options. Verify the installed desktop file matches. The [Arch package](../cross-platform/packaging/linux/PKGBUILD) rewrites the [CLI launcher](../cross-platform/packaging/linux/com.reelbrief.app.desktop) to start the GUI. Check other packages before claiming support. Allow already identified launches or older portals to try the interface. Handle missing identity, no Qt DBus and offscreen tests explicitly.
2. **Offer Set up, Test, Skip and Change later** in Setup and Settings. Explain “Your desktop controls shortcuts that work while another app is open. You can choose different keys or keep using the buttons.” Detect [GlobalShortcuts](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.GlobalShortcuts.html) and version dynamically. Do not prompt at every launch. Keep declined and manual choices across restarts.
3. **Reuse assignments.** Create one session for both actions. Subscribe to [Request.Response](https://flatpak.github.io/xdg-desktop-portal/docs/requests.html) before sending each request, match owner, handle and session, and handle cancellation separately from errors. Call `ListShortcuts` before binding. Reuse existing actions where active. An empty list does not prove nothing is bound: the [Hyprland portal 1.5.0](https://github.com/hyprwm/xdg-desktop-portal-hyprland/blob/v1.5.0/src/portals/GlobalShortcuts.cpp#L39-L66) lists only IDs first registered by that session and moves older ones over when they are bound again, so bind in every new session there. When binding is needed, call `BindShortcuts` at most once per session with stable IDs `toggle` and `flag`, plain descriptions and [preferred triggers](https://specifications.freedesktop.org/shortcuts/latest/) `CTRL+SHIFT+9` and `CTRL+SHIFT+8` for unassigned actions. Preserve custom keys. Parent dialogs to Setup when possible. Handle a subset or empty response independently per action.
4. **Render the desktop's answer.** Treat `trigger_description` as display text. Show “Key unknown — test it” if empty and “Choose another key” on a reported conflict. Never infer a key from a successful call. Replace the constant properties with change notifications and update Setup, Settings, panel, pill, accessible names and review tips. Refresh on `ShortcutsChanged`. Use `ConfigureShortcuts` on v2 where supported, otherwise guide the user to desktop settings. Offer a fresh session for retries.
5. **Test safely.** Arm a bounded rehearsal only while idle with no pending prompt. Ask the user to switch to another app and press Record, Flag, then Stop. Route both portal activations and the existing [command socket](../cross-platform/desktop/src/control.cpp) through the same rehearsal handler before normal command validation. Simulate the state changes, display each observed action and its source, and consume all recording triggers during rehearsal. Never start capture, open a picker, write a flag, or save media. Allow cancel and retry. Drain held or queued presses before leaving. On timeout keep a visible “Test ended” state until acknowledged so a late test key cannot start a take.
6. **Run once per press.** Route `Activated` for the current session to the existing controller. Use `Deactivated` to release held keys. Ignore repeats, stale sessions and unknown IDs. In normal use Flag only works during a recording that makes notes. Explain that a desktop may reserve the key even while idle. Choose one route per action, portal or manual command. Warn about duplicate desktop binds and test for them. Close sessions on quit or mode change, clear held keys on loss, and recreate after a portal restart. Invalidate tests on changed assignments. Keep the manual buttons usable throughout.

### Difficulty and dependencies

**Medium.** The portal calls are routine. The work is in the states around them: declined, partly bound, bound without a key, changed later, portal gone.

- **Code.** Add a Linux portal client beside [hotkeys.cpp](../cross-platform/desktop/src/hotkeys.cpp) behind the existing `toggleRequested` and `flagRequested` signals. Change [main.cpp](../cross-platform/desktop/src/main.cpp) and [platform.cpp](../cross-platform/desktop/src/platform.cpp) for call order, [controller.cpp](../cross-platform/desktop/src/controller.cpp) for rehearsal and live key labels, [prefs.cpp](../cross-platform/desktop/src/prefs.cpp) for the saved choice, and the Setup, Settings, panel and pill QML.
- **Needs.** Qt DBus at build time, an installed desktop file named `com.reelbrief.app`, and a portal backend with GlobalShortcuts. Read in source: the [KDE 6.8.4](https://github.com/KDE/xdg-desktop-portal-kde/blob/v6.8.4/src/globalshortcuts.cpp) and [GNOME 51.0](https://github.com/GNOME/xdg-desktop-portal-gnome/blob/51.0/src/globalshortcuts.c) backends report version 2 and read preferred triggers. Measured: Hyprland reports version 1 and ignores them.
- **Native X11.** Use the two commands in the desktop's keyboard settings. Direct key grabs stay out of the first version.
- **Blocks.** Hidden controls in #16 depend on the rehearsal in step 5.

### Acceptance tests

Automate the protocol states against a fake portal on a private session bus, so tests never touch the real desktop. Then run this by hand on each desktop with an installed package.

| Desktop | Must pass |
| --- | --- |
| Hyprland / Omarchy | Both actions register. Setup says the key is unknown and offers the exact bind lines with the real app ID. After the user adds them, both keys pass rehearsal. |
| Plasma Wayland | The dialog offers both suggested keys. Setup shows what was assigned. Changing a key in System Settings updates ReelBrief without a restart. |
| GNOME Wayland | Same as Plasma, including reopening the configuration from ReelBrief. |
| Native X11, such as Xfce or Cinnamon | No portal prompt or error. The two commands work when bound in keyboard settings, and rehearsal sees them. |

| Case | Expected result |
| --- | --- |
| Real key press | Another app has focus and a person presses the keys on a keyboard. Record, Flag and Stop each act once. A dispatched or synthetic event does not count. |
| Key held down | One action, not a repeat. |
| Missing portal or interface | Setup offers the commands. Buttons work. Nothing waits on a timeout. |
| Cancel or decline | No error, no prompt at the next launch, and Set up is still available. |
| Only one action bound | The two are reported separately. Flag never borrows Record's state. |
| Conflict | Setup names the action without a usable key. Any other app holding the combination keeps it. |
| Portal and command both bound to one key | Rehearsal reports two sources and asks the user to keep one. |
| Portal restart, idle and while recording | The recording continues, the shortcuts are bound again, and one press is still one action. |
| Rehearsal | No media, flag, brief or picker appears, including for a key pressed after the timeout. |
| Second launch and app restart | Only the running instance reacts, and assignments survive. |

## #15 — One window or Whole screen

Linux offers these two choices only. App-wide grouping is deferred.

### Why the current recorder cannot promise One window on Wayland

Confirmed by reading GSR 6.2.0, the version in the spike:

- It [asks for every source type](https://git.dec05eba.com/gpu-screen-recorder/tree/src/capture/portal.c?h=6.2.0#n205) the desktop supports, with no option to narrow it.
- It [reads only the first stream's node ID](https://git.dec05eba.com/gpu-screen-recorder/tree/src/dbus.c?h=6.2.0#n736) and skips the properties holding `source_type`. ReelBrief never learns what was picked.
- If the stream stays [paused for three seconds](https://git.dec05eba.com/gpu-screen-recorder/tree/src/pipewire_video.c?h=6.2.0#n1008), it [runs the whole portal request again](https://git.dec05eba.com/gpu-screen-recorder/tree/src/capture/portal.c?h=6.2.0#n333) mid-recording. That could open a picker or restore a different source into the same file. Untested.

**Nothing newer changes this.** The latest tag, 6.2.4, and upstream master at `a3dac66` (29 December 2026) have no changes to `src/dbus.c` since 6.2.0. The all-types request and the restart remain. Recheck before starting.

Asking for windows only is not enough either. The [Hyprland portal 1.5.0](https://github.com/hyprwm/xdg-desktop-portal-hyprland/blob/v1.5.0/src/portals/Screencopy.cpp) never reads the `types` option, so its picker still offers screens, regions and workspaces. Checking the returned type is what makes the promise true.

**Saved window choices are not exact.** Restoring falls back to [any window of the same class](https://github.com/hyprwm/xdg-desktop-portal-hyprland/blob/v1.5.0/src/portals/Screencopy.cpp#L219-L240) on Hyprland, and to a similar title in the same app on [Plasma](https://github.com/KDE/xdg-desktop-portal-kde/blob/v6.8.4/src/screencast.cpp#L80-L108) and [GNOME](https://github.com/GNOME/xdg-desktop-portal-gnome/blob/51.0/src/screencast.c#L448-L490). A restored window can be the wrong document. This already affects the current app: picking a window once saves it to the shared `gsr_restore_token`.

### Wayland plan

1. **Open our own portal session** over Qt DBus. Read `AvailableSourceTypes` and offer One window only if it includes `WINDOW` (2). Request `types=2` and `multiple=false`.
2. **Check before recording.** Require exactly one stream with `source_type` 2. If the type is missing or different, close the session, save nothing and say “That was a screen, not a window. Choose a window or switch to Whole screen.”
3. **Keep tokens apart.** One window asks every time, with `persist_mode=0` and no token. If restore is ever added, give it its own token file, never shared with Whole screen. Whole screen keeps its own token and gains **Choose again**. Discard the old shared `gsr_restore_token` once, since it may point at a window.
4. **Encode the verified stream.** Pass the PipeWire connection and node to a separate helper process, so a crash cannot take the app down. Reuse the spike's GStreamer pipeline with H.264, two separate audio tracks and the first-frame time. Write to `.mkv` and keep the current remux.
5. **Never widen.** If the window closes or the session ends, save what exists and stop. Never reopen the picker during a recording.
6. **Leave Whole screen on GSR** for the first release. Its picker can still return a window and we cannot check that, so the label describes a request rather than a guarantee until Whole screen also uses our session with `types=1`.

**Encoder choice**

| Option | For | Against |
| --- | --- | --- |
| **GStreamer helper (recommended)** | The portal-to-file path already worked in the spike. We control the type check and the stop behavior. | Measured only with VP8, at 107–160% of one core against 13–14% for GSR. Needs `gst-plugin-va` for hardware H.264, or `gst-plugins-ugly` for x264. Neither has been tried here. |
| Extend GSR upstream | A small change: choose the type, report it, and allow no restart. Keeps its fast encoder and audio. | Depends on the maintainer and on distro versions. Worth proposing in parallel. |
| Verify with our session, then hand GSR the token | Little code. | Rejected. GSR would open a second session, match the window loosely and fall back to a picker with every type. |
| Qt Multimedia | Already a dependency. | Its Wayland capture in 6.12.1 [requests monitors only](https://github.com/qt/qtmultimedia/blob/v6.12.1/src/multimedia/pipewire/qpipewire_screencapturehelper.cpp#L212). |

### Native X11 plan

1. List windows from `_NET_CLIENT_LIST` with title and icon. Exclude ReelBrief. Confirm that the ID still belongs to the same window just before starting.
2. Pass that numeric ID to `gpu-screen-recorder -w`. Never use `-w focused`, which follows focus into other apps.
3. Treat a closed window as a normal end. GSR exits by itself, which [gsrrecorder.cpp](../cross-platform/desktop/src/gsrrecorder.cpp) currently reports as “stopped unexpectedly” without making the `.mp4`.
4. For Whole screen, list the outputs and pass the chosen name.

GSR [refuses window IDs in a Wayland session](https://git.dec05eba.com/gpu-screen-recorder/tree/src/recorder/capture_setup.c?h=6.2.0#n442), so XWayland apps there use the Wayland picker.

### Files to change

- [recorder.h](../cross-platform/desktop/src/recorder.h) and [recorder.cpp](../cross-platform/desktop/src/recorder.cpp): a scope of window or screen, an X11 window ID, and arguments for each.
- [gsrrecorder.cpp](../cross-platform/desktop/src/gsrrecorder.cpp): X11 window mode, normal exit when a window closes, cancel (exit code 60) reported separately.
- New: a ScreenCast portal client, the Wayland window recorder and helper, and an X11 window list.
- [controller.cpp](../cross-platform/desktop/src/controller.cpp), [prefs.cpp](../cross-platform/desktop/src/prefs.cpp) and [SourcePicker.qml](../cross-platform/desktop/src/qml/SourcePicker.qml): the two choices. `buildSources()` currently lists screens on Windows only.
- [CMakeLists.txt](../cross-platform/desktop/CMakeLists.txt), [PKGBUILD](../cross-platform/packaging/linux/PKGBUILD) and [recorder tests](../cross-platform/desktop/tests/recorder_tests.cpp).

### Difficulty and decision gates

**Native X11: medium. Wayland: high**, mostly the encoder, audio timing and recovery rather than the portal calls. Start with Wayland gate 1, because Omarchy uses Wayland.

1. **Scope.** A throwaway probe shows the returned type and actual frames are right on that desktop. If the type is missing or wrong, One window stays off there.
2. **Encoder.** Hardware H.264 holds 30 fps on the spike laptop for ten minutes with no growing backlog. If only software encoding works, decide on a 15 fps limit before building the UI.
3. **Upstream.** If GSR gains a type option with verification before the helper is finished, use it with a minimum version check and drop the helper.
4. **Release.** Enable each desktop only after it passes the tests below. X11 can ship by itself.

### Acceptance tests

Run on Hyprland, Plasma, GNOME and one native X11 desktop. Put a second window of the same app, an unrelated window and a notification on top of a moving test pattern, then inspect frames rather than exit codes.

| Case | Expected result |
| --- | --- |
| Pick a window | Only that window, for the whole clip. No pixels from the second window, the notification or the desktop. |
| Pick a screen, region or workspace in window mode | Nothing recorded. The user is told why. |
| Cancel the picker | Back to idle with no file and no error tone. |
| Close the window while recording | The clip is saved and recording ends. Read in source: the Hyprland portal marks the frame as failed and we found no close signal for windows, so test for a frozen stream. |
| Resize, cover, minimize, change workspace | Never shows something else. Record whether it freezes, goes blank or continues. |
| Menu, tooltip, in-page dialog, separate dialog, file chooser | Record included or missing for GTK, Qt, a browser and an XWayland app. Match the picker copy to the result. |
| Portal or PipeWire restart | The clip so far is saved. No new picker opens and the source does not change. |
| Switch between Whole screen and One window, then restart the app | Neither choice reuses the other's saved source. |
| Sound switches | The tracks match the switches. Another app's sound is present when Computer sound is on, as the copy says. |
| Finished brief | Screenshots, flags and transcript line up with the video within 0.1 s. |

## #16 — Keep the pill out of footage

Three outcomes, judged from frames:

- **Clean** — the moving content behind the pill is intact.
- **Masked** — the pill is gone but a patch covers the content. This still counts as damaged footage.
- **Visible** — the pill appears.

### What to expect on each path

| Path | Outcome | Evidence |
| --- | --- | --- |
| Hyprland, portal, screen | Masked | Measured, and the current default on Hyprland. The app sets `no_screen_share`, and the compositor [draws a black box](https://github.com/hyprwm/Hyprland/blob/v0.57.2/src/managers/screenshare/ScreenshareFrame.cpp#L242-L277) over the pill's whole surface, shadow margin included. |
| Hyprland, direct KMS (`-w` monitor) | Visible | Measured. It reads the finished screen and ignores the rule. |
| Hyprland, portal, workspace | Clean, probably | Untested. Read in source: this path [redraws the scene](https://github.com/hyprwm/Hyprland/blob/v0.57.2/src/managers/screenshare/ScreenshareFrame.cpp#L381-L391) and [skips](https://github.com/hyprwm/Hyprland/blob/v0.57.2/src/render/Renderer.cpp#L1016-L1021) marked surfaces. It follows one workspace, not the display. |
| Plasma, portal, today | Visible | Read in source. Nothing marks the pill. |
| Plasma 6.6+, portal, pill excluded | Clean, probably | Untested. KWin [leaves excluded windows out](https://github.com/KDE/kwin/blob/v6.8.4/src/plugins/screencast/filteredsceneview.cpp#L18-L24) when drawing the stream. |
| GNOME, portal, screen | Visible | Read in source. We found no exclusion setting in Mutter 51.2. |
| Native X11, output | Visible | Untested. GSR has no exclusion option. |
| Any desktop, One window | Clean, probably | Untested. The pill is a separate surface, and none of the window paths above add it. |
| Any desktop, pill on a display that is not recorded | Clean | Untested. Depends on knowing which display was picked. |
| Any desktop, hidden pill | Clean | Nothing to draw. Depends on safe controls. |

**Plasma needs extra work.** The pill is a layer-shell surface there, and KWin applies window rules only to [ordinary](https://github.com/KDE/kwin/blob/v6.8.4/src/xdgshellwindow.cpp#L1257) and [X11](https://github.com/KDE/kwin/blob/v6.8.4/src/x11window.cpp#L396) windows, so a user rule cannot reach it. A small KWin script loaded over D-Bus could set the writable [`excludeFromCapture`](https://github.com/KDE/kwin/blob/v6.8.4/src/window.h#L793-L799) property on our own windows, as the Hyprland rule does today. Turning the pill into an ordinary window would allow a user rule but lose reliable placement.

**A second display needs our own portal session.** GSR does not tell ReelBrief which display was picked. The portal's stream details can, but they differ by desktop. Hyprland and Plasma put the display name in `mapping_id`. GNOME's is an opaque ID, so compare `position` and `size` there. Hyprland always reports `position` as 0,0, so ignore it on that desktop. Move the pill only on a certain match. Native X11 already knows the output name.

### Recommendation

1. **Keep the pill visible to the user by default**, and state the footage result in Settings for the path in use: “Left out”, “Covered by a black box” or “Appears in the video”.
2. **Add Hide pill while recording** as the portable answer for Whole screen. Offer it only when the checks below pass.
3. **With One window**, keep the pill on screen. It should stay out of the footage.
4. **Then try clean overlays:** Plasma exclusion first, then Hyprland workspace capture. Enable each only after its frames pass.
5. **Never switch to KMS capture to avoid the black box.** The pill would become visible.

**Safe hidden mode**

- **Stop.** Require one Stop route proven on this system: a rehearsed Record shortcut from #13, or a tray icon the user has just used to confirm. Checking that a tray exists is not enough. Opening ReelBrief again from the app launcher shows the panel with its Stop button, so document that as the recovery route. It will appear in the footage.
- **Flag.** Require a rehearsed Flag shortcut. Otherwise say that flags need the tray menu, which shows on the recorded screen, or saying “flag this” with the microphone and speech tools ready. If none is ready, warn before starting.
- **Feedback.** Keep the start, flag and stop sounds and the red tray badge. Consider that sounds are recorded when Computer sound is on.
- **Recheck.** If a shortcut changes, the portal restarts or the tray disappears, mark the check as stale. During a recording, bring the pill back rather than leave the user with no controls.

### Difficulty and files

| Piece | Difficulty |
| --- | --- |
| Do not show the pill | Low. One condition in `Controller::onStarted`. |
| Safe hidden mode | Medium. Depends on #13. |
| Pill on another display | Medium. Depends on the #15 portal session on Wayland. |
| Plasma exclusion | Medium. Scripting interface, version checks and cleanup on crash. |
| Hyprland workspace capture | High. Needs the #15 session and a clear explanation that it follows one workspace. |
| Overlay exclusion on GNOME or X11 | No route found. Use One window, another display or hidden mode. |

Change [controller.cpp](../cross-platform/desktop/src/controller.cpp), [platform.cpp](../cross-platform/desktop/src/platform.cpp), [tray.cpp](../cross-platform/desktop/src/tray.cpp), [prefs.cpp](../cross-platform/desktop/src/prefs.cpp), Setup, Settings and their tests.

### Acceptance tests

Play a moving pattern with frame numbers behind the pill. Record it once without the pill for reference, then compare the pill's area in the first frame, the last frame and samples in between, plus every screenshot in the finished brief. Any mismatch is masked or visible, never clean. Report each row of the table above separately.

| Case | Must pass |
| --- | --- |
| Scale 1, 1.25, 1.6 and 2 | The same outcome at each scale, with no edge or shadow left behind. |
| First and last frames | The pill opens after the first frame and closes as recording stops. Neither moment may show it on a path called clean. |
| Flag badge, pulse and running clock | No flicker or trace while the pill repaints. |
| Two displays | The pill moves to the display that is not recorded, and stays there after unplugging, rotation or a scale change. If only one display remains, use hidden mode or report the pill as visible. |
| Panel, tray menu and notifications | Report them separately. Excluding the pill does not hide them. |
| Hidden, shortcuts working | Stop and Flag work from a full-screen app using real keys. |
| Hidden, no tray | Stop still works by shortcut and by launching ReelBrief again. |
| Hidden, no working shortcut and no tray | The option is unavailable, with a link to Set up shortcuts. |
| Shortcut lost during a hidden recording | The pill returns, and the recording can be stopped and saved. |
| App quits or crashes | No Hyprland rule or KWin script is left behind after the next start. |

## Suggested order

1. #13 shortcuts and rehearsal.
2. #16 hidden pill, using that rehearsal, with honest labels for each path.
3. #15 Wayland scope and encoder gates. X11 window mode can proceed separately.
4. #15 One window on each desktop that passes, then the #16 display and overlay options.
