#!/usr/bin/env python3
"""Runtime measurements for the README table. Run from the spike folder after a build."""
import os, subprocess, time, signal, glob, sys

BIN = "./build/reelbrief-qtquick"
os.environ.setdefault("HYPRLAND_INSTANCE_SIGNATURE",
    sorted(os.listdir(os.environ["XDG_RUNTIME_DIR"] + "/hypr"), key=lambda n: -os.stat(os.environ["XDG_RUNTIME_DIR"] + "/hypr/" + n).st_mtime)[0])
CLK = os.sysconf("SC_CLK_TCK")

def sh(cmd): return subprocess.run(cmd, shell=True, capture_output=True, text=True).stdout
def status(pid, key):
    for l in open(f"/proc/{pid}/status"):
        if l.startswith(key): return int(l.split()[1])
def pss(pid):
    for l in open(f"/proc/{pid}/smaps_rollup"):
        if l.startswith("Pss:"): return int(l.split()[1])
def cpu_ticks(pid):
    f = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
    return int(f[11]) + int(f[12])
def layers():
    return sh("hyprctl layers -j")
def cpu_pct(pid, secs):
    a, t = cpu_ticks(pid), time.time(); time.sleep(secs)
    return (cpu_ticks(pid) - a) / CLK / (time.time() - t) * 100

def start(env=None):
    e = dict(os.environ); e.update(env or {})
    # watch SNI registrations with timestamps (startup-to-tray-visible)
    mon = subprocess.Popen("exec stdbuf -oL busctl --user monitor --match \"type='signal',member='StatusNotifierItemRegistered'\" 2>/dev/null",
                           shell=True, stdout=subprocess.PIPE, text=True)
    time.sleep(0.5)
    t0 = time.time()
    p = subprocess.Popen([BIN], env=e, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return p, mon, t0

def tray_time(mon, t0):
    import select
    end = time.time() + 5
    while time.time() < end:
        r, _, _ = select.select([mon.stdout], [], [], 0.05)
        if r:
            line = mon.stdout.readline()
            if "Type=signal" in line:
                return time.time() - t0
    return None

def stop(p, mon):
    subprocess.run([BIN, "--quit"], capture_output=True)
    try: p.wait(3)
    except Exception: p.kill()
    subprocess.run("pkill -f 'busctl --user monitor' ", shell=True)
    mon.kill()

res = {}
if "startup" in sys.argv:
    pass
# startup, 3 runs
ts = []
for _ in range(3):
    p, mon, t0 = start()
    ts.append(tray_time(mon, t0)); time.sleep(0.5); stop(p, mon); time.sleep(0.5)
res["startup_to_tray_s"] = ts

if "startup" in sys.argv:
    print(res); sys.exit()
p, mon, t0 = start(); tray_time(mon, t0); time.sleep(4)
pid = p.pid
res["idle_rss_kb"] = status(pid, "VmRSS"); res["idle_pss_kb"] = pss(pid)
res["idle_cpu_pct"] = cpu_pct(pid, 5)
# pill
t = time.time(); subprocess.run([BIN, "--toggle"], capture_output=True)
while "reelbrief-pill" not in layers() and time.time() - t < 5: pass
res["pill_first_show_s"] = time.time() - t
time.sleep(4)
res["pill_rss_kb"] = status(pid, "VmRSS"); res["pill_pss_kb"] = pss(pid)
res["pill_cpu_pulsing_pct"] = cpu_pct(pid, 20)
# stop -> start again (second show latency)
subprocess.run([BIN, "--toggle"], capture_output=True); time.sleep(1.5)
res["after_hide_rss_kb"] = status(pid, "VmRSS")
t = time.time(); subprocess.run([BIN, "--toggle"], capture_output=True)
while "reelbrief-pill" not in layers() and time.time() - t < 5: pass
res["pill_second_show_s"] = time.time() - t
subprocess.run([BIN, "--toggle"], capture_output=True)
# panel
t = time.time(); subprocess.run([BIN, "--panel"], capture_output=True)
while "reelbrief-panel" not in layers() and time.time() - t < 5: pass
res["panel_show_s"] = time.time() - t
time.sleep(3); res["panel_rss_kb"] = status(pid, "VmRSS")
subprocess.run([BIN, "--panel"], capture_output=True)
stop(p, mon)

# reduced motion CPU
p, mon, t0 = start({"REELBRIEF_REDUCED_MOTION": "1"}); tray_time(mon, t0); time.sleep(2)
subprocess.run([BIN, "--toggle"], capture_output=True); time.sleep(4)
res["pill_cpu_reduced_motion_pct"] = cpu_pct(p.pid, 20)
res["pill_rss_reduced_motion_kb"] = status(p.pid, "VmRSS")
subprocess.run([BIN, "--toggle"], capture_output=True); stop(p, mon)

for k, v in res.items(): print(f"{k}: {v}")
