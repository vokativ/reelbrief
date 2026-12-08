## Findings from the 2026-12-08 run (hand-written; appended to every report)

Source state tested: the working tree at that time, including the Qt 6.4 lowering and the layer-shell gating. Earlier in the
day debian:13 failed (`LayerShellQt::Window::setActivateOnShow` is missing in layer-shell-qt 6.3.4) and Ubuntu 24.04 / Mint 22
picked up the Qt 5 `layer-shell-qt` 5.27 through `find_package(LayerShellQt)`; both were fixed in `CMakeLists.txt` /
`src/platform.cpp` and re-verified here.

1. **Stderr is not only the `pill-surface:` line when a session lacks services** (KDE, GNOME and sway rows, "nohost"):
   `QDBusTrayIcon encountered a D-Bus error: ... org.kde.StatusNotifierWatcher was not provided by any .service files`
   (Qt's own message when no tray host exists; the app keeps working through the CLI and panel, all commands pass) and
   `qt.qpa.services: Failed to register with host portal ...` (no or odd `xdg-desktop-portal` in the container; stock
   desktops have one, bare wlroots setups often do not). The README's "nothing else is printed" holds only on a session
   with a tray host and a working portal. A script waiting on the `pill-surface:` line is not affected; a test asserting
   the exact stderr is. Consider `QLoggingCategory::setFilterRules` for `qt.qpa.services` and checking
   `QSystemTrayIcon::isSystemTrayAvailable()` before `show()`.
2. **Fixed (2026-12-08): X11 panel window.** The panel used to be `_NET_WM_WINDOW_TYPE_NORMAL` without `SKIP_TASKBAR`
   or `ABOVE`, so Cinnamon's window list showed it. It is now a frameless tool window: the re-run shows both the pill and
   the panel as `_NET_WM_WINDOW_TYPE_UTILITY` with `SKIP_TASKBAR, SKIP_PAGER, ABOVE`.
3. **Layer-shell availability matches the table** in `README.md`: KWin 6.8 and sway 1.10 offer `zwlr_layer_shell_v1`;
   GNOME Shell 50 offers only `xdg_wm_base` (and `gtk_shell1`); the pill is `window` there and on X11.
4. **Tray registration verified** with the mock watcher (KDE, GNOME): `Id=reelbrief-desktop`, `Status=Active`,
   `Menu=/MenuBar`, `IconPixmap` 16/22/24/32/48/64. Real hosts: swaybar and the Cinnamon panel both draw the red
   recording dot (`sway/shots/host-pill-panel.png`, `x11/shots/host-pill-panel.png`). GNOME Shell without an extension
   has no tray at all: only the CLI and the pill/panel are reachable there, and the pill is not guaranteed on top.
5. **Rendering is not byte-identical across distros**: `--screenshot` matches `docs/shots` byte for byte on Arch, Ubuntu 26.04
   and Tumbleweed but not on Fedora 44 or Debian 13 (differences come from the Qt/FreeType/QPA build, not from layout:
   the `ui` test that checks geometry passes everywhere).
6. **Ubuntu/Mint need the QML modules as separate packages** (`qml6-module-qtquick`, `-qtquick-window`, `-qtquick-shapes`,
   `-qtqml`, `-qtqml-models`, `-qtqml-workerscript`, `-qtquick-templates`); without `qml6-module-qtqml` the `qmllint` test fails
   with misleading `Timer was not found` warnings. These are what `images/ubuntu2404.Dockerfile` installs and what a `.deb`
   would have to depend on.
7. **KDE panel placement without plasmashell** (`kde/shots/*pill-panel.png`): the panel sits flush at the top-right corner.
   With a Plasma panel the compositor's exclusive-zone placement is not exercised here.
8. **GNOME (Wayland, real gnome-shell 50.6): placement of the window fallback.** mutter ignores a client's requested position,
   so the pill appears in the middle of the screen instead of bottom-centre, and the panel, also centred, covers it
   when opened (`gnome/shots/host-pill.png`, `host-pill-panel.png`: only the panel is visible). Nothing is clickable
   through the CLI-only run, so whether the user can still reach the pill is not tested. Layer-shell is not offered,
   so this is the expected `window` path; a real fix would need a GNOME-side approach (extension) or accepting centred windows.
   The grab needs `gnome-shell --unsafe-mode` plus `Main.overview.hide()` (a headless Shell starts in the Overview).
