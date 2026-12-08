# Slint toolkit spike

Rust + Slint **1.19.1**, winit Wayland backend and FemtoVG renderer. This is a simulated recording workflow; it does not capture or upload anything. Both surfaces are ordinary frameless windows. Slint does not create native layer-shell surfaces, so the Hyprland behavior depends on runtime window rules.

## Build and run

From this directory, with Rust ≥1.95 and the sibling `toolkit-assets/fonts` directory available:

```sh
cargo build --locked --release -j 2
b=./target/release/reelbrief-slint
"$b"          # tray only; keep this instance running
```

Run `"$b" --panel`, `"$b" --toggle`, `"$b" --flag`, or `"$b" --quit` from another shell. These forward via `$XDG_RUNTIME_DIR/reelbrief-spike-slint.sock`; bind the first two recording commands to compositor shortcuts. A second bare launch opens the panel. The shortcut on the button is a hint, not an app-registered hotkey. Set `HYPRLAND_INSTANCE_SIGNATURE` to the current Hyprland instance if not inherited. Use `--quit` to disable the temporary rules and unregister the tray; no desktop config is edited.

Slint's `SystemTrayIcon` talks SNI through `ksni` internally. The app supplies RGBA pixmaps, a reactive menu and a left-click action. Copy AI Prompt uses arboard with Wayland data control. Slint's winit backend tracks the XDG Settings `color-scheme` key for `Palette`; panel body text uses the backend's system-font default. A separate portal reader handles `reduced-motion` (`1` disables the pulse); the local portal did not expose this key. Barlow Condensed and JetBrains Mono are embedded from the shared OFL assets; no fonts are installed.

## Measurements

Hyprland 0.57.2, Linux x86-64, 1.6 scale. The main session was locked during final captures, so the measurement run and cropped screenshots used an isolated nested Hyprland session at the same scale, with SNI registration on the real desktop's watcher. These are indicative of this run, not bare-compositor benchmarks. The measured binary is the winit build used for the captures, from before removing the optional layer-shell experiment and its unused UI hooks.

| Metric | Slint result |
|---|---|
| Clean release build time | Not measured end-to-end. The first cold `-j 2` invocation spent ~189 s building dependencies before a local compile error; the warm fix/relink took ~58 s. Shared machine, other builds running. |
| Stripped binary | 15,559,280 B (14.84 MiB); release `strip = true`, `opt-level = "s"`, ThinLTO. |
| Dynamic dependencies | 13 `ldd` entries including vDSO and loader (11 DSOs): Fontconfig, FreeType, expat, PNG/zlib, Brotli, glibc, libgcc, libm, bzip2. Wayland/EGL and the graphics driver may be loaded dynamically and are not counted by `ldd`. |
| Startup to tray | Median **69.3 ms**, runs 69.3/67.7/71.6 ms. Timed from spawn to the app's service appearing in SNI `RegisteredStatusNotifierItems` (5 ms polling interval plus D-Bus process launch); not time-to-first-painted tray pixel. |
| Tray-only RSS | 16,488 KiB (16.1 MiB), `/proc/PID/status`, after registration. |
| Pulsing pill RSS | 71,844 KiB (70.2 MiB), same process, no panel mapped. |
| Pulsing pill CPU | **2.4% of one core**, process user+system ticks over 5 s, excludes compositor/GPU. |
| Source lines | 880 physical lines, Rust + build script + `.slint`, excluding generated code, manifests and assets. |
| Direct / total Cargo dependencies | **4 / 365** distinct crate versions for Linux x86-64, including build dependencies and excluding self (`cargo tree --target x86_64-unknown-linux-gnu -e normal,build`). |
| Fractional scaling | Crops are 352×102 physical px for 220×64 logical, and 544×672 for 340×420. The timer and body text look clean at image size; the pill edge is antialiased with a little softness, not visibly double-scaled in the final crops. An earlier remap showed clipped/oversized panel content; remapping/scaling remains a risk. |
| Keyboard / screen reader | Winit's default accessibility feature uses AccessKit; its Unix bridge exposes AT-SPI (not tested with Orca). The custom buttons and radio cards have role, label and action metadata. Escape is handled by the panel's FocusScope; Tab navigation between hand-drawn controls is not implemented. The pill is deliberately non-focusable on Hyprland. |

## Results and trade-offs

- Confirmed SNI registration, `Activate` mapping the panel, dbusmenu labels in recording state, socket start/flag/quit, both client sizes and placement, red recording state, ticking timer and visible flag count, and the locked-mode note. The pill did not take focus when mapped with the Hyprland rule. Clipboard paste, direct mouse activation of every action, Escape/focus-loss dismissal across repeated opens, live appearance changes and assistive technology were not independently verified.
- The Hyprland rules float and pin both windows; the pill is bottom-centred with a 16 px margin and `no_focus`, and the panel's top-right offset clears this machine's right-side bar. The panel offset isn't derived from the compositor's reserved area. Omarchy's `hyprbars` needed its own `hyprbars:no_bar` rule to suppress compositor-added chrome. Without these rules an xdg-toplevel cannot demand placement or top stacking on Wayland; pinning is not a true overlay and is not guaranteed above fullscreen or layer surfaces. There is no layer namespace; the window app ID is `reelbrief-slint`.
- The pill's **window** rule uses `no_screen_share = true` rather than the layer rule. The compositor answered `ok`; a targeted grim crop came out black until capture exclusion was explicitly disabled. No screen recording was made. Set `RB_SHOT=1` before the primary launch to omit the exclusion for screenshots; never use that setting for capture privacy testing.
- [layer-shika 0.3.1](https://crates.io/crates/layer-shika) is a community path to wlr-layer-shell, not an extension to stock winit: it uses its own Wayland/calloop platform and runtime Slint interpreter. The experimental adapter built, but did not complete a mapped overlay test (the first run rejected the interpreter's edition diagnostic). Its APIs also do not give the app a simple hot show/hide lifecycle alongside the stock tray backend, and the crate is AGPL-3.0-or-later. [Ferrokey's permissively licensed surface crate](https://crates.io/crates/ferrokey-surface) also exists, but its current Wayland surface is built around its own OSK namespace, anchor and keyboard policy; not a drop-in overlay backend. Neither backend is shipped here.
- **Style:** Fluent dark was the one rendered and inspected. It reads like a restrained custom desktop panel, not a native Omarchy widget. The main cards and key are custom, so the selected Slint style contributes primarily palette and text defaults, not shell-native controls. `RB_STYLE=cupertino` or `RB_STYLE=material` at build time selects the other stock styles; those were not built or visually compared. No measured style winner beyond Fluent being a reasonable baseline.
- **Portability:** On KDE Wayland the tray should work with SNI, but reliable overlay placement needs a layer-shell adapter or a KWin rule. GNOME Wayland needs its AppIndicator extension for SNI and does not offer wlr-layer-shell by default; use a normal undecorated panel and accept compositor placement limitations for the pill. On X11, EWMH window level and explicit positioning are available, but the tray still needs an SNI host/bridge (not legacy XEmbed support). On Windows, reuse the `.slint` UI and Slint's native `Shell_NotifyIcon` tray; replace the Unix socket with a named pipe and the Hyprland glue with a non-activating topmost HWND positioned in the monitor work area. Apply `WDA_EXCLUDEFROMCAPTURE` to that own-process top-level HWND on supported Windows 10/11. Use Segoe UI and optionally Bahnschrift on Windows, keeping the bundled fonts as fallback. None of these ports was run.
- **Licence:** Slint's [Royalty-free 2.0 terms](https://github.com/slint-ui/slint/blob/master/LICENSES/LicenseRef-Slint-Royalty-free-2.0.md) permit proprietary desktop distribution with attribution: make the `AboutSlint` widget accessible from the top-level menu in About (or show it on the splash screen if there is no About screen), **or** place the Slint badge on a readily discoverable public page, preferably the download page. Keep the source notices; the licence excludes embedded use, standalone redistribution, and distribution of apps exposing Slint APIs. The internal spike does not add attribution UI; pick a compliant attribution route or a different licence before distribution.

**Verdict:** Slint is a strong candidate for a consistent custom look and a shared Windows UI/tray. The native tray and declarative capsule are small integration wins. It is not the lowest-maintenance choice if a compositor-native Linux pill, native-feeling controls, and strong keyboard accessibility are priorities: Wayland overlay behavior is the main gap, and desktop-specific window rules or a separate backend erase some of the portability benefit.

## Screenshots

Cropped only to the ReelBrief surface geometry from `hyprctl clients -j`, captured with `grim -g` at 1.6 scale:

- [Recording pill and flag badge](shots/pill-recording.png)
- [Fluent panel, idle](shots/panel-fluent-dark.png)
- [Fluent panel, recording / locked modes](shots/panel-fluent-dark-recording.png)
