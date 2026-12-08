#!/usr/bin/python3
"""ReelBrief Linux recorder spike: a re-runnable probe plus tests.

Run with the SYSTEM python (it needs PyGObject + Gst + Gio):

    /usr/bin/python3 recorder_spike.py t0              # environment facts only
    /usr/bin/python3 recorder_spike.py all             # everything that applies here
    /usr/bin/python3 recorder_spike.py t1 t3 --out results/mybox.json

Tests (each one detects what exists and records "skipped: <why>" otherwise):

    t0  environment facts (session, compositor, monitors, portal, encoders, ...)
    t1  gpu-screen-recorder monitor capture (no picker)
    t2  gpu-screen-recorder portal capture with restore token (picker once)
    t3  own path: portal ScreenCast over Gio D-Bus -> PipeWire -> GStreamer -> WebM
    t4  hiding the recording pill (Hyprland no_screen_share)  [Hyprland only]
    t5  GlobalShortcuts portal (CreateSession + BindShortcuts)

Rules the script keeps (see README): recordings only under
$XDG_RUNTIME_DIR/reelbrief-spike/ (mode 0700), deleted at exit; images are only
ever crops of the test window's own rectangle; every spawned process is killed;
no config file is edited.  Anything that can open the portal share picker first
fires a desktop notification and waits up to 90 s for a click.

Side effects that are undone at exit: an org.freedesktop.ScreenSaver inhibit is held for the run (so the idle
screensaver/lock cannot blank a capture), screencast grants created in the portal permission store are deleted,
a throw-away ~/.local/share/applications/dev.reelbrief.spike.desktop exists only during t5, and Hyprland
rules/binds added through `hyprctl eval` are disabled/unbound again.  Not undoable: xdph keeps the two t5
shortcut names in `hyprctl globalshortcuts` until it restarts.
Dev knob: SPIKE_REUSE_TOKENS=1 keeps the restore token from a previous --keep-tokens run (skips the picker).
"""
from __future__ import annotations

import argparse
import atexit
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
RUNTIME = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}")
RUNDIR = RUNTIME / "reelbrief-spike"
TOKENS = RUNDIR / "tokens"
PICKER_WAIT = 90  # seconds the user gets to click in the share dialog
PILL_APP_ID = "dev.reelbrief.spike.pill"
PILL_NAMESPACE = "reelbrief-spike-pill"
SHORTCUT_APP_ID = "dev.reelbrief.spike"
CLK = os.sysconf("SC_CLK_TCK")

RESULTS: dict = {}
SPAWNED: list[subprocess.Popen] = []


# --------------------------------------------------------------------------
# generic helpers
# --------------------------------------------------------------------------
def log(*a):
    print(*a, file=sys.stderr, flush=True)


def run(cmd, timeout=30, env=None, check=False):
    """Run a command, return (rc, stdout, stderr); never raises on failure."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)
        if check and p.returncode:
            raise RuntimeError(f"{cmd}: {p.stderr.strip()}")
        return p.returncode, p.stdout, p.stderr
    except FileNotFoundError:
        return 127, "", f"{cmd[0]}: not found"
    except subprocess.TimeoutExpired as e:
        return 124, (e.stdout or b"").decode() if isinstance(e.stdout, bytes) else (e.stdout or ""), "timeout"


def spawn(cmd, **kw) -> subprocess.Popen:
    p = subprocess.Popen(cmd, **kw)
    SPAWNED.append(p)
    return p


def no_new_privs():
    """True when this process (hence every child) has no_new_privs set, which makes the kernel ignore
    file capabilities: gsr-kms-server then loses cap_sys_admin and KMS capture comes out black."""
    try:
        return "NoNewPrivs:\t1" in Path("/proc/self/status").read_text()
    except Exception:
        return False


class LaunchedProc:
    """Popen-like handle. Normally a plain child; when we are under no_new_privs (sandboxed harness,
    Flatpak, some IDE terminals) it is started through `systemd-run --user` so the recorder is not
    a descendant of the restricted process and file capabilities work again."""

    def __init__(self, cmd, log: Path, env=None):
        self.log = log
        self.unit = None
        self.pid = None
        self.mode = "child"
        log.write_text("")
        if no_new_privs() and which("systemd-run"):
            self.mode = "systemd-run --user (parent has no_new_privs)"
            self.unit = "reelbrief-spike-" + uuid.uuid4().hex[:8]
            envargs = [f"--setenv={k}={os.environ[k]}" for k in
                       ("WAYLAND_DISPLAY", "DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "XDG_CURRENT_DESKTOP",
                        "XDG_SESSION_TYPE") if k in os.environ]
            run(["systemd-run", "--user", "--quiet", "--collect", f"--unit={self.unit}", "-p", "KillMode=process",
                 "-p", f"StandardOutput=append:{log}", "-p", f"StandardError=append:{log}", *envargs, *cmd],
                timeout=10)
            end = time.monotonic() + 5
            while time.monotonic() < end and not self.pid:
                _, o, _ = run(["systemctl", "--user", "show", "-p", "MainPID", "--value", self.unit])
                self.pid = int(o.strip() or 0) or None
                time.sleep(0.01)
            self.popen = None
        else:
            fh = open(log, "ab")
            self.popen = subprocess.Popen(cmd, stdout=fh, stderr=fh, env=env)
            self.pid = self.popen.pid
        SPAWNED.append(self)

    def poll(self):
        if self.popen is not None:
            return self.popen.poll()
        try:
            st = Path(f"/proc/{self.pid}/stat").read_text()
            return 0 if st[st.rfind(")") + 2] == "Z" else None
        except Exception:
            return 0 if self.pid else 1

    @property
    def returncode(self):
        return self.popen.returncode if self.popen is not None else None

    def send_signal(self, sig):
        try:
            os.kill(self.pid, sig)
        except ProcessLookupError:
            pass

    def kill(self):
        self.send_signal(signal.SIGKILL)

    def wait(self, timeout):
        if self.popen is not None:
            return self.popen.wait(timeout)
        end = time.monotonic() + timeout
        while self.poll() is None:
            if time.monotonic() > end:
                raise subprocess.TimeoutExpired("unit", timeout)
            time.sleep(0.02)

    def stderr_text(self):
        try:
            return self.log.read_text(errors="replace")
        except Exception:
            return ""

    def cleanup(self):
        if self.poll() is None:
            self.send_signal(signal.SIGINT)
            try:
                self.wait(3)
            except subprocess.TimeoutExpired:
                self.kill()
        if self.unit:
            run(["systemctl", "--user", "stop", self.unit], timeout=10)
            run(["systemctl", "--user", "reset-failed", self.unit], timeout=10)


def kill_all():
    for p in SPAWNED:
        if isinstance(p, LaunchedProc):
            p.cleanup()
            continue
        if p.poll() is None:
            try:
                p.send_signal(signal.SIGINT)
                p.wait(3)
            except Exception:
                try:
                    p.kill()
                    p.wait(3)
                except Exception:
                    pass


def ensure_rundir():
    RUNDIR.mkdir(mode=0o700, exist_ok=True)
    os.chmod(RUNDIR, 0o700)
    TOKENS.mkdir(mode=0o700, exist_ok=True)


def purge_media(forget_tokens=False):
    """Delete every recording (and tokens when asked)."""
    if not RUNDIR.exists():
        return
    for f in RUNDIR.iterdir():
        if f.is_file():
            f.unlink(missing_ok=True)
    if forget_tokens:
        shutil.rmtree(RUNDIR, ignore_errors=True)


def which(x):
    return shutil.which(x)


def mono_us():
    return time.clock_gettime_ns(time.CLOCK_MONOTONIC) // 1000


def notify_picker():
    run(["notify-send", "-a", "ReelBrief", "ReelBrief test",
         "Please pick your screen in the share dialog"], timeout=5)


# ---- CPU accounting ------------------------------------------------------
def _stat_ticks(pid):
    try:
        s = Path(f"/proc/{pid}/stat").read_text()
        rest = s[s.rfind(")") + 2:].split()
        return int(rest[11]) + int(rest[12]), int(rest[1])
    except Exception:
        return None, None


def tree_pids(root):
    kids: dict[int, list[int]] = {}
    for d in Path("/proc").iterdir():
        if d.name.isdigit():
            t, ppid = _stat_ticks(int(d.name))
            if t is not None:
                kids.setdefault(ppid, []).append(int(d.name))
    out, todo = [], [root]
    while todo:
        p = todo.pop()
        out.append(p)
        todo += kids.get(p, [])
    return out


def pids_by_comm(*names):
    out = {}
    for d in Path("/proc").iterdir():
        if d.name.isdigit():
            try:
                c = (d / "comm").read_text().strip()
            except Exception:
                continue
            if c in names:
                out.setdefault(c, []).append(int(d.name))
    return out


def ticks_of(pids):
    tot = 0
    for p in pids:
        t, _ = _stat_ticks(p)
        tot += t or 0
    return tot


def proc_running(needle):
    for d in Path("/proc").iterdir():
        if d.name.isdigit():
            try:
                if needle in (d / "cmdline").read_bytes().decode(errors="ignore"):
                    return True
            except Exception:
                pass
    return False


def ffprobe(path):
    rc, out, err = run(["ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json",
                        "-count_packets", str(path)], timeout=60)
    if rc != 0:
        return {"valid": False, "error": (err or out).strip()[:300]}
    j = json.loads(out)
    f = j.get("format", {})
    res = {"valid": True, "format": f.get("format_name"), "duration_s": _f(f.get("duration")),
           "size_bytes": int(f.get("size", 0)), "bit_rate": _f(f.get("bit_rate")),
           "format_tags": f.get("tags", {}), "video": [], "audio": []}
    for s in j.get("streams", []):
        if s["codec_type"] == "video":
            dur = _f(s.get("duration")) or res["duration_s"]
            res["video"].append({
                "codec": s["codec_name"], "profile": s.get("profile"), "pix_fmt": s.get("pix_fmt"),
                "width": s["width"], "height": s["height"],
                "avg_frame_rate": s.get("avg_frame_rate"), "r_frame_rate": s.get("r_frame_rate"),
                "packets": int(s.get("nb_read_packets", 0)),
                "measured_fps": round(int(s.get("nb_read_packets", 0)) / dur, 2) if dur else None,
                "start_time": _f(s.get("start_time")), "duration": dur})
        elif s["codec_type"] == "audio":
            res["audio"].append({
                "codec": s["codec_name"], "channels": s.get("channels"),
                "sample_rate": s.get("sample_rate"), "start_time": _f(s.get("start_time")),
                "duration": _f(s.get("duration")), "tags": s.get("tags", {})})
    # first packet timestamp per stream: shows whether the muxer kept the A/V start offset
    for kind, sel in (("video", "v:0"), ("audio", "a:0")):
        if res[kind]:
            _, o, _ = run(["ffprobe", "-v", "error", "-select_streams", sel, "-show_entries", "packet=pts_time",
                           "-of", "csv=p=0", "-read_intervals", "%+#1", str(path)], timeout=30)
            res[kind][0]["first_packet_pts_s"] = _f(o.strip().splitlines()[0]) if o.strip() else None
    # per-track mean volume (is anything audible at all?)
    for i, a in enumerate(res["audio"]):
        rc, _, err = run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(path), "-map", f"0:a:{i}",
                          "-af", "volumedetect", "-f", "null", "-"], timeout=60)
        m = re.search(r"mean_volume: (-?[\d.]+|-inf) dB", err)
        mx = re.search(r"max_volume: (-?[\d.]+|-inf) dB", err)
        a["mean_volume_db"] = _f(m.group(1)) if m else None
        a["max_volume_db"] = _f(mx.group(1)) if mx else None
    return res


def _f(x):
    try:
        return float(x)
    except Exception:
        return None


# --------------------------------------------------------------------------
# session / compositor helpers
# --------------------------------------------------------------------------
def hypr_env():
    env = dict(os.environ)
    if not env.get("HYPRLAND_INSTANCE_SIGNATURE"):
        d = RUNTIME / "hypr"
        if d.is_dir():
            cands = [p for p in d.iterdir() if (p / ".socket.sock").exists()]
            if cands:
                env["HYPRLAND_INSTANCE_SIGNATURE"] = sorted(cands, key=lambda p: p.stat().st_mtime)[-1].name
    return env


def on_hyprland():
    return bool(which("hyprctl")) and "HYPRLAND_INSTANCE_SIGNATURE" in hypr_env() and \
        "hyprland" in (os.environ.get("XDG_CURRENT_DESKTOP", "") + os.environ.get("XDG_SESSION_DESKTOP", "")).lower()


def hyprctl(*args, as_json=False, timeout=10):
    rc, out, err = run(["hyprctl", *(["-j"] if as_json else []), *args], timeout=timeout, env=hypr_env())
    if as_json:
        try:
            return json.loads(out)
        except Exception:
            return None
    return out + err


def hypr_eval(code):
    return hyprctl("eval", code).strip()


def monitors():
    """[{name,width,height,scale,x,y,refresh}] best effort across compositors."""
    if on_hyprland():
        j = hyprctl("monitors", as_json=True) or []
        return [{"name": m["name"], "width": m["width"], "height": m["height"], "scale": m["scale"],
                 "x": m["x"], "y": m["y"], "refresh": round(m["refreshRate"], 2),
                 "focused": m.get("focused")} for m in j]
    if which("wlr-randr"):
        rc, out, _ = run(["wlr-randr", "--json"])
        try:
            return [{"name": m["name"], "width": next(x for x in m["modes"] if x["current"])["width"],
                     "height": next(x for x in m["modes"] if x["current"])["height"], "scale": m["scale"],
                     "x": m["position"]["x"], "y": m["position"]["y"]} for m in json.loads(out) if m["enabled"]]
        except Exception:
            pass
    if which("xrandr"):
        rc, out, _ = run(["xrandr", "--current"])
        return [{"name": m.group(1), "width": int(m.group(2)), "height": int(m.group(3)),
                 "x": int(m.group(4)), "y": int(m.group(5)), "scale": 1.0}
                for m in re.finditer(r"^(\S+) connected(?: primary)? (\d+)x(\d+)\+(\d+)\+(\d+)", out, re.M)]
    return []


def default_audio():
    src = sink = None
    if which("pactl"):
        _, o, _ = run(["pactl", "get-default-source"])
        src = o.strip() or None
        _, o, _ = run(["pactl", "get-default-sink"])
        sink = o.strip() or None
    return src, sink


# --------------------------------------------------------------------------
# Gio D-Bus + portal helpers
# --------------------------------------------------------------------------
def gi_modules():
    import gi
    gi.require_version("Gst", "1.0")
    from gi.repository import Gio, GLib, Gst
    Gst.init(None)
    return Gio, GLib, Gst


class Bus:
    """Thin wrapper over a Gio session bus with portal Request/Response handling."""

    def __init__(self):
        self.Gio, self.GLib, _ = gi_modules()
        self.bus = self.Gio.bus_get_sync(self.Gio.BusType.SESSION, None)
        self.sender = self.bus.get_unique_name()[1:].replace(".", "_")
        self.ctx = self.GLib.MainContext.default()

    # plain calls
    def call(self, dest, path, iface, method, params=None, reply="*", timeout=10000):
        r = self.bus.call_sync(dest, path, iface, method, params, self.GLib.VariantType(reply) if reply != "*" else None,
                               self.Gio.DBusCallFlags.NONE, timeout, None)
        return r.unpack() if r is not None else None

    def has_owner(self, name):
        try:
            return self.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                             "NameHasOwner", self.GLib.Variant("(s)", (name,)))[0]
        except Exception:
            return False

    def prop(self, dest, path, iface, name):
        try:
            return self.call(dest, path, "org.freedesktop.DBus.Properties", "Get",
                             self.GLib.Variant("(ss)", (iface, name)))[0]
        except Exception:
            return None

    # portal request/response
    def portal_request(self, iface, method, build, timeout=30, tick=None, fd_out=False,
                       path="/org/freedesktop/portal/desktop", dest="org.freedesktop.portal.Desktop"):
        """build(handle_token) -> GLib.Variant (full parameter tuple).
        Returns (response_code, results_dict). tick() is called every ~20 ms while waiting."""
        GLib, Gio = self.GLib, self.Gio
        tok = "rb" + uuid.uuid4().hex[:12]
        req = f"/org/freedesktop/portal/desktop/request/{self.sender}/{tok}"
        got = {}

        def on_sig(conn, snd, p, i, sig, params):
            got["r"] = params.unpack()

        sid = self.bus.signal_subscribe(dest, "org.freedesktop.portal.Request", "Response", req, None,
                                        Gio.DBusSignalFlags.NONE, on_sig)
        try:
            self.bus.call_sync(dest, path, f"org.freedesktop.portal.{iface}", method, build(tok), None,
                               Gio.DBusCallFlags.NONE, 10000, None)
            end = time.monotonic() + timeout
            while "r" not in got and time.monotonic() < end:
                while self.ctx.iteration(False):
                    pass
                if tick:
                    tick()
                time.sleep(0.02)
        finally:
            self.bus.signal_unsubscribe(sid)
        if "r" not in got:
            return None, {"error": f"no Response within {timeout}s"}
        return got["r"][0], got["r"][1]

    def pump(self, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            while self.ctx.iteration(False):
                pass
            time.sleep(0.02)

    def pump_until(self, cond, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end and not cond():
            while self.ctx.iteration(False):
                pass
            time.sleep(0.02)
        return cond()

    def close_session(self, handle):
        try:
            self.bus.call_sync("org.freedesktop.portal.Desktop", handle, "org.freedesktop.portal.Session",
                               "Close", None, None, self.Gio.DBusCallFlags.NONE, 3000, None)
        except Exception:
            pass


PORTAL = ("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop")


class ScreenCastSession:
    """CreateSession -> SelectSources -> Start -> OpenPipeWireRemote."""

    def __init__(self, bus: Bus):
        self.b = bus
        self.GLib = bus.GLib
        self.handle = None
        self.fd = None
        self.info = {}

    def open(self, token_file: Path, types=3, cursor_embedded=True, picker_wait=PICKER_WAIT, persist=2):
        b, GLib = self.b, self.GLib
        t0 = time.monotonic()
        picker = {"seen": False, "first": None}

        def tick():
            if not picker["seen"] and proc_running("preview-share-picker"):
                picker["seen"] = True
                picker["first"] = time.monotonic() - t0

        steps = {}

        def timed(name, *a, **kw):
            t = time.monotonic()
            r = b.portal_request("ScreenCast", name, *a, tick=tick, **kw)
            steps[name + "_s"] = round(time.monotonic() - t, 3)
            return r

        code, res = timed("CreateSession", lambda t: GLib.Variant("(a{sv})", ({
            "handle_token": GLib.Variant("s", t),
            "session_handle_token": GLib.Variant("s", "s" + uuid.uuid4().hex[:10])},)))
        if code != 0:
            raise RuntimeError(f"CreateSession failed: {code} {res}")
        self.handle = res["session_handle"]
        token = token_file.read_text().strip() if token_file.exists() else None
        opts = {"types": GLib.Variant("u", types), "multiple": GLib.Variant("b", False),
                "persist_mode": GLib.Variant("u", persist)}
        modes = b.prop(*PORTAL, "org.freedesktop.portal.ScreenCast", "AvailableCursorModes") or 0
        if cursor_embedded and modes & 2:
            opts["cursor_mode"] = GLib.Variant("u", 2)
        if token:
            opts["restore_token"] = GLib.Variant("s", token)
        code, res = timed("SelectSources", lambda t: GLib.Variant(
            "(oa{sv})", (self.handle, {"handle_token": GLib.Variant("s", t), **opts})), timeout=picker_wait)
        if code != 0:
            raise RuntimeError(f"SelectSources failed: {code} {res}")
        code, res = timed("Start", lambda t: GLib.Variant(
            "(osa{sv})", (self.handle, "", {"handle_token": GLib.Variant("s", t)})), timeout=picker_wait)
        if code != 0:
            raise RuntimeError(f"Start failed/cancelled: code={code} {res}")
        streams = res.get("streams", [])
        new_token = res.get("restore_token")
        if new_token:
            token_file.write_text(new_token)
        node, props = streams[0]
        # OpenPipeWireRemote returns an fd via a unix fd list
        _, fdl = self._open_remote()
        self.fd = fdl.get(0)
        self.info = {
            "node_id": node, "stream_props": {k: (v if not isinstance(v, bytes) else repr(v)) for k, v in props.items()},
            "token_used": bool(token), "token_returned": bool(new_token), "token_rotated": bool(new_token) and new_token != token,
            "step_seconds": steps, "picker_process_seen": picker["seen"],
            "picker_first_seen_after_s": round(picker["first"], 3) if picker["first"] is not None else None,
            "total_open_s": round(time.monotonic() - t0, 3), "start_result_keys": sorted(res),
            "cursor_mode_requested": "embedded" if "cursor_mode" in opts else "default",
            "available_cursor_modes": modes}
        return self

    def _open_remote(self):
        b = self.b
        return b.bus.call_with_unix_fd_list_sync(
            PORTAL[0], PORTAL[1], "org.freedesktop.portal.ScreenCast", "OpenPipeWireRemote",
            self.GLib.Variant("(oa{sv})", (self.handle, {})), self.GLib.VariantType("(h)"),
            b.Gio.DBusCallFlags.NONE, 10000, None, None)

    def close(self):
        if self.fd is not None:
            try:
                os.close(self.fd)
            except OSError:
                pass
            self.fd = None
        if self.handle:
            self.b.close_session(self.handle)
            self.handle = None


# --------------------------------------------------------------------------
# GStreamer recorder (T3 / T4)
# --------------------------------------------------------------------------
def gst_available():
    try:
        _, _, Gst = gi_modules()
        return Gst
    except Exception:
        return None


def build_pipeline(fd, node, out, *, fps=30, scale_width=None, mic=None, sysmon=None,
                   bitrate=6_000_000, threads=4, cpu_used=8, codec="vp8"):
    """Pipeline string for our own recorder: pipewiresrc -> vp8enc -> webmmux (+ opus audio)."""
    # scale_width: (w, h). Giving videoscale only a width does NOT keep the aspect ratio (height stays native).
    scale = f"videoscale ! video/x-raw,width={scale_width[0]},height={scale_width[1]} ! " if scale_width else ""
    if codec == "vp8":
        enc = (f"vp8enc deadline=1 cpu-used={cpu_used} threads={threads} end-usage=cbr "
               f"target-bitrate={bitrate} keyframe-max-dist={fps * 2} lag-in-frames=0 error-resilient=default")
    else:
        enc = (f"vp9enc deadline=1 cpu-used={cpu_used} threads={threads} end-usage=cbr row-mt=true "
               f"target-bitrate={bitrate} keyframe-max-dist={fps * 2} lag-in-frames=0")
    video = (f"pipewiresrc name=vsrc fd={fd} path={node} do-timestamp=true keepalive-time=500 ! "
             f"queue name=vq max-size-buffers=3 leaky=downstream ! "
             f"videorate ! video/x-raw,framerate={fps}/1 ! "
             f"{scale}videoconvert ! video/x-raw,format=I420 ! {enc} ! queue ! mux.")
    audio = ""
    srcs = []
    if mic:
        srcs.append(("asrc_mic", mic))
    if sysmon:
        srcs.append(("asrc_sys", sysmon))
    if srcs:
        audio = " audiomixer name=mix ! audio/x-raw,rate=48000,channels=2 ! audioconvert ! opusenc bitrate=96000 ! queue ! mux."
        for name, dev in srcs:
            audio += (f" pulsesrc name={name} device={dev} do-timestamp=true ! "
                      f"audio/x-raw,rate=48000,channels=2 ! audioconvert ! audioresample ! "
                      f"queue name=aq_{name} ! mix.")
    return f"webmmux name=mux ! filesink location={out} {video}{audio}"


def run_gst(pipeline_str, seconds, hooks=(), first_timeout=20, measure_from=1.0, measure_to=None):
    """Run pipeline for `seconds` after first video buffer; returns metrics dict.
    hooks: [(t_after_first_video_s, callable)]."""
    Gst = gst_available()
    GLib = gi_modules()[1]
    pipe = Gst.parse_launch(pipeline_str)
    # Force the monotonic system clock (pulsesrc would otherwise provide its own audio clock, which has no
    # fixed relation to wall time), so running-time + base_time is CLOCK_MONOTONIC and maps to wall time.
    pipe.use_clock(Gst.SystemClock.obtain())
    st = {"v_count": 0, "v_first": None, "a_first": None, "per_sec": {}}
    t_play = {}

    def vprobe(pad, info):
        buf = info.get_buffer()
        st["v_count"] += 1
        if st["v_first"] is not None:
            sec = int((time.monotonic_ns() - st["v_first"]["mono_ns"]) / 1e9)
            st["per_sec"][sec] = st["per_sec"].get(sec, 0) + 1
        if st["v_first"] is None:
            st["v_first"] = {
                "pts_ns": buf.pts, "mono_ns": time.monotonic_ns(), "wall_ns": time.time_ns(),
                "caps": pad.get_current_caps().to_string() if pad.get_current_caps() else None}
        return Gst.PadProbeReturn.OK

    def aprobe_for(name):
        def aprobe(pad, info):
            if name not in st:
                buf = info.get_buffer()
                st[name] = {"pts_ns": buf.pts, "mono_ns": time.monotonic_ns()}
            return Gst.PadProbeReturn.OK
        return aprobe

    v = pipe.get_by_name("vsrc")
    v.get_static_pad("src").add_probe(Gst.PadProbeType.BUFFER, vprobe)
    for n in ("asrc_mic", "asrc_sys"):
        e = pipe.get_by_name(n)
        if e:
            e.get_static_pad("src").add_probe(Gst.PadProbeType.BUFFER, aprobe_for(n))

    bus = pipe.get_bus()
    t_play["mono"] = time.monotonic()
    t_play["mono_ns"] = time.monotonic_ns()
    pipe_base = {"ns": 0}
    r = pipe.set_state(Gst.State.PLAYING)
    out = {"set_playing_result": r.value_nick, "error": None}

    def poll_bus():
        m = bus.timed_pop_filtered(0, Gst.MessageType.ERROR | Gst.MessageType.WARNING)
        if m and m.type == Gst.MessageType.ERROR:
            e, d = m.parse_error()
            out["error"] = f"{e.message} ({d})"
            return True
        return False

    end = time.monotonic() + first_timeout
    while st["v_first"] is None and time.monotonic() < end and not poll_bus():
        time.sleep(0.01)
    if st["v_first"] is None:
        out["error"] = out["error"] or "no video buffer within %ss" % first_timeout
        pipe.set_state(Gst.State.NULL)
        return out
    t_first = time.monotonic()
    pipe_base["ns"] = pipe.get_base_time()
    out["first_video_latency_s"] = round(st["v_first"]["mono_ns"] / 1e9 - t_play["mono"], 3)
    pending = sorted(hooks, key=lambda h: h[0])
    names = {"Hyprland": "Hyprland", "pipewire": "pipewire", "wireplumber": "wireplumber",
             "xdph": "xdg-desktop-portal-hyprland", "xdp": "xdg-desktop-portal"}
    sampled = {}
    cpu0 = None
    me0 = None
    mt = measure_to if measure_to is not None else seconds - 0.5
    while True:
        el = time.monotonic() - t_first
        if cpu0 is None and el >= measure_from:
            cpu0 = (time.monotonic(), time.process_time(), st["v_count"],
                    {k: ticks_of(sum(pids_by_comm(n).values(), [])) for k, n in names.items()})
        if cpu0 is not None and "end" not in sampled and el >= mt:
            now = time.monotonic()
            dt = now - cpu0[0]
            sampled["end"] = True
            out["cpu_percent_of_one_core_self"] = round((time.process_time() - cpu0[1]) / dt * 100, 1)
            out["source_fps_measured"] = round((st["v_count"] - cpu0[2]) / dt, 1)
            out["cpu_percent_other_procs"] = {
                k: round((ticks_of(sum(pids_by_comm(n).values(), [])) - cpu0[3][k]) / CLK / dt * 100, 1)
                for k, n in names.items()}
            out["cpu_window_s"] = round(dt, 2)
        while pending and el >= pending[0][0]:
            pending.pop(0)[1]()
        if el >= seconds or poll_bus():
            break
        time.sleep(0.01)
    t_eos = time.monotonic()
    pipe.send_event(Gst.Event.new_eos())
    m = bus.timed_pop_filtered(15 * Gst.SECOND, Gst.MessageType.EOS | Gst.MessageType.ERROR)
    out["eos_drain_s"] = round(time.monotonic() - t_eos, 3)
    if m is None:
        out["error"] = out["error"] or "EOS not reached in 15 s"
    elif m.type == Gst.MessageType.ERROR:
        e, d = m.parse_error()
        out["error"] = f"{e.message} ({d})"
    pipe.set_state(Gst.State.NULL)
    # exact start-time arithmetic: with the system clock, base_time + PTS is CLOCK_MONOTONIC at capture
    vf = st["v_first"]
    base = pipe_base["ns"]
    off_ns = vf["wall_ns"] - vf["mono_ns"]  # CLOCK_REALTIME - CLOCK_MONOTONIC
    cap_mono = base + vf["pts_ns"]
    out["start_time"] = {
        "pipeline_base_time_ns": base, "first_video_pts_ns": vf["pts_ns"],
        "first_video_capture_mono_ns": cap_mono,
        "first_video_capture_wall_epoch_s": round((cap_mono + off_ns) / 1e9, 6),
        "callback_wall_epoch_s": round(vf["wall_ns"] / 1e9, 6),
        "buffer_age_at_first_callback_ms": round((vf["mono_ns"] - cap_mono) / 1e6, 2),
        "set_playing_wall_epoch_s": round((t_play["mono_ns"] + off_ns) / 1e9, 6)}
    for n in ("asrc_mic", "asrc_sys"):
        if n in st:
            out["start_time"][f"first_{n}_capture_wall_epoch_s"] = round((base + st[n]["pts_ns"] + off_ns) / 1e9, 6)
            out["start_time"][f"first_{n}_minus_first_video_ms"] = round((st[n]["pts_ns"] - vf["pts_ns"]) / 1e6, 2)
    out["video_caps"] = vf["caps"]
    out["total_source_buffers"] = st["v_count"]
    out["source_buffers_per_second_after_first"] = [st["per_sec"].get(i, 0) for i in range(int(seconds) + 1)]
    return out


# --------------------------------------------------------------------------
# T0 environment
# --------------------------------------------------------------------------
GST_ELEMENTS = ["x264enc", "openh264enc", "vah264enc", "vah264lpenc", "vaapih264enc", "nvh264enc",
                "vp8enc", "vp9enc", "vavp9enc", "av1enc", "svtav1enc", "rav1enc", "mp4mux", "webmmux",
                "matroskamux", "qtmux", "opusenc", "avenc_aac", "fdkaacenc", "pipewiresrc", "pulsesrc",
                "audiomixer", "videorate", "videoscale", "videoconvert", "glupload"]
FFMPEG_ENCODERS = ["libx264", "libx265", "h264_vaapi", "h264_qsv", "h264_nvenc", "libvpx", "libvpx-vp9",
                   "vp9_vaapi", "libsvtav1", "libaom-av1", "av1_vaapi", "libopus", "aac"]


def t0(rec=None):
    r: dict = {}
    env = os.environ
    r["session"] = {k: env.get(k) for k in ("XDG_SESSION_TYPE", "XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP",
                                            "WAYLAND_DISPLAY", "DISPLAY")}
    r["is_wayland"] = env.get("XDG_SESSION_TYPE") == "wayland"
    r["is_x11"] = env.get("XDG_SESSION_TYPE") == "x11"
    _, osr, _ = run(["sh", "-c", ". /etc/os-release; echo $PRETTY_NAME"])
    r["os"] = osr.strip()
    r["kernel"] = os.uname().release
    comp = {}
    if on_hyprland():
        comp["name"] = "hyprland"
        comp["version"] = hyprctl("version").splitlines()[0]
    else:
        for nm, cmd in (("gnome-shell", ["gnome-shell", "--version"]), ("kwin", ["kwin_wayland", "--version"]),
                        ("cinnamon", ["cinnamon", "--version"]), ("mutter", ["mutter", "--version"]),
                        ("sway", ["sway", "--version"]), ("xfwm4", ["xfwm4", "--version"])):
            if which(cmd[0]):
                comp.setdefault("candidates", {})[nm] = run(cmd)[1].strip()
    r["compositor"] = comp
    r["monitors"] = monitors()
    src, sink = default_audio()
    r["audio"] = {"default_source": src, "default_sink": sink,
                  "sink_monitor": f"{sink}.monitor" if sink else None,
                  "server": run(["pactl", "info"])[1].split("Server Name:")[-1].splitlines()[0].strip()
                  if which("pactl") else None}
    # D-Bus / portal
    try:
        b = Bus()
        portal = {}
        for iface in ("ScreenCast", "GlobalShortcuts", "RemoteDesktop", "Camera", "Notification",
                      "Inhibit", "OpenURI", "Settings", "Background", "Screenshot", "InputCapture"):
            v = b.prop(*PORTAL, f"org.freedesktop.portal.{iface}", "version")
            if v is not None:
                portal[iface] = {"version": v}
        sc = portal.get("ScreenCast")
        if sc:
            st = b.prop(*PORTAL, "org.freedesktop.portal.ScreenCast", "AvailableSourceTypes")
            cm = b.prop(*PORTAL, "org.freedesktop.portal.ScreenCast", "AvailableCursorModes")
            sc["AvailableSourceTypes"] = st
            sc["AvailableSourceTypes_names"] = [n for bit, n in ((1, "monitor"), (2, "window"), (4, "virtual"))
                                                if st and st & bit]
            sc["AvailableCursorModes"] = cm
            sc["AvailableCursorModes_names"] = [n for bit, n in ((1, "hidden"), (2, "embedded"), (4, "metadata"))
                                                if cm and cm & bit]
        r["portal"] = portal
        r["portal_frontend_running"] = b.has_owner("org.freedesktop.portal.Desktop")
        r["portal_backends_running"] = sorted(
            n for n in (b.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                               "ListNames")[0]) if n.startswith("org.freedesktop.impl.portal.desktop."))
        r["sni"] = {"org.kde.StatusNotifierWatcher": b.has_owner("org.kde.StatusNotifierWatcher"),
                    "org.freedesktop.StatusNotifierWatcher": b.has_owner("org.freedesktop.StatusNotifierWatcher")}
        notif = {"owned": b.has_owner("org.freedesktop.Notifications")}
        if notif["owned"]:
            try:
                n = b.call("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                           "org.freedesktop.Notifications", "GetServerInformation")
                notif["server"] = {"name": n[0], "vendor": n[1], "version": n[2], "spec": n[3]}
                notif["capabilities"] = b.call("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                                               "org.freedesktop.Notifications", "GetCapabilities")[0]
            except Exception as e:
                notif["error"] = str(e)
        r["notification_daemon"] = notif
        r["gnome_shell_screencast"] = b.has_owner("org.gnome.Shell.Screencast")
        r["gnome_shell"] = b.has_owner("org.gnome.Shell")
        r["kwin"] = b.has_owner("org.kde.KWin")
        r["org_freedesktop_host_portal_registry_present"] = b.prop(
            "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
            "org.freedesktop.host.portal.Registry", "version") is not None
    except Exception as e:
        r["dbus_error"] = f"{type(e).__name__}: {e}"
    pk = {}
    if which("pacman"):
        for p in ("xdg-desktop-portal", "xdg-desktop-portal-hyprland", "xdg-desktop-portal-gtk", "pipewire",
                  "gstreamer", "gst-plugins-good", "gst-plugin-pipewire", "gpu-screen-recorder", "ffmpeg", "hyprland"):
            rc, o, _ = run(["pacman", "-Q", p])
            if rc == 0:
                pk[p] = o.split()[1]
    r["packages"] = pk
    # GStreamer
    Gst = gst_available()
    if Gst:
        g = {"version": Gst.version_string(), "elements": {}}
        for e in GST_ELEMENTS:
            g["elements"][e] = Gst.ElementFactory.find(e) is not None
        r["gstreamer"] = g
    else:
        r["gstreamer"] = {"error": "PyGObject/Gst not importable by this python (use /usr/bin/python3)"}
    if which("ffmpeg"):
        _, o, _ = run(["ffmpeg", "-hide_banner", "-encoders"])
        have = {e: bool(re.search(rf"^\s*V?A?\S* {re.escape(e)}\s", o, re.M)) for e in FFMPEG_ENCODERS}
        r["ffmpeg"] = {"version": run(["ffmpeg", "-version"])[1].splitlines()[0], "encoders": have}
    # gsr
    if which("gpu-screen-recorder"):
        g = {"version": run(["gpu-screen-recorder", "--version"])[1].strip()}
        g["capture_options"] = [l for l in run(["gpu-screen-recorder", "--list-capture-options"])[1].splitlines() if l]
        g["audio_devices"] = [l for l in run(["gpu-screen-recorder", "--list-audio-devices"])[1].splitlines() if l]
        # observed: the first --list-monitors / --list-capture-options after a quiet period can come back
        # without any monitor line (seen once on Hyprland); retry before believing an empty list.
        g["monitors"] = []
        g["list_monitors_attempts"] = 0
        while not g["monitors"] and g["list_monitors_attempts"] < 4:
            g["list_monitors_attempts"] += 1
            g["monitors"] = [l for l in run(["gpu-screen-recorder", "--list-monitors"])[1].splitlines() if l]
            if not g["monitors"]:
                time.sleep(0.7)
        g["capture_options"] = [l for l in run(["gpu-screen-recorder", "--list-capture-options"])[1].splitlines() if l]
        kms = Path("/usr/bin/gsr-kms-server")
        if kms.exists():
            _, caps, _ = run(["getcap", str(kms)]) if which("getcap") else (0, "", "")
            g["kms_server_caps"] = caps.strip()
        r["gpu_screen_recorder"] = g
    else:
        r["gpu_screen_recorder"] = None
    r["tools"] = {t: bool(which(t)) for t in ("ffmpeg", "ffprobe", "gpu-screen-recorder", "wf-recorder", "pactl",
                                              "notify-send", "hyprctl", "foot", "gst-launch-1.0", "wpctl")}
    return r


# --------------------------------------------------------------------------
# T1 gsr monitor capture
# --------------------------------------------------------------------------
def gsr_clip(label, mode_args, ext, **kw):
    """gsr launch with retry: on this machine `gpu-screen-recorder -w <monitor>` (and --list-monitors) sometimes
    fails with 'display "eDP-1" not found, expected one of: "screen"' when the compositor is not ready for it."""
    failures = []
    for attempt in range(1, 4):
        res = _gsr_clip_once(label, mode_args, ext, **kw)
        err = res.get("error", "")
        if "not found, expected one of" in err and attempt < 3:
            failures.append(err[-160:])
            time.sleep(1.0)
            purge_media()
            continue
        res["launch_attempts"] = attempt
        if failures:
            res["failed_attempts"] = failures
        return res


def _gsr_clip_once(label, mode_args, ext, seconds=5, kill=signal.SIGINT, extra=(), timeout_first=30,
                   rule_hook=None, rule_at=None):
    ensure_rundir()
    out = RUNDIR / f"{label}.{ext}"
    ts = Path(str(out) + ".ts")
    cmd = ["gpu-screen-recorder", *mode_args, "-f", "30", "-k", "h264", "-fm", "cfr", "-q", "medium",
           "-write-first-frame-ts", "yes", *extra, "-o", str(out)]
    res = {"cmd": " ".join(cmd).replace(str(RUNDIR), "$XDG_RUNTIME_DIR/reelbrief-spike")}
    t_launch_us = mono_us()
    cmd[0] = which("gpu-screen-recorder") or cmd[0]
    p = LaunchedProc(cmd, RUNDIR / f"{label}.log")
    res["launched_via"] = p.mode
    deadline = time.monotonic() + timeout_first
    while time.monotonic() < deadline and p.poll() is None and not ts.exists():
        time.sleep(0.01)
    if p.poll() is not None and not ts.exists():
        res["error"] = f"exited early rc={p.returncode}: {p.stderr_text()[-400:]}"
        return res
    if not ts.exists():
        res["error"] = "no first-frame timestamp"
        p.kill()
        return res
    time.sleep(0.05)
    try:
        mono_first, real_first = [int(x) for x in ts.read_text().split()[-2:]]
        res["launch_to_first_frame_s"] = round((mono_first - t_launch_us) / 1e6, 3)
        res["first_frame_wall_epoch_s"] = real_first / 1e6
        res["first_frame_ts_file"] = "ok"
    except Exception as e:
        res["first_frame_ts_file"] = f"unparsable: {e}"
    t_first = time.monotonic()
    # CPU: sample process tree between +1s and +seconds-0.5
    time.sleep(1.0)
    pids0 = tree_pids(p.pid)
    c0, w0 = ticks_of(pids0), time.monotonic()
    hooked = False
    while time.monotonic() - t_first < seconds - 0.5:
        if rule_hook and not hooked and time.monotonic() - t_first >= (rule_at or 0):
            rule_hook()
            hooked = True
        time.sleep(0.02)
    pids1 = tree_pids(p.pid)
    c1, w1 = ticks_of(pids1), time.monotonic()
    res["cpu_percent_of_one_core"] = round((c1 - c0) / CLK / (w1 - w0) * 100, 1)
    res["cpu_tree_comms"] = sorted({Path(f"/proc/{x}/comm").read_text().strip() for x in pids1
                                    if Path(f"/proc/{x}/comm").exists()})
    while time.monotonic() - t_first < seconds:
        time.sleep(0.02)
    if kill == signal.SIGINT:
        ts0 = time.monotonic()
        p.send_signal(signal.SIGINT)
        try:
            p.wait(20)
            res["stop_latency_s"] = round(time.monotonic() - ts0, 3)
            res["exit_code"] = p.returncode
        except subprocess.TimeoutExpired:
            res["error"] = "did not stop on SIGINT in 20s"
            p.kill()
    else:
        # kill only the recorder process, like a crash / OOM kill
        os.kill(p.pid, kill)
        p.wait(10)
        res["exit_code"] = p.returncode
        time.sleep(0.8)
        res["kms_server_left_running"] = bool(pids_by_comm("gsr-kms-server"))
        res["size_on_disk_after_kill_bytes"] = out.stat().st_size if out.exists() else None
    se = p.stderr_text()
    bad = [l for l in se.splitlines() if ("error" in l.lower() and "(error: none)" not in l) or "warning" in l.lower()]
    res["stderr_problem_lines"] = sorted(set(bad))[:8]
    res["stderr_problem_line_count"] = len(bad)
    p.cleanup()
    res["file"] = ffprobe(out) if out.exists() else {"valid": False, "error": "no file"}
    res["path"] = str(out)
    return res


def t1(rec):
    if not which("gpu-screen-recorder"):
        return {"skipped": "gpu-screen-recorder not installed"}
    mons = monitors()
    mon = mons[0]["name"] if mons else "screen"
    out = {"monitor": mon,
           "note": "'animated' = a noisy layer-shell surface over part of the screen so the encoder has work; "
                   "'static' = the idle desktop (encodes to almost nothing)"}
    with Animated(tone=True):
        out["mp4_separate_tracks_animated"] = gsr_clip(
            "t1-sep", ["-w", mon, "-a", "default_input", "-a", "default_output"], "mp4", extra=["-ac", "aac"])
    with Animated():
        out["mp4_merged_track_animated"] = gsr_clip(
            "t1-merged", ["-w", mon, "-a", "default_input|default_output"], "mp4", extra=["-ac", "aac"])
        out["mp4_sigkill_animated"] = gsr_clip(
            "t1-kill", ["-w", mon, "-a", "default_input|default_output"], "mp4", extra=["-ac", "aac"],
            kill=signal.SIGKILL, seconds=4)
        out["mkv_sigkill_animated"] = gsr_clip(
            "t1-killmkv", ["-w", mon, "-a", "default_input|default_output"], "mkv", kill=signal.SIGKILL, seconds=4)
    out["mp4_sigkill_static"] = gsr_clip("t1-kill-static", ["-w", mon, "-a", "default_input|default_output"], "mp4",
                                         extra=["-ac", "aac"], kill=signal.SIGKILL, seconds=4)
    out["mkv_sigkill_static"] = gsr_clip("t1-killmkv-static", ["-w", mon, "-a", "default_input|default_output"], "mkv",
                                         kill=signal.SIGKILL, seconds=4)
    out["mp4_merged_static"] = gsr_clip("t1-static", ["-w", mon, "-a", "default_input|default_output"], "mp4",
                                        extra=["-ac", "aac"], seconds=4)
    out["mp4_video_only_static"] = gsr_clip("t1-video", ["-w", mon], "mp4", seconds=4)
    return out


# --------------------------------------------------------------------------
# T2 gsr portal with restore token
# --------------------------------------------------------------------------
def t2(rec):
    if not which("gpu-screen-recorder"):
        return {"skipped": "gpu-screen-recorder not installed"}
    if os.environ.get("XDG_SESSION_TYPE") != "wayland":
        return {"skipped": "portal capture is Wayland only"}
    ensure_rundir()
    tok = TOKENS / "gsr_restore_token"
    tok.unlink(missing_ok=True)
    base = ["-w", "portal", "-restore-portal-session", "yes", "-portal-session-token-filepath", str(tok)]
    out = {}
    notify_picker()
    first = gsr_clip("t2-first", base + ["-a", "default_input|default_output"], "mp4", seconds=5,
                     timeout_first=PICKER_WAIT, extra=["-ac", "aac"])
    first["token_file_exists_after"] = tok.exists()
    first["token_file_bytes"] = tok.stat().st_size if tok.exists() else 0
    out["first_run_with_picker"] = first
    # second run: must not show a picker; watch for it
    seen = {"picker": False}
    t = time.monotonic()

    def watch():
        if proc_running("preview-share-picker"):
            seen["picker"] = True

    import threading
    stop = threading.Event()

    def watcher():
        while not stop.is_set():
            watch()
            time.sleep(0.05)

    th = threading.Thread(target=watcher, daemon=True)
    th.start()
    second = gsr_clip("t2-second", base + ["-a", "default_input|default_output"], "mp4", seconds=5,
                      timeout_first=20, extra=["-ac", "aac"])
    stop.set()
    th.join(2)
    second["picker_process_seen"] = seen["picker"]
    second["started_without_picker"] = bool(second.get("launch_to_first_frame_s")) and not seen["picker"]
    out["second_run_restore"] = second
    return out


# --------------------------------------------------------------------------
# T3 own portal -> pipewire -> gstreamer -> webm
# --------------------------------------------------------------------------
def t3(rec, seconds=6):
    if os.environ.get("XDG_SESSION_TYPE") != "wayland":
        return {"skipped": "portal ScreenCast flow needs a Wayland session (X11 would use ximagesrc/gsr)"}
    Gst = gst_available()
    if not Gst:
        return {"skipped": "Gst not importable"}
    if not Gst.ElementFactory.find("pipewiresrc") or not Gst.ElementFactory.find("vp8enc"):
        return {"skipped": "pipewiresrc or vp8enc missing"}
    ensure_rundir()
    tok = TOKENS / "portal_screencast_token"
    if not os.environ.get("SPIKE_REUSE_TOKENS"):  # dev knob: skip the picker while iterating on the script
        tok.unlink(missing_ok=True)
    src, sink = default_audio()
    mic, mon = src, (f"{sink}.monitor" if sink else None)
    b = Bus()
    out = {"audio_sources": {"mic": mic, "system": mon}}

    def one(label, picker, scale_width=None, audio=True, bitrate=6_000_000, codec="vp8", threads=4, cpu_used=8,
            fps=30):
        if picker and not tok.exists():
            notify_picker()
        ses = ScreenCastSession(b)
        r = {}
        try:
            ses.open(tok, picker_wait=PICKER_WAIT if picker else 25)
            r["session"] = ses.info
            outf = RUNDIR / f"t3-{label}.webm"
            sw = None
            if scale_width:
                W, H = ses.info["stream_props"]["size"]
                sw = (scale_width, round(scale_width * H / W / 2) * 2)
            pstr = build_pipeline(ses.fd, ses.info["node_id"], outf, fps=fps, scale_width=sw,
                                  mic=mic if audio else None, sysmon=mon if audio else None,
                                  bitrate=bitrate, codec=codec, threads=threads, cpu_used=cpu_used)
            r["pipeline"] = pstr.replace(str(RUNDIR), "$XDG_RUNTIME_DIR/reelbrief-spike").replace(
                f"fd={ses.fd}", "fd=<portal fd>").replace(f"path={ses.info['node_id']}", "path=<node id>")
            r["run"] = run_gst(pstr, seconds)
            r["file"] = ffprobe(outf) if outf.exists() else {"valid": False, "error": "no file"}
            if r["file"].get("valid"):
                r["start_time_in_file"] = {"video_start_s": r["file"]["video"][0]["start_time"],
                                           "audio_start_s": r["file"]["audio"][0]["start_time"] if r["file"]["audio"] else None}
        except Exception as e:
            r["error"] = f"{type(e).__name__}: {e}"
        finally:
            ses.close()
        return r

    out["run1_native_30fps_picker"] = one("native1", picker=True)
    out["token_file_after_run1"] = {"exists": tok.exists(), "bytes": tok.stat().st_size if tok.exists() else 0}
    time.sleep(1)
    out["run2_native_30fps_token"] = one("native2", picker=False)
    out["run3_1920w_30fps_token"] = one("s1920-30", picker=False, scale_width=1920, bitrate=4_000_000)
    out["run4_1920w_15fps_token"] = one("s1920-15", picker=False, scale_width=1920, bitrate=3_000_000, fps=15)
    out["run5_native_15fps_token"] = one("native-15", picker=False, bitrate=4_000_000, fps=15)
    out["run6_vp9_1920w_15fps_token"] = one("vp9", picker=False, codec="vp9", bitrate=3_000_000, scale_width=1920,
                                            fps=15)
    return out


# --------------------------------------------------------------------------
# T4 hiding the pill
# --------------------------------------------------------------------------
def run_pill(mode):
    """Child process: GTK4 test surface, loud magenta so it is trivially classifiable."""
    import gi
    gi.require_version("Gtk", "4.0")
    from gi.repository import Gtk, Gdk, GLib
    if mode in ("layer", "anim"):
        gi.require_version("Gtk4LayerShell", "1.0")
        from gi.repository import Gtk4LayerShell as LS
    app = Gtk.Application(application_id=PILL_APP_ID)

    def activate_anim(app):
        """Noisy surface so the encoder has real work (a static desktop encodes to ~nothing)."""
        import random
        win = Gtk.ApplicationWindow(application=app)
        win.set_default_size(1000, 600)
        area = Gtk.DrawingArea()

        def draw(a, cr, w, h):
            for _ in range(500):
                cr.set_source_rgb(random.random(), random.random(), random.random())
                cr.rectangle(random.random() * w, random.random() * h, 60, 40)
                cr.fill()
        area.set_draw_func(draw)
        win.set_child(area)
        area.add_tick_callback(lambda w, c: (w.queue_draw(), True)[1])
        LS.init_for_window(win)
        LS.set_layer(win, LS.Layer.TOP)
        LS.set_namespace(win, "reelbrief-spike-anim")
        LS.set_anchor(win, LS.Edge.TOP, True)
        LS.set_anchor(win, LS.Edge.LEFT, True)
        LS.set_margin(win, LS.Edge.TOP, 80)
        LS.set_margin(win, LS.Edge.LEFT, 80)
        LS.set_keyboard_mode(win, LS.KeyboardMode.NONE)
        win.present()
        GLib.timeout_add_seconds(60, app.quit)

    def activate(app):
        if mode == "anim":
            return activate_anim(app)
        win = Gtk.ApplicationWindow(application=app)
        win.set_title("reelbrief-spike-pill")
        win.set_default_size(320, 96)
        css = Gtk.CssProvider()
        css.load_from_string("window {background:#ff00ff;} label {color:#ffffff; font-size:40px; font-weight:800;}")
        Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, 800)
        lbl = Gtk.Label(label="REC 0.0")
        win.set_child(lbl)
        n = [0]

        def tick():  # a running clock, like the real pill: it also keeps the compositor producing frames
            n[0] += 1
            lbl.set_label(f"REC {n[0] / 10:.1f}")
            return True
        GLib.timeout_add(100, tick)
        if mode == "layer":
            LS.init_for_window(win)
            LS.set_layer(win, LS.Layer.OVERLAY)
            LS.set_namespace(win, PILL_NAMESPACE)
            LS.set_anchor(win, LS.Edge.BOTTOM, True)
            LS.set_margin(win, LS.Edge.BOTTOM, 160)
            LS.set_keyboard_mode(win, LS.KeyboardMode.NONE)
        win.present()
        GLib.timeout_add_seconds(60, app.quit)  # safety net

    app.connect("activate", activate)
    app.run([])


def start_pill(mode):
    env = dict(os.environ)
    if mode in ("layer", "anim"):
        env["LD_PRELOAD"] = "/usr/lib/libgtk4-layer-shell.so"
    env["GDK_BACKEND"] = "wayland"
    return spawn(["/usr/bin/python3", str(Path(__file__).resolve()), "_pill", mode], env=env,
                 stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def pill_geometry(mode, timeout=10):
    """Return {x,y,w,h} in logical px (monitor-relative), or None."""
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if mode == "layer":
            j = hyprctl("layers", as_json=True) or {}
            for mon, d in j.items():
                for lvl in d["levels"].values():
                    for l in lvl:
                        if l["namespace"] == PILL_NAMESPACE:
                            return {"x": l["x"], "y": l["y"], "w": l["w"], "h": l["h"], "monitor": mon,
                                    "address": l["address"]}
        else:
            for c in hyprctl("clients", as_json=True) or []:
                if c["class"] == PILL_APP_ID and c.get("mapped"):
                    return {"x": c["at"][0], "y": c["at"][1], "w": c["size"][0], "h": c["size"][1],
                            "monitor": c["monitor"], "address": c["address"],
                            "floating": c["floating"]}
        time.sleep(0.1)
    return None


def crop_filter(g, scale, inset=4):
    """ffmpeg crop in video pixels for a logical rect, inset a bit to dodge antialiased edges."""
    x, y, w, h = [int(round(v * scale)) for v in (g["x"], g["y"], g["w"], g["h"])]
    ins = int(inset * scale)
    return f"crop={w - 2 * ins}:{h - 2 * ins}:{x + ins}:{y + ins}"


def classify_crop(video, t, filt):
    """Decode one frame cropped to the test window rect (full frame never saved); classify colours."""
    rc = subprocess.run(["ffmpeg", "-v", "error", "-ss", f"{t:.2f}", "-i", str(video), "-frames:v", "1",
                         "-vf", filt, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], capture_output=True)
    data = rc.stdout
    n = len(data) // 3
    if n == 0:
        return {"class": "no-frame", "error": rc.stderr.decode()[:200]}
    mag = blk = 0
    sr = sg = sb = 0
    for i in range(0, len(data), 3 * 7):  # sample every 7th pixel
        r_, g_, b_ = data[i], data[i + 1], data[i + 2]
        sr += r_; sg += g_; sb += b_
        if r_ > 180 and g_ < 80 and b_ > 180:
            mag += 1
        elif r_ < 12 and g_ < 12 and b_ < 12:
            blk += 1
    cnt = max(1, len(range(0, len(data), 21)))
    res = {"magenta_fraction": round(mag / cnt, 3), "black_fraction": round(blk / cnt, 3),
           "mean_rgb": [round(sr / cnt), round(sg / cnt), round(sb / cnt)], "t": t}
    # white text covers a good share of the surface; magenta + white text still counts as visible
    res["class"] = ("visible" if mag / cnt > 0.25 else "black" if blk / cnt > 0.9 else "other (what is behind)")
    return res


def save_crop(video, t, filt, name, privacy_blur):
    """Write the crop PNG (only the test window's own rectangle). If what's in it is not the
    test window or black (i.e. the desktop behind), pixelate so no readable content is stored."""
    dest = HERE / "results" / name
    dest.parent.mkdir(parents=True, exist_ok=True)
    vf = filt + (",scale=iw/24:ih/24:flags=area,scale=iw*24:ih*24:flags=neighbor" if privacy_blur else "")
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-ss", f"{t:.2f}", "-i", str(video), "-frames:v", "1",
                    "-vf", vf, str(dest)], capture_output=True)
    return str(dest.relative_to(HERE.parent.parent)) if dest.exists() else None


class Animated:
    """Context manager: a noisy layer-shell surface (+ optional quiet tone) while a clip is recorded."""

    def __init__(self, tone=False):
        self.tone = tone
        self.procs = []

    def __enter__(self):
        if on_hyprland() and Path("/usr/lib/libgtk4-layer-shell.so").exists():
            self.procs.append(start_pill("anim"))
            time.sleep(1.2)
        if self.tone and which("ffmpeg"):
            self.procs.append(spawn(["ffmpeg", "-v", "error", "-re", "-f", "lavfi", "-i",
                                     "sine=frequency=440:duration=7", "-af", "volume=0.08", "-f", "pulse",
                                     "-device", "default", "reelbrief-spike-tone"],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        return self

    def __exit__(self, *a):
        for p in self.procs:
            if p.poll() is None:
                p.send_signal(signal.SIGTERM)
                try:
                    p.wait(3)
                except subprocess.TimeoutExpired:
                    p.kill()


def hypr_rule(kind, name, match_key, match_val, enabled=True):
    """Add/disable a named Hyprland (Lua) rule at runtime."""
    fn = "layer_rule" if kind == "layer" else "window_rule"
    if enabled:
        code = f'hl.{fn}({{ name = "{name}", match = {{ {match_key} = "{match_val}" }}, no_screen_share = true }})'
    else:
        code = f'hl.{fn}({{ name = "{name}", enabled = false }})'
    return hypr_eval(code)


def t4(rec, seconds=6):
    if not on_hyprland():
        return {"skipped": "not Hyprland (no no_screen_share equivalent probed)"}
    mons = monitors()
    if not mons:
        return {"skipped": "no monitor info"}
    mon = next((m for m in mons if m.get("focused")), mons[0])
    scale = mon["scale"]
    saver = [c["class"] for c in hyprctl("clients", as_json=True) or []
             if "screensaver" in c["class"].lower() or c.get("fullscreen")]
    if saver:
        return {"skipped": f"a fullscreen/screensaver client is on screen ({saver}); crops would be meaningless"}
    out = {"monitor": mon, "hyprland": hyprctl("version").splitlines()[0]}
    ensure_rundir()
    rule_name = "reelbrief-spike-nss"
    variants = [("layer", "layer", "rule"), ("window", "window", "rule"), ("window_set_prop", "window", "set_prop")]
    out["lua_rule_syntax"] = {
        "layer": f'hl.layer_rule({{ name = "{rule_name}", match = {{ namespace = "{PILL_NAMESPACE}" }}, no_screen_share = true }})',
        "window": f'hl.window_rule({{ name = "{rule_name}", match = {{ class = "{PILL_APP_ID}" }}, no_screen_share = true }})',
        "window_set_prop": 'hl.dispatch(hl.dsp.window.set_prop({ window = "address:<addr>", prop = "no_screen_share", '
                           'value = "1" }))   (value must be a string; boolean true is rejected)',
        "run_with": "hyprctl eval '<lua>'  (runtime only; disable again with { name = ..., enabled = false })"}
    b = None
    for key, pm, method in variants:
        res = {"method": method}
        pill = None
        try:
            if pm == "window":
                # make it float at a known size, runtime rule
                hypr_eval(f'hl.window_rule({{ name = "{rule_name}-float", match = {{ class = "{PILL_APP_ID}" }}, '
                          f'float = true, size = {{ 320, 96 }}, move = {{ 600, 600 }}, pin = true }})')
            pill = start_pill(pm)
            g = pill_geometry(pm)
            if not g:
                res["error"] = "pill did not appear: " + (pill.stderr.read().decode()[-300:] if pill.poll() is not None else "")
                out[key] = res
                continue
            time.sleep(0.8)
            g = pill_geometry(pm)
            res["geometry_logical"] = g
            # 1) setprop for windows (alternative to rules)
            res["rule_applied_via"] = ("hyprctl eval hl.%s_rule" % pm) if method == "rule" else "hyprctl eval set_prop"
            # ---- KMS capture (gsr, monitor) with the rule toggled on mid-recording
            if which("gpu-screen-recorder") and method == "rule":
                rec_k = {}
                at = 2.5

                def apply():
                    rec_k["rule_reply"] = hypr_rule("layer" if pm == "layer" else "window", rule_name,
                                                     "namespace" if pm == "layer" else "class",
                                                     PILL_NAMESPACE if pm == "layer" else PILL_APP_ID)
                    rec_k["rule_applied_after_launch_s"] = round(time.monotonic() - rec_k["_t0"], 2)

                rec_k["_t0"] = time.monotonic()
                clip = gsr_clip(f"t4-kms-{pm}", ["-w", mon["name"]], "mp4", seconds=seconds, rule_hook=apply,
                                rule_at=at)
                rec_k["_t0"] = None
                res["kms_clip"] = {k: clip.get(k) for k in ("cmd", "launch_to_first_frame_s", "error")}
                vp = Path(clip["path"]) if "path" in clip else None
                if vp and vp.exists():
                    v = clip["file"]["video"][0]
                    ratio = v["width"] / (mon["width"] / scale)
                    filt = crop_filter(g, ratio)
                    res["kms"] = {"video_size": [v["width"], v["height"]], "crop_filter": filt}
                    for tag, t in (("before_rule", 1.0), ("after_rule", seconds - 1.2)):
                        c = classify_crop(vp, t, filt)
                        c["image"] = save_crop(vp, t, filt, f"pill-{key}-kms-{tag}.png",
                                               privacy_blur=c["class"].startswith("other"))
                        res["kms"][tag] = c
                    res["kms"]["rule_applied_after_launch_s"] = rec_k.get("rule_applied_after_launch_s")
                    res["kms"]["rule_reply"] = rec_k.get("rule_reply")
                vp and vp.unlink(missing_ok=True)
            # re-arm: disable the rule again so the portal pass starts from visible
            hypr_rule("layer" if pm == "layer" else "window", rule_name, "x", "y", enabled=False)
            time.sleep(0.6)
            # ---- portal capture (own path) with the rule toggled mid-recording
            if os.environ.get("XDG_SESSION_TYPE") == "wayland" and gst_available() and \
                    gst_available().ElementFactory.find("pipewiresrc"):
                b = b or Bus()
                tok = TOKENS / "portal_screencast_token"
                need_picker = not tok.exists()
                if need_picker:
                    notify_picker()
                ses = ScreenCastSession(b)
                try:
                    ses.open(tok, picker_wait=PICKER_WAIT if need_picker else 25)
                    outf = RUNDIR / f"t4-portal-{pm}.webm"
                    pstr = build_pipeline(ses.fd, ses.info["node_id"], outf, fps=15, scale_width=None,
                                          bitrate=6_000_000)
                    rp = {"picker_needed": need_picker, "session": ses.info}
                    t0 = {"t": None}

                    def apply2():
                        if method == "set_prop":
                            rp["rule_reply"] = hypr_eval(
                                'hl.dispatch(hl.dsp.window.set_prop({ window = "address:%s", prop = "no_screen_share", '
                                'value = "1" }))' % g["address"])
                        else:
                            rp["rule_reply"] = hypr_rule("layer" if pm == "layer" else "window", rule_name,
                                                          "namespace" if pm == "layer" else "class",
                                                          PILL_NAMESPACE if pm == "layer" else PILL_APP_ID)
                        rp["rule_applied_s"] = 2.5

                    rp["run"] = run_gst(pstr, seconds, hooks=[(2.5, apply2)])
                    if outf.exists():
                        pr = ffprobe(outf)
                        rp["file"] = {k: pr.get(k) for k in ("valid", "duration_s", "video")}
                        if pr.get("valid"):
                            v = pr["video"][0]
                            ratio = v["width"] / (mon["width"] / scale)
                            filt = crop_filter(g, ratio)
                            rp["crop_filter"] = filt
                            vstart = pr["video"][0]["start_time"] or 0.0
                            for tag, t in (("before_rule", 1.0), ("after_rule", seconds - 1.2)):
                                c = classify_crop(outf, vstart + t, filt)
                                c["image"] = save_crop(outf, vstart + t, filt, f"pill-{key}-portal-{tag}.png",
                                                       privacy_blur=c["class"].startswith("other"))
                                rp[tag] = c
                        outf.unlink(missing_ok=True)
                    res["portal"] = rp
                except Exception as e:
                    res["portal"] = {"error": f"{type(e).__name__}: {e}"}
                finally:
                    ses.close()
        finally:
            hypr_rule("layer" if pm == "layer" else "window", rule_name, "x", "y", enabled=False)
            if pm == "window":
                hypr_eval(f'hl.window_rule({{ name = "{rule_name}-float", enabled = false }})')
            if pill and pill.poll() is None:
                pill.send_signal(signal.SIGTERM)
                try:
                    pill.wait(3)
                except subprocess.TimeoutExpired:
                    pill.kill()
        out[key] = res
    return out


# --------------------------------------------------------------------------
# T5 GlobalShortcuts
# --------------------------------------------------------------------------
def t5_child(register: bool):
    """One GlobalShortcuts attempt in a fresh process (Registry must precede every other call)."""
    Gio, GLib, _ = gi_modules()
    b = Bus()
    r: dict = {"registered_app_id": None}
    if register:
        try:
            b.call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
                   "org.freedesktop.host.portal.Registry", "Register",
                   GLib.Variant("(sa{sv})", (SHORTCUT_APP_ID, {})), reply="()")
            r["registered_app_id"] = SHORTCUT_APP_ID
        except Exception as e:
            r["register_error"] = str(e)
    ver = b.prop(*PORTAL, "org.freedesktop.portal.GlobalShortcuts", "version")
    r["globalshortcuts_version"] = ver
    if ver is None:
        r["skipped"] = "no GlobalShortcuts portal"
        return r
    code, res = b.portal_request("GlobalShortcuts", "CreateSession", lambda t: GLib.Variant("(a{sv})", ({
        "handle_token": GLib.Variant("s", t), "session_handle_token": GLib.Variant("s", "gs" + uuid.uuid4().hex[:8])},)))
    r["create_session"] = {"response": code, "results": {k: str(v) for k, v in res.items()}}
    if code != 0:
        return r
    sh = res["session_handle"]
    r["session_handle"] = sh
    activated = []
    sid = b.bus.signal_subscribe(None, "org.freedesktop.portal.GlobalShortcuts", "Activated", None, None,
                                 Gio.DBusSignalFlags.NONE, lambda *a: activated.append(a[5].unpack()))
    shortcuts = [("toggle", {"description": GLib.Variant("s", "ReelBrief: start/stop recording"),
                             "preferred_trigger": GLib.Variant("s", "CTRL+SHIFT+9")}),
                 ("flag", {"description": GLib.Variant("s", "ReelBrief: drop a flag at this moment"),
                           "preferred_trigger": GLib.Variant("s", "CTRL+SHIFT+8")})]
    t = time.monotonic()
    code, res = b.portal_request("GlobalShortcuts", "BindShortcuts", lambda tok: GLib.Variant(
        "(oa(sa{sv})sa{sv})", (sh, shortcuts, "", {"handle_token": GLib.Variant("s", tok)})), timeout=30)
    r["bind_shortcuts"] = {"response": code, "seconds": round(time.monotonic() - t, 3),
                           "results": json.loads(json.dumps(res, default=str))}
    try:
        _, lst = b.portal_request("GlobalShortcuts", "ListShortcuts", lambda tok: GLib.Variant(
            "(oa{sv})", (sh, {"handle_token": GLib.Variant("s", tok)})), timeout=10)
        r["list_shortcuts"] = json.loads(json.dumps(lst, default=str))
    except Exception as e:
        r["list_shortcuts_error"] = str(e)
    if on_hyprland():
        gs = hyprctl("globalshortcuts")
        r["hyprctl_globalshortcuts_lines"] = [l for l in gs.splitlines() if "reelbrief" in l.lower() or "spike" in l.lower()]
        r["hyprctl_globalshortcuts_total"] = len(gs.splitlines())
        # simulate the keypress path: hyprctl dispatch global <appid>:toggle
        lines = r["hyprctl_globalshortcuts_lines"]
        ident = None
        for l in lines:
            m = re.match(r"(\S+:toggle)\b", l.strip())
            if m:
                ident = m.group(1)
        if ident:
            r["dispatch_reply"] = hyprctl("dispatch", "global", ident).strip()
            b.pump_until(lambda: bool(activated), 3)
            if not activated:
                r["dispatch_lua_reply"] = hypr_eval(f'hl.dispatch(hl.dsp.global("{ident}"))')
                b.pump_until(lambda: bool(activated), 3)
            r["activated_signals"] = json.loads(json.dumps(activated, default=str))
    b.bus.signal_unsubscribe(sid)
    b.close_session(sh)
    time.sleep(0.3)
    if on_hyprland():
        r["hyprctl_globalshortcuts_after_close"] = [
            l for l in hyprctl("globalshortcuts").splitlines() if "reelbrief" in l.lower() or "spike" in l.lower()]
    return r


def t5(rec):
    b = Bus()
    if b.prop(*PORTAL, "org.freedesktop.portal.GlobalShortcuts", "version") is None:
        return {"skipped": "org.freedesktop.portal.GlobalShortcuts not offered by this desktop"}
    out = {}
    # xdp resolves the app id against an installed .desktop file; create a throw-away one for the test only
    desktop = Path.home() / ".local/share/applications" / f"{SHORTCUT_APP_ID}.desktop"
    pre_existing = desktop.exists()
    if not pre_existing:
        desktop.parent.mkdir(parents=True, exist_ok=True)
        desktop.write_text("[Desktop Entry]\nType=Application\nName=ReelBrief spike (temporary)\n"
                           "Exec=/usr/bin/true\nNoDisplay=true\n")
        time.sleep(1.5)
    try:
        out.update(_t5_runs())
    finally:
        if not pre_existing:
            desktop.unlink(missing_ok=True)
    out["bind_syntax_check"] = _bind_syntax_check()
    out["bindings_lua_line"] = {
        "plain_hyprland_lua": 'hl.bind("CTRL + SHIFT + 9", hl.dsp.global("<app_id>:toggle"))',
        "omarchy": 'o.bind("CTRL + SHIFT + 9", "ReelBrief: toggle recording", hl.dsp.global("<app_id>:toggle"))',
        "note": "<app_id> is the id shown by `hyprctl globalshortcuts` (left of the colon)"}
    return out


def _bind_syntax_check():
    """Validate the exact Lua we tell users to add, at runtime and without a key press: bind, read back via
    `hyprctl binds`, unbind. Refuses to touch a key combination that already has a bind."""
    if not on_hyprland():
        return {"skipped": "not Hyprland"}
    before = hyprctl("binds", as_json=True) or []
    if any(b["modmask"] == 5 and b["keycode"] in (17, 18) for b in before):
        return {"skipped": "CTRL+SHIFT+8/9 already bound on this machine"}
    r = {"eval_replies": [
        hypr_eval(f'hl.bind("CTRL + SHIFT + 9", hl.dsp.global("{SHORTCUT_APP_ID}:toggle"), '
                  f'{{ description = "reelbrief-spike-test toggle" }})'),
        hypr_eval(f'hl.bind("CTRL + SHIFT + 8", hl.dsp.global("{SHORTCUT_APP_ID}:flag"), '
                  f'{{ description = "reelbrief-spike-test flag" }})')]}
    mine = [b for b in hyprctl("binds", as_json=True) or [] if "reelbrief-spike-test" in (b.get("description") or "")]
    r["binds_listed"] = [{k: b[k] for k in ("modmask", "keycode", "description", "dispatcher", "arg")} for b in mine]
    r["unbind_replies"] = [hypr_eval('hl.unbind("CTRL + SHIFT + 9")'), hypr_eval('hl.unbind("CTRL + SHIFT + 8")')]
    after = hyprctl("binds", as_json=True) or []
    r["binds_before_after"] = [len(before), len(after)]
    return r


def _t5_runs():
    out = {}
    me = [sys.executable if sys.executable.startswith("/usr/bin") else "/usr/bin/python3", str(Path(__file__).resolve())]
    runs = [("plain_process_no_registry", False, []),
            ("host_registry_Register", True, []),
            ("inside_systemd_scope_app_id", False,
             ["systemd-run", "--user", "--scope", "--quiet", f"--unit=app-{SHORTCUT_APP_ID}-{os.getpid()}.scope"])]
    for label, reg, prefix in runs:
        if prefix and not which("systemd-run"):
            out[label] = {"skipped": "no systemd-run"}
            continue
        rc, o, e = run([*prefix, *me, "_t5", "yes" if reg else "no"], timeout=60, env=hypr_env())
        try:
            out[label] = json.loads(o.strip().splitlines()[-1])
        except Exception:
            out[label] = {"error": (e or o)[-400:]}
    return out


# --------------------------------------------------------------------------
# main
# --------------------------------------------------------------------------
TESTS = {"t0": t0, "t1": t1, "t2": t2, "t3": t3, "t4": t4, "t5": t5}


def idle_inhibit():
    """Hold an org.freedesktop.ScreenSaver inhibit for the run: Omarchy's idle service (and GNOME/KDE) then
    keep the screensaver/lock/DPMS off, which would otherwise blank the capture mid-test.
    A real recorder must do the same while recording. Released automatically when this process exits."""
    try:
        b = Bus()
        if not b.has_owner("org.freedesktop.ScreenSaver"):
            return {"available": False}
        cookie = b.call("org.freedesktop.ScreenSaver", "/org/freedesktop/ScreenSaver", "org.freedesktop.ScreenSaver",
                        "Inhibit", b.GLib.Variant("(ss)", ("ReelBrief spike", "recording test")))[0]
        IDLE_BUS.append(b)  # keep the connection (and with it the inhibit) alive
        return {"available": True, "cookie": cookie}
    except Exception as e:
        return {"available": False, "error": str(e)}


IDLE_BUS: list = []


def perm_ids():
    """Entries in xdg-desktop-portal's `screencast` permission-store table (where restore tokens live)."""
    try:
        b = Bus()
        return set(b.call("org.freedesktop.impl.portal.PermissionStore", "/org/freedesktop/impl/portal/PermissionStore",
                          "org.freedesktop.impl.portal.PermissionStore", "List", b.GLib.Variant("(s)", ("screencast",)))[0])
    except Exception:
        return set()


def perm_forget(ids):
    """Remove screencast grants this run created, so the user's portal state is as we found it."""
    if not ids:
        return []
    b = Bus()
    gone = []
    for i in ids:
        try:
            b.call("org.freedesktop.impl.portal.PermissionStore", "/org/freedesktop/impl/portal/PermissionStore",
                   "org.freedesktop.impl.portal.PermissionStore", "Delete", b.GLib.Variant("(ss)", ("screencast", i)),
                   reply="()")
            gone.append(i)
        except Exception:
            pass
    return gone


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "_pill":
        return run_pill(sys.argv[2])
    if len(sys.argv) > 1 and sys.argv[1] == "_t5":
        try:
            r = t5_child(sys.argv[2] == "yes")
        except Exception as e:
            r = {"error": f"{type(e).__name__}: {str(e)[-300:]}"}
        print(json.dumps(r, default=str))
        return 0
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("tests", nargs="*", default=["all"], help="t0..t5 or all")
    ap.add_argument("--out", default=str(HERE / "results" / f"{os.uname().nodename}-{time.strftime('%Y-%m-%d')}.json"))
    ap.add_argument("--no-picker", action="store_true", help="skip tests that open the portal share picker")
    ap.add_argument("--keep-tokens", action="store_true", help="keep restore tokens between invocations")
    args = ap.parse_args()
    wanted = list(TESTS) if "all" in args.tests else args.tests
    if args.no_picker:
        wanted = [t for t in wanted if t not in ("t2", "t3", "t4")]
    ensure_rundir()
    atexit.register(kill_all)
    outp = Path(args.out)
    outp.parent.mkdir(parents=True, exist_ok=True)
    perms_before = perm_ids()
    inhibit = idle_inhibit()
    data = json.loads(outp.read_text()) if outp.exists() else {}
    data.setdefault("meta", {})["generated"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    data["meta"]["screensaver_inhibit"] = inhibit
    data["meta"]["no_new_privs"] = no_new_privs()
    try:
        for t in wanted:
            log(f"== {t} ...")
            t_start = time.monotonic()
            try:
                data[t] = TESTS[t](RESULTS)
            except Exception as e:
                import traceback
                data[t] = {"error": f"{type(e).__name__}: {e}", "trace": traceback.format_exc()[-800:]}
            data[t]["_seconds"] = round(time.monotonic() - t_start, 1)
            outp.write_text(json.dumps(data, indent=2, default=str))
            purge_media()
    finally:
        kill_all()
        purge_media(forget_tokens=not args.keep_tokens)
        if not args.keep_tokens:
            created = perm_ids() - perms_before
            gone = perm_forget(created)
            if created:
                log(f"removed {len(gone)}/{len(created)} screencast grant(s) created by this run")
    log("wrote", outp)
    return 0


if __name__ == "__main__":
    sys.exit(main())
