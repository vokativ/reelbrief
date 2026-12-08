# ReelBrief — iced spike

Iced 0.14.0 widgets with the tiny-skia renderer, `iced_layershell` 0.19.1 for both Wayland surfaces, and `ksni` 0.3.8 for a pure D-Bus status notifier. This exercises recording UI state, not capture, transcription, or storage.

## Build and run

On a Wayland compositor with `zwlr_layer_shell_v1`, use the checked-in lockfile:

```sh
cd spikes/toolkit-iced
. "$HOME/.cargo/env"
cargo build --release --locked -j 2

# Hyprland: resolve the live instance for this Wayland socket if needed.
export HYPRLAND_INSTANCE_SIGNATURE="$(hyprctl instances -j | jq -r \
  --arg socket "$WAYLAND_DISPLAY" '.[] | select(.wl_socket == $socket) | .instance')"

bin=target/release/reelbrief-iced
"$bin" &                 # start tray-only
"$bin" --panel            # toggle panel (or use tray left click)
"$bin" --toggle           # toggle recording
"$bin" --flag             # flag while recording
"$bin" --quit
```

The command socket is `$XDG_RUNTIME_DIR/reelbrief-spike-iced.sock`. The shortcut hint is `Ctrl ⇧ 9`; bind the compositor shortcut to `--toggle` for global use. In a focused panel, arrows select a mode and Enter or `Ctrl ⇧ 9` toggles recording. Escape and loss of keyboard focus dismiss the panel. Hyprland did not give the on-demand panel keyboard focus on map in this run; the panel must first take focus for those dismissal paths to apply. `REELBRIEF_REDUCE_MOTION=1` forces the dot to stay steady. Otherwise it honors the portal's published GNOME accessibility/animation preferences when available; the colour scheme uses the standard appearance portal. The system UI font is chosen at startup from the desktop's portal font setting (iced's sans-serif default if unavailable). Barlow Condensed and JetBrains Mono are embedded from the shared OFL assets.

## Measurements

Arch/Hyprland 0.57.2, Wayland, Intel graphics; live output during the final run was DP-1 at 3840×2160 and 1.6 scale. Release profile includes thin LTO and stripping. Build contention varied; treat timing as indicative.

| Metric | Result |
|---|---|
| Clean release build, `--locked -j 2` in an empty target dir | **134.7 s** wall, cached crate downloads |
| Stripped ELF | **9,579,104 bytes** (9.14 MiB), including fonts |
| `ldd` | **5 entries** including vDSO and loader; `libc`, `libm`, `libgcc_s`. Wayland/xkbcommon can load dynamically and are not counted by `ldd`. No GTK or Qt. |
| Launch to tray registration | **28.06 ms** median of five (27.10–30.53 ms); first appearance in `RegisteredStatusNotifierItems`, polled via D-Bus, not a bar-paint timestamp |
| Tray-only idle RSS | **10,836 KiB** (`VmRSS`, no mapped surfaces) |
| Recording pill RSS | **18,348 KiB** (`VmRSS`, panel closed) |
| Pill CPU while pulsing | **1.33% of one core**, process user + system ticks over 6 s, ~30 Hz animation subscription |
| Source lines | **1,098** physical Rust lines including blanks/comments, no generated code |
| Cargo dependencies | **7 direct, 210 unique runtime/normal including direct**; **217** when including build edges, excluding this crate, for the host dependency graph |
| Fractional scale | Layer shell negotiated `wp_fractional_scale_v1` at 192/120 and set a logical viewport. An early WGPU-rendered crop at 1.6 showed a clean capsule and legible timer; final tiny-skia sharpness and both final screenshots were **not verified**. |
| Keyboard and screen reader | Panel has explicit keyboard commands; pill intentionally cannot take focus. No AT-SPI bridge evident in the iced 0.14 / iced_layershell widget stack. Tray keyboard/accessibility follows the host. |

### Verified and not verified

- SNI registered and `Activate` mapped the panel. Both initial `--panel` and a second launch were exercised. Panel was 340×420 logical, top-right beside the current right-side bar (exclusive zone 0 also respects a top bar).
- IPC toggle mapped and removed a 220×64 layer-3 overlay named `reelbrief-pill`, centred with 16 logical px at the bottom. The Wayland trace showed keyboard interactivity `None`. Both surfaces could coexist in the same process; closing either left the other and the tray operational.
- Queried the D-Bus menu in both states: Start/Stop changes and Flag enables only while recording. Exercised Flag via both SNI and IPC, Start/Stop via both SNI and IPC, and verified the Copy AI Prompt clipboard content with no window mapped. Quit removed the socket, surfaces and SNI registration. The final count badge, pointer interactions, live theme switching and focus-loss dismissal were not visually verified.
- Hyprland returned `ok` for the runtime `no_screen_share` rule and for disabling it at exit. No recording was made. `grim` once captured the early pill, but later PID-scoped crops were background-only with the rule disabled on both WGPU and tiny-skia after a display-power transition. The original PNG was overwritten during those attempts; no usable PNG is retained in `shots/`. Do not treat the final visuals as verified.

## Architecture and portability

- **One persistent process and one GUI runtime** on Hyprland: the `iced_layershell` daemon starts with no surfaces and opens both by window ID. Both views read the same `App` (recording clock, flag count and mode); tray callbacks, IPC and the portal deliver messages into its update loop. There is no winit event loop alongside it, despite `iced_winit` being a dependency of the top-level iced crate. A short-lived Tokio executor reads settings at boot; the daemon's Tokio executor runs subscriptions and D-Bus afterwards.
- **Layer-shell Wayland (Hyprland/KDE):** the pill is an overlay independent of panel keyboard focus, and the panel reserves no space. KWin needs its own capture-exclusion investigation; the explicit exclusion in this spike is Hyprland-only. The tray needs an SNI host.
- **GNOME/other Wayland and X11:** use an alternate iced/winit daemon to host the same views and recording model. Use undecorated windows and request always-on-top for the pill. Stock GNOME Wayland doesn't expose portable client-side positioning/stacking guarantees for normal windows and typically needs an AppIndicator extension for SNI. On X11, use work-area geometry, EWMH above/skip-taskbar hints and non-focusable window hints, subject to the window manager; no general capture exclusion. Replace the Wayland-specific clipboard client there.
- **Windows:** retain the views and update logic behind an iced/winit daemon. Replace ksni with a Win32 notification-area item, Unix socket with a user-scoped named pipe, and clipboard/settings with Win32 equivalents. Use a frameless topmost non-activating window (`WS_EX_NOACTIVATE`) and `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)` on the owned top-level `HWND` where supported. Use Segoe UI body text and Bahnschrift timer. None of these alternate backends were built in this spike.

## Verdict

Rust state sharing is straightforward and the tray-only footprint is modest. Iced does not look native automatically: the cards, colour palette, keyboard paths, and shell integration are app code, and the missing accessible widget tree is a substantial risk. `iced_layershell` also pulled an incompatible `winit-core` prerelease in fresh resolution: 0.31.0-beta.4 breaks an exhaustive `NativeKeyCode` match in `iced_exdevtools` 0.19.1. The lockfile uses `winit-common` and `winit-core` 0.31.0-beta.2. Keep iced in consideration if a Rust-first, custom-rendered surface matters more than native appearance and accessibility; otherwise the per-desktop integration and version maintenance weigh against it.
