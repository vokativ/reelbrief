# Linux recorder spike

Throw-away probe + tests for the ReelBrief Linux recorder. One re-runnable script, one machine-readable
result per machine. First machine: **Omarchy** (Arch, Hyprland, xdg-desktop-portal-hyprland, PipeWire).

```
/usr/bin/python3 spikes/linux-recorder/recorder_spike.py all            # everything that applies here
/usr/bin/python3 spikes/linux-recorder/recorder_spike.py t0 t1          # a subset
/usr/bin/python3 spikes/linux-recorder/recorder_spike.py all --out spikes/linux-recorder/results/<name>.json
```

* Use the **system** python (needs PyGObject + Gst + Gio). On Omarchy the mise python on `PATH` has none of them.
* Each test detects what exists and records `skipped: <why>` otherwise, so the same command is meant for GNOME,
  KDE and Mint VMs (t4 is Hyprland-only; t1/t2 need `gpu-screen-recorder`; t3/t5 need a Wayland portal).
* `all` opens the share picker **twice** (t2, t3; t4 reuses t3's token) and fires
  `notify-send -a ReelBrief "ReelBrief test" "Please pick your screen in the share dialog"` first (90 s allowed).
  `--no-picker` skips t2-t4.
* Recordings live only in `$XDG_RUNTIME_DIR/reelbrief-spike/` (mode 0700) and are deleted at exit. The only images
  written are crops of the test window's own rectangle (`results/pill-*.png`).
* Side effects, all undone at exit: a `org.freedesktop.ScreenSaver` inhibit for the run, screencast grants
  created in the portal permission store (deleted), a throw-away
  `~/.local/share/applications/dev.reelbrief.spike.desktop` during t5, Hyprland rules/binds added with
  `hyprctl eval` (disabled/unbound). **Not undoable:** xdph keeps `dev.reelbrief.spike:toggle` / `:flag` in
  `hyprctl globalshortcuts` until it restarts (inert).
* Results: `results/omarchy-2026-12-07.json` (raw numbers), `results/pill-*.png` (t4 evidence).

Machine under test: Omarchy, kernel 7.3.6, **Hyprland 0.57.2** (not 0.56.2), xdg-desktop-portal 1.22.1,
xdg-desktop-portal-hyprland 1.5.0, PipeWire 1.6.12, GStreamer 1.28.9, ffmpeg 9.1, gpu-screen-recorder 6.2.0,
Intel Panther Lake (xe), one 2880x1800 @ 60 Hz panel at scale 1.6, 8 cores. CPU numbers are "% of one core".

## Findings

| Test | Result | Numbers | Implication for ReelBrief |
|---|---|---|---|
| **T0** environment | Wayland/Hyprland. ScreenCast portal v6, source types monitor+window+virtual, cursor modes hidden+embedded (no metadata). GlobalShortcuts v1. SNI watcher `org.kde.StatusNotifierWatcher` present (quickshell); notification daemon = quickshell (spec 1.2, actions+body-markup). GStreamer: `vp8enc vp9enc webmmux matroskamux mp4mux qtmux opusenc pipewiresrc pulsesrc audiomixer` yes; `x264enc openh264enc vah264enc vah264lpenc nvh264enc av1enc svtav1enc avenc_aac` no. ffmpeg: libx264, h264_vaapi, libvpx(-vp9), libsvtav1, libopus, aac present. | `gst-plugins-bad` (va plugin) and `gst-plugins-ugly` (x264) exist in Arch repos but are not installed. | Tray icon is possible (SNI). Notifications may offer actions. Without extra packages our own path can only do VP8/VP9 + Opus in WebM. |
| **T1** gsr monitor, no picker (`-w eDP-1`) | Works, no prompt. H.264 High, 2880x1800, CFR 30 fps, yuv420p. | Launch to first frame **0.43-0.65 s**. Stop on SIGINT **0.10-0.19 s**, clean exit. CPU (gsr + gsr-kms-server): **15-20 %** with audio, **5-7 %** video only. Animated screen 4.4 MB / 5 s, idle desktop 0.4-0.5 MB / 4 s. | Best path on Omarchy: cheap, fast start, hardware encode. |
| T1 audio | `-a default_input -a default_output` gives 2 AAC tracks (named "Devices: Default input" / "Default output"); `-a "default_input\|default_output"` gives one merged track. | A 440 Hz test tone at low volume read -43 dB on the output track (it is silent otherwise: -91 dB), mic -25..-55 dB depending on the room. Audio starts at 0.0066 s, video at 0.0 s (A/V aligned). | Separate tracks are more useful for transcription (mic vs system) but most players only play track 1 (Omarchy merges for that reason). Keep separate tracks in the capture, derive a merged track for playback. |
| T1 crash safety | SIGKILL of gsr: **both** containers stay openable (hybrid-fragmented mp4 thanks to ffmpeg >= 8.1; mkv). Both lose the tail: data is flushed in ~1 MiB chunks. | Of ~120 frames in a 4 s clip: mkv kept **83-112**, mp4 kept **34-61**. File on disk after kill 256 KiB-3.4 MiB. `gsr-kms-server` exits with its parent (checked). | Record to `.mkv`, remux to `.mp4` with `ffmpeg -c copy` after a clean stop. Static desktops make the loss window long (low bitrate). |
| T1 start time | `-write-first-frame-ts yes` writes `<file>.ts` with `monotonic_us realtime_us` of the first frame. | e.g. `first_frame_wall_epoch_s` in JSON. | Exact wall-clock start of the video for free; use it as the session anchor (flag times, transcript offsets). |
| **T1 pitfall A** `no_new_privs` | If the recorder's parent has `NoNewPrivs=1` (this agent's sandbox, Flatpak/Snap, some terminals) the kernel ignores `gsr-kms-server`'s file capability: capture comes out **black**, gsr logs `kms server error: drmfb handle is NULL` / `no drm found, capture will fail` and still writes a valid, tiny file. | `/proc/<kms-server>/status`: `CapPrm 0`, `NoNewPrivs 1`. Started through `systemd-run --user` instead, the same command captured real frames. | ReelBrief must (1) not trust `getcap` alone, (2) detect `NoNewPrivs` (and/or scan gsr stderr for `drmfb handle is NULL`) and (3) fall back to `-w portal`. The Flatpak build can never use KMS capture. The script launches gsr via `systemd-run --user` when it detects NNP. |
| **T1 pitfall B** flaky monitor enumeration | `gpu-screen-recorder -w eDP-1` / `--list-monitors` / `--list-capture-options` sometimes failed with `display "eDP-1" not found, expected one of: "screen"` or listed no monitor, then worked a second later. | Seen ~5 times in dev runs (2 clip launches, 3 listings); **0 times** in the final run, which held an idle inhibit. Retry after 1 s fixed it every time. [INFERENCE] all dev occurrences were while the machine sat idle (Omarchy screensaver active); not confirmed. | Wrap the launch: up to 3 attempts, then fall back to portal. Do not pre-validate against `--list-monitors`. Hold an idle inhibit while recording. |
| **T2** gsr `-w portal` + restore | First run shows the picker (user clicked), `-portal-session-token-filepath` file written (22 bytes). **Second run: no picker.** | First run 5.8-7.9 s (human time). Second run first frame **0.56-0.59 s**, picker process never seen. CPU 13-14 %. | gsr's portal mode is a fully usable second path with silent restore. Keep the token file in ReelBrief's own state dir (not gsr's default). |
| **T3** own path: Gio D-Bus portal -> PipeWire -> GStreamer VP8/WebM | Works end to end. `persist_mode=2`, `types=3`, `cursor_mode=embedded`. First run: picker; later runs with the saved `restore_token`: **no picker**, token stays stable (not rotated) on restore. Stream props: `source_type 1`, `mapping_id eDP-1`, `size [2880,1800]` (**physical** px), `position [0,0]`. Source caps BGRA, `framerate 0/1 max 120/1`, system memory. | Session open with token **0.22-0.29 s** (Create 0.07 + Select 0.08-0.13 + Start 0.07); first video buffer **0.17-0.28 s** after PLAYING. In the picker run the picker blocks **SelectSources** (25 s), not Start. | The restore-token flow is solid. The picker is shown during `SelectSources`, so the "waiting for your click" UI must hang off that call. |
| T3 CPU, native 2880x1800 | VP8 realtime (`cpu-used=8`, 4 threads, CBR) | **30 fps: 155-160 %**; 15 fps: 141 %. 1920x1200: 30 fps 136 %, 15 fps **107 %**; VP9 1920x1200 15 fps **100 %**. Hyprland +12-17 %, pipewire +2 %. Profile: BGRA->I420 `videoconvert` alone is ~80 %, VP8 adds 70-90 %. | Software encode costs 1-1.6 cores - far above gsr's 15 %. At native 30 fps the encoder cannot keep up: EOS drain **2.0-2.9 s** (backlog), at 15 fps **0.13-0.24 s**. If the GStreamer path is a fallback, default it to **<=1920 wide, 15 fps** (plenty for an AI brief) and mention `gst-plugins-bad` (vah264enc/vapostproc) as the upgrade. |
| T3 container | Valid WebM: VP8 + one stereo Opus track (mix of mic and system). Sizes 1.4-3.1 MB / 6 s. | Measured fps 30.0 / 15.0 (videorate makes it CFR). | Fine as input to the brief pipeline. |
| T3 start time | Force the system clock (`pipeline.use_clock(Gst.SystemClock.obtain())`; otherwise pulsesrc provides its own audio clock that has no fixed relation to wall time). Then `base_time + first PTS` = CLOCK_MONOTONIC at capture, and wall = that + (CLOCK_REALTIME - CLOCK_MONOTONIC). Buffer age at the probe: 0.1-1 ms. | The matroska `creation_time` tag (muxer's start) matched the first video capture time within **0.07 ms to 31 ms** across runs. | Take the anchor from a pad probe on the first video buffer and write it in a sidecar JSON; `creation_time` is a good cross-check, not a guarantee. |
| T3 A/V offset | **webmmux/matroskamux drops per-track start offsets** (verified with a synthetic 500 ms audio delay: audio still starts at 0.0). Real first-buffer offsets audio-minus-video were **-52 ms .. +23 ms**. | ffprobe shows video 0.0 / audio -0.007 (Opus pre-skip) in every run. | Store `first_<source>_minus_first_video_ms` in the sidecar and correct in post, or align by dropping early audio buffers. <=0.1 s is below what the brief needs. |
| T3 static-screen behaviour | Portal frames are **damage driven**. With an idle screen `pipewiresrc` delivered no first frame for >20 s (and no frames at all while the screensaver ran). `keepalive-time=500` resends the last frame after the first one only. | 12-30 source fps while active; 0 when idle. | The recorder must not treat "no first frame" as failure for ~a few seconds, and the pill's running clock (which repaints) conveniently also wakes the stream. |
| **Idle** | Omarchy's idle service starts the screensaver after **150 s** and locks after **300 s** without input; apps can hold `org.freedesktop.ScreenSaver.Inhibit` to stop it (the script holds one for the whole run). [INFERENCE] the solid-black t4 crops and the missing first portal frame in a dev run were that screensaver (it is a fullscreen window), which is why the script now refuses to run t4 when a fullscreen/screensaver client is present. | | ReelBrief must hold a ScreenSaver inhibit for the duration of a recording. |
| **T4** hide the pill (Hyprland `no_screen_share`) | **Expectation confirmed.** KMS (gsr `-w monitor`) **ignores** it: pill stays fully visible. Portal capture **honours** it: pill is replaced by a solid black rectangle (not by what is behind), applied live to an already-mapped surface. Works for a layer-shell surface and for a normal floating window. | KMS crop: 91 % magenta before and after the rule. Portal crop: 91 % magenta before, **100 % black** after. Frames kept flowing at ~20/s after the rule. | A hidden pill is possible **only with portal capture**. With gsr KMS capture the pill is in the video: either place it outside the recorded area (region capture), accept it, or switch to portal capture on compositors that support the hiding. Another reason to keep portal as the preferred path if "no pill in video" is a hard requirement. |
| T4 how | Layer: `hl.layer_rule({ name = "x", match = { namespace = "reelbrief-pill" }, no_screen_share = true })`. Window: `hl.window_rule({ name = "x", match = { class = "<app-id>" }, no_screen_share = true })`. Per-window runtime: `hl.dispatch(hl.dsp.window.set_prop({ window = "address:0x..", prop = "no_screen_share", value = "1" }))`. All via `hyprctl eval '<lua>'`; undo a named rule with `{ name = "x", enabled = false }`. | `hyprctl setprop ...` returns `unknown request` on 0.57. `set_prop` rejects boolean `true` (needs the string `"1"`). Rule replies `ok`. | Ship a rule snippet for users (permanent Lua line in `~/.config/hypr`) or apply at runtime through `hyprctl eval` from the app. |
| **T5** GlobalShortcuts | `CreateSession` from a plain process fails: **`NotAllowed: An app id is required`**. Works after `org.freedesktop.host.portal.Registry.Register("<app-id>", {})` (object path `/org/freedesktop/portal/desktop`, must be called before any other portal call, **needs an installed `<app-id>.desktop`**, else `App info not found`) and also when the process runs inside a systemd scope named `app-<app-id>-<n>.scope`. `BindShortcuts` -> response 0 for `toggle` and `flag`; **xdph ignores `preferred_trigger`** (`trigger_description` empty): the user binds the key in Hyprland. | Bind 0.045 s. `hyprctl globalshortcuts` lists `dev.reelbrief.spike:toggle -> <description>`. Triggering the global shortcut delivered `Activated(session, "toggle", timestamp, {})` to the app. Entries stay listed after `Session.Close`. | Ship a `.desktop` file named after the app id and call `Registry.Register` first (or launch via a `app-<id>-N.scope`). Tell users which line to add (below). Show "no key bound yet" in the UI because the portal will not tell us. |

### The exact line a user adds to `~/.config/hypr/bindings.lua` (Omarchy)

```lua
o.bind("CTRL + SHIFT + 9", "ReelBrief: toggle recording", hl.dsp.global("<app-id>:toggle"))
o.bind("CTRL + SHIFT + 8", "ReelBrief: drop a flag",      hl.dsp.global("<app-id>:flag"))
```

`<app-id>` is what `hyprctl globalshortcuts` prints left of the colon (the spike used `dev.reelbrief.spike`).
Plain Hyprland: `hl.bind("CTRL + SHIFT + 9", hl.dsp.global("<app-id>:toggle"))`. Verified at runtime: both binds
appear in `hyprctl binds` as `HL.Dispatcher(global)` and unbind cleanly. `CTRL+SHIFT+8/9` is not bound by Omarchy's
defaults (they use `SUPER+CTRL+8/9` for bar panels). `hyprctl dispatch global ...` no longer works in the Lua era;
to simulate a key press use `hyprctl eval 'hl.dispatch(hl.dsp.global("<app-id>:toggle"))'`.

## Exact working commands

### gpu-screen-recorder (monitor, no picker)

```sh
# one merged audio track (mic + system), AAC, mp4
gpu-screen-recorder -w eDP-1 -a 'default_input|default_output' -ac aac \
  -f 30 -k h264 -fm cfr -q medium -write-first-frame-ts yes -o out.mp4
# two audio tracks (mic, system), crash-tolerant mkv (Opus is the default for mkv/mp4; aac is the mp4-friendly choice)
gpu-screen-recorder -w eDP-1 -a default_input -a default_output \
  -f 30 -k h264 -fm cfr -q medium -write-first-frame-ts yes -o out.mkv
# stop cleanly
kill -INT <pid>        # exits in ~0.15 s; out.mkv.ts / out.mp4.ts hold "monotonic_us realtime_us"
```

Start it so it does not inherit `no_new_privs` (needed only when ReelBrief itself runs sandboxed / NNP; this is
what the spike does automatically):

```sh
systemd-run --user --quiet --collect --unit=reelbrief-rec-$$ -p KillMode=process \
  -p StandardError=append:/path/rec.log --setenv=WAYLAND_DISPLAY="$WAYLAND_DISPLAY" \
  gpu-screen-recorder -w eDP-1 ...   # then: systemctl --user show -p MainPID --value reelbrief-rec-$$
```

### gpu-screen-recorder (portal, silent restore)

```sh
gpu-screen-recorder -w portal -restore-portal-session yes \
  -portal-session-token-filepath "$STATE/gsr_restore_token" \
  -a 'default_input|default_output' -ac aac -f 30 -k h264 -fm cfr -q medium \
  -write-first-frame-ts yes -o out.mp4
# 1st run: picker (user clicks). Later runs: no picker, first frame in ~0.6 s.
```

### Own path: portal -> PipeWire -> GStreamer (WebM)

D-Bus sequence (Gio, see `ScreenCastSession.open` in the script; every call is Request/Response, subscribe to
`Response` on `/org/freedesktop/portal/desktop/request/<sender>/<handle_token>` **before** calling):

1. `ScreenCast.CreateSession({handle_token, session_handle_token})` -> `session_handle`
2. `ScreenCast.SelectSources(session, {handle_token, types: u 3, multiple: b false, cursor_mode: u 2 (if AvailableCursorModes & 2), persist_mode: u 2, restore_token: s <file>})` (the picker shows here on first use)
3. `ScreenCast.Start(session, "", {handle_token})` -> `streams[0] = (node_id, {size, position, source_type, mapping_id})`, `restore_token`; write it back to the file
4. `ScreenCast.OpenPipeWireRemote(session, {})` -> fd (use `call_with_unix_fd_list_sync`, `fd_list.get(0)`)

Pipeline (video 1920x1200 @ 15 fps; native 30 fps variant in brackets):

```
webmmux name=mux ! filesink location=out.webm
pipewiresrc name=vsrc fd=<portal fd> path=<node id> do-timestamp=true keepalive-time=500 !
  queue max-size-buffers=3 leaky=downstream ! videorate ! video/x-raw,framerate=15/1 !   [30/1]
  videoscale ! video/x-raw,width=1920,height=1200 !                                       [drop this line for native]
  videoconvert ! video/x-raw,format=I420 !
  vp8enc deadline=1 cpu-used=8 threads=4 end-usage=cbr target-bitrate=3000000 keyframe-max-dist=30 lag-in-frames=0 ! queue ! mux.
audiomixer name=mix ! audio/x-raw,rate=48000,channels=2 ! audioconvert ! opusenc bitrate=96000 ! queue ! mux.
pulsesrc name=asrc_mic device=<default source> do-timestamp=true ! audio/x-raw,rate=48000,channels=2 ! audioconvert ! audioresample ! queue ! mix.
pulsesrc name=asrc_sys device=<default sink>.monitor do-timestamp=true ! audio/x-raw,rate=48000,channels=2 ! audioconvert ! audioresample ! queue ! mix.
```

* `pactl get-default-source` / `pactl get-default-sink` (+ `.monitor`) give the device names.
* Give `videoscale` both width **and** height; a width-only caps filter keeps the native height and distorts.
* Call `pipeline.use_clock(Gst.SystemClock.obtain())` before `PLAYING` (exact start time, see table).
* Stop with `pipeline.send_event(Gst.Event.new_eos())`, wait for `EOS` on the bus (<= 15 s at 30 fps native, 0.2 s at
  15 fps), then `NULL`. VP9 swap: `vp9enc deadline=1 cpu-used=8 threads=4 end-usage=cbr row-mt=true target-bitrate=3000000 keyframe-max-dist=30 lag-in-frames=0` (100 % CPU at 1920x1200/15 fps).

## What was not possible / caveats

* No H.264 in GStreamer on this box, so the `mp4mux` path was not exercised; WebM is the only own-path container.
* T0 `gsr --list-monitors` is flaky (see pitfall B); T0 retries up to 4 times.
* The hidden-pill result was measured on Hyprland only; GNOME/KDE/Mint equivalents (none expected to exist) are for
  the VM runs.
* The user was working during t3/t4, so source fps (12-30) reflects an active desktop; an idle desktop produces
  almost no frames (see static-screen row).
* Numbers are from one run on one laptop; treat <20 % differences as noise.
