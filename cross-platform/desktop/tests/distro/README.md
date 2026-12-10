# Testing the desktop shell on other distros and desktops, without installing any

`run.sh` builds and runs `reelbrief-desktop` inside Docker containers of other distributions, and drives it inside
headless KDE, GNOME, sway and X11/Cinnamon sessions. It replaces "install Fedora, Mint, KDE, GNOME in a VM": the same
distro packages, the same compilers, the same Qt, the same compositor code, started in seconds, with the numbers in a
table. It runs on any Linux box with Docker; nothing is installed on the host, the source tree is mounted read-only
and every build directory lives inside its container.

```sh
tests/distro/run.sh                       # all = build matrix, then compositors; about 30 min the first time
tests/distro/run.sh build                 # the 7 distro builds only
tests/distro/run.sh build debian13 mint22 # some of them
tests/distro/run.sh compositors kde sway  # some desktops
tests/distro/run.sh report                # rebuild results/<date>.md from the last results
tests/distro/run.sh clean                 # remove the containers and the images this script built
```

Ids: build `arch fedora ubuntu2404 ubuntu2604 debian13 tumbleweed mint22`, desktops `kde gnome sway x11`.
Environment: `JOBS` (default 2, the build parallelism and `--cpus 2` cap per container), `REFRESH=1` (rebuild the
images without Docker's cache), `BUILD_TIMEOUT` / `COMP_TIMEOUT` (seconds per container, default 2400 / 2700).
Containers run one at a time; every `docker run` is `--rm`, named `reelbrief-distro-<id>` and killed on timeout.

It is idempotent: each run clears `results/<id>/` first, removes a leftover container of the same name, and reuses
the images (`reelbrief-distro/<id>`, built from `images/<id>.Dockerfile` with an empty context). Nothing from your
working tree is baked into an image.

## Layout

```text
run.sh                  entry point (host side)
report.py               results/<id>/summary.env -> results/<date>.md
images/<id>.Dockerfile  one per distro (the distro's own Qt 6 dev packages) and per desktop (FROM a distro image + the compositor)
container/lib.sh        configure/build helpers shared by both kinds of container
container/build.sh      build matrix: configure, build, ctest, --screenshot (runs in the container)
container/compositor.sh build once, then run variant.sh twice (tray host absent / present)
container/variant.sh    start one fresh D-Bus session + compositor, call drive_app, tear down
container/drive.sh      the command run, the stderr contract checks, grabs, the globals dump
container/tray-watcher.py  a StatusNotifierWatcher stand-in (mock tray host)
container/sway*.conf    sway configs: bare, and with swaybar (a real tray host)
results/<id>/           summary.env, logs, shots/*.png per distro or desktop
results/<date>.md       the table
```

## Check 1: build matrix (what it proves)

One container per distro. Packages: the distro's own `qt6` base, declarative (+ QuickShapes/shader tools), multimedia
(the phone-mode microphone; with a backend plugin), wayland plugin, QtDBus, and `layer-shell-qt` where the distro packages the Qt 6 build. Then `cmake` configure, build,
`ctest` offscreen (`ui`, `control`, `screenshot`, `qmllint`), and `--screenshot` into `results/<id>/shots/`.
`LANG=C.UTF-8` is set in every container (a plain container has the `C` locale, where Qt prints a locale warning that
a real desktop session never shows).

| image | base | Qt | notes |
|---|---|---|---|
| `arch` | `archlinux` | newest | Omarchy's own world |
| `fedora` | `fedora:44` | 6.11 | |
| `ubuntu2404` | `ubuntu:24.04` | **6.4.2** | the Qt floor; its `layer-shell-qt` is the Qt 5 one, so the app builds without layer-shell |
| `mint22` | `linuxmintd/mint22.3-amd64` | 6.4.2 | official Mint image on Docker Hub; same Ubuntu 24.04 base and Qt |
| `ubuntu2604` | `ubuntu:26.04` | 6.10 | |
| `debian13` | `debian:13` | 6.8 | `layer-shell-qt` 6.3.4, older than the newest API the code calls |
| `tumbleweed` | `opensuse/tumbleweed` | newest | rolling |

It proves: the CMake logic finds (or correctly skips) each optional dependency with that distro's package layout and
versions; the code compiles with that distro's compiler and Qt; every runtime library resolves (`ldd`); the offscreen
tests and the QML load under that Qt; the six PNGs render, and how they compare byte for byte with `docs/shots`
(informative only: different Qt versions anti-alias differently).

It cannot prove: anything that needs a display, a compositor, a GPU or a session; packaging (`.deb`, `.rpm`,
Flatpak, AppImage) or distro-specific install paths.

## Check 2: desktops and compositors (what it proves)

| id | image | session | expected pill surface |
|---|---|---|---|
| `kde` | Arch + Plasma packages | `kwin_wayland --virtual` (real KWin, no plasmashell) | `layer-shell` |
| `gnome` | Fedora 44 | real `gnome-shell --headless --wayland --virtual-monitor 1920x1080` with its portals | `window` |
| `sway` | Debian 13 | `sway` on a headless wlroots output, `grim` for pixels | `layer-shell` |
| `x11` | Linux Mint 22.3 | Xvfb + `muffin` alone, and a full `cinnamon --replace` | `window` |

Each desktop runs twice, a fresh D-Bus session and compositor each time:

* **nohost**: nothing in the session implements a StatusNotifier tray host (KDE without plasmashell, stock GNOME, bare sway,
  muffin without a panel). It shows what the app does with no tray: it must still start, answer every CLI command
  and open the pill and panel.
* **host**: a tray host exists. Real where a container can run one: swaybar (sway), the Cinnamon panel with
  `xapp-sn-watcher` (x11). Elsewhere `container/tray-watcher.py`, a mock `org.kde.StatusNotifierWatcher` that
  checks the app registers an item and reads back its `Id`, `Status`, `Menu` and `IconPixmap` sizes. That mock draws
  nothing.

In each run the script starts the app and checks, with exact expectations: `--status` (`ok idle`), `--toggle`
(`ok recording`), the single `pill-surface:` line on stderr and its value, `--flag` (`ok flags=1`), `--status`
(`ok recording MM:SS flags=1`), `--panel`, `--copy`, `--toggle` (`ok stopped`), `--panel`, `--quit` (reply `ok`,
process exits 0), then `--status` (exit 2 and `reelbrief-desktop is not running`). Anything else the app prints on
stderr is listed as an issue (the contract says the pill line only). On Wayland it dumps `wayland-info` and
records whether `zwlr_layer_shell_v1` is offered. On X11 it records `_NET_WM_WINDOW_TYPE` and `_NET_WM_STATE` of the
app's windows. Grabs are taken with the pill alone and with the pill plus panel (`shots/<variant>-pill*.png`):
sway `grim`, KDE `spectacle`, GNOME the Shell's Screenshot D-Bus API (needs `--unsafe-mode`, which is only set to
allow the grab), X11 ImageMagick `import -window root`.

It proves: the code picks the right surface kind per desktop (XDG_CURRENT_DESKTOP rules, the Qt wayland/xcb
plugins, the layer-shell extension protocol actually offered by the real compositor), the control socket, the CLI and
exit codes work in a live Qt platform session, the app survives having no tray host and registers correctly with
one, the layout and placement look right next to a real panel (swaybar, Cinnamon) or a bare compositor.

## What a container run cannot prove

* **Real tray hosts' look and behaviour.** Plasma's system tray, GNOME's AppIndicator extension, waybar, KDE's
  hidden-icon rules are not running (only swaybar and Cinnamon are real). The mock watcher proves registration, not
  rendering, menus, click handling or theme-aware icon recolouring.
* **Real GPU drivers.** Builds and `ctest` are fully software (offscreen, software scene graph). The compositor
  containers get the host's `/dev/dri/renderD128` because KWin and mutter refuse to start without a render node, so
  the GPU stack seen by the app is the host's Mesa, not NVIDIA/AMD/Intel drivers of a user's distro, and certainly not
  fractional scaling, multi-monitor, HDR, or VRR.
* **GNOME extensions and GNOME's own focus/stacking policy** for an always-on-top request (the shell is real but
  nothing steals focus or presses keys), Wayland focus stealing prevention, `xdg-activation`.
* **Real input focus and hotkeys.** No seat, no keyboard or pointer: key-driven behaviour (panel closes on focus
  loss or Esc, hotkey flags, on-demand keyboard interactivity) and anything the user clicks are not exercised.
  Only the CLI drives the app.
* **KDE shell behaviour**: `plasmashell` is not started, so the panel's exclusive zone, the system tray and
  Plasma's activity handling are not seen. KWin itself is the real one.
* **Session services of a full login** (`systemd --user`, `gnome-session`, polkit, a real xdg-desktop-portal
  backend for the desktop, accounts, autostart, screen sharing portals, PipeWire). Where a service was needed
  to get the compositor up (`systemd-logind` alone for GNOME and Cinnamon, a bare system `dbus-daemon`) it is a
  stand-in. Missing portals produce `qt.qpa.services` stderr lines that a normal desktop would not.
* Packaging, installers, and anything about Windows. Windows is built by GitHub Actions, not here.

## Setup details worth knowing

* `kwin_wayland` carries file capabilities (`cap_sys_nice`) that a default container refuses to grant, so the script
  runs an uncapped copy of the binary.
* `gnome-shell` aborts at start-up without `org.freedesktop.login1`. `systemd-logind` runs without systemd as PID 1
  and gives a seat-less login manager, which is enough. Cinnamon needs the same.
* sway starts with `WLR_BACKENDS=headless WLR_RENDERER=pixman`, so the sway run uses no GPU at all.
* `XDG_CURRENT_DESKTOP` is set the way the real session sets it (`KDE`, `GNOME`, `sway`, `X-Cinnamon`) because the
  app decides layer-shell from it.
* To add a distro: create `images/<id>.Dockerfile`, add the id to `BUILD_IDS` in `run.sh` and to `BUILD_ORDER` in
  `report.py`. To add a desktop: an `images/<id>.Dockerfile` that is `FROM reelbrief-distro/<base>`, a case in
  `container/variant.sh`, and the id in `COMP_IDS` / `COMP_ORDER` / `BASE`.
