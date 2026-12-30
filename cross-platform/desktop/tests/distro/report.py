#!/usr/bin/env python3
"""Turn results/<id>/summary.env into results/<date>.md. Usage: report.py <results dir>"""
import datetime
import os
import sys

res = sys.argv[1]
BUILD_ORDER = ["arch", "fedora", "ubuntu2404", "ubuntu2604", "debian13", "tumbleweed", "mint22"]
COMP_ORDER = ["kde", "gnome", "sway", "x11"]
BASE = {"kde": "arch (Plasma/KWin)", "gnome": "fedora (GNOME)", "sway": "debian13 (sway)", "x11": "mint22 (Mint 22.3)"}


def load(i):
    path = os.path.join(res, i, "summary.env")
    if not os.path.exists(path):
        return None
    d, issues = {}, []
    for line in open(path, errors="replace"):
        line = line.rstrip("\n")
        if "=" not in line:
            continue
        k, v = line.split("=", 1)
        if k == "ISSUE":
            issues.append(v)
        else:
            d[k] = v
    d["_issues"] = issues
    return d


def esc(s):
    return str(s).replace("|", "\\|").replace("\n", " ")


def tested_label(d, is_comp=False):
    date = d.get("DATE", "")[:10] or "?"
    if is_comp:
        ver = "1.2.0" if date >= "2026-12-30" else "pre-1.2.0"
    else:
        raw = d.get("VERSION_OUTPUT", "").strip()
        ver = raw.removeprefix("reelbrief-desktop ").strip() if raw else "?"
    return f"{ver} ({date})"


def shots(i):
    d = os.path.join(res, i, "shots")
    if not os.path.isdir(d):
        return []
    return sorted(f for f in os.listdir(d) if f.endswith(".png"))


builds = {i: load(i) for i in BUILD_ORDER}
comps = {i: load(i) for i in COMP_ORDER}
out = []
out.append("# Distro and desktop test results\n")
out.append("Generated %s from `results/<id>/summary.env` by `report.py`; produced by `tests/distro/run.sh`. "
           "What the checks prove and what they cannot: see `README.md`.\n" % datetime.datetime.now().strftime("%Y-%m-%d %H:%M"))

out.append("## Build matrix (offscreen: configure, build, ctest, `--screenshot`)\n")
out.append("| distro (image) | tested | Qt | LayerShellQt | QtDBus | build | tests | `--screenshot` | PNGs equal to docs/shots | issues |")
out.append("|---|---|---|---|---|---|---|---|---|---|")
for i in BUILD_ORDER:
    d = builds[i]
    if d is None:
        continue
    issues = []
    if d.get("BUILD") not in ("pass", None):
        issues.append("build: " + d.get("BUILD_ERRORS", d["BUILD"]))
    if d.get("TESTS") == "FAIL":
        issues.append("tests: " + d.get("TEST_ERRORS", ""))
    if d.get("MISSING_LIBS", "").strip():
        issues.append("missing libs: " + d["MISSING_LIBS"])
    if d.get("RUN_RC"):
        issues.append("container exited %s (124/137 = timeout)" % d["RUN_RC"])
    out.append("| %s (%s) | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
        i, esc(d.get("OS", "?")), tested_label(d, False), d.get("QT_VERSION", "?"), d.get("LAYER_SHELL", "?"), d.get("DBUS", "?"),
        d.get("BUILD", "?"), (d.get("TESTS", "-") + " (" + d.get("TEST_DETAIL", "").strip() + ")") if d.get("TEST_DETAIL") else d.get("TESTS", "-"),
        d.get("SHOTS", "-"), d.get("SHOTS_IDENTICAL_TO_DOCS", "-"), esc("; ".join(issues)) or "none"))
out.append("")

out.append("## Desktops and compositors (headless, inside containers)\n")
out.append("Each desktop runs twice: `nohost` = no StatusNotifier tray host in the session, `host` = a tray host (real where the "
           "container can run one, otherwise a mock watcher). Commands = `--status/--toggle/--flag/--panel/--copy/--toggle/--quit` replies, "
           "exit codes, the stderr contract, `--quit` exit 0 and exit 2 afterwards.\n")
out.append("| desktop | tested | compositor | image base | Qt | LayerShellQt | build | pill-surface (nohost / host) | expected | layer-shell global | commands (nohost / host) | screen grabs | issues |")
out.append("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
for i in COMP_ORDER:
    d = comps[i]
    if d is None:
        continue
    expected = {"kde": "layer-shell", "sway": "layer-shell", "gnome": "window", "x11": "window"}[i]
    issues = list(d["_issues"])
    if d.get("BUILD") != "pass":
        issues.insert(0, "build: " + d.get("BUILD_ERRORS", d.get("BUILD", "?")))
    if d.get("RUN_RC"):
        issues.append("container exited %s (124/137 = timeout)" % d["RUN_RC"])
    out.append("| %s | %s | %s | %s | %s | %s | %s | %s / %s | %s | %s | %s / %s | %s / %s | %s |" % (
        esc(d.get("DESKTOP", i)), tested_label(d, True), esc(d.get("COMPOSITOR", "?")), BASE[i], d.get("QT_VERSION", "?"), d.get("LAYER_SHELL", "?"),
        d.get("BUILD", "?"), d.get("nohost_SURFACE", "-"), d.get("host_SURFACE", "-"), expected,
        d.get("nohost_LAYER_SHELL_GLOBAL", "n/a (X11)"),
        d.get("nohost_COMMANDS", "-"), d.get("host_COMMANDS", "-"),
        esc(d.get("nohost_SHOTS", "-")), esc(d.get("host_SHOTS", "-")), esc("<br>".join(issues)) or "none"))
out.append("")

out.append("## Details per desktop\n")
for i in COMP_ORDER:
    d = comps[i]
    if d is None:
        continue
    out.append("### %s\n" % i)
    for v in ("nohost", "host"):
        out.append("* **%s** (tray host: %s)" % (v, esc(d.get(v + "_TRAY_HOST", "-"))))
        for key, label in (("START", "app start"), ("SURFACE", "pill-surface"), ("COMMANDS", "commands"), ("QUIT_RC", "exit code after --quit"),
                           ("LAYER_SHELL_GLOBAL", "zwlr_layer_shell_v1 offered"), ("GLOBALS", "relevant Wayland globals"),
                           ("X11_WINDOWS", "X11 window properties"), ("STDERR_EXTRA", "extra stderr"), ("TRAY", "tray host saw"), ("SHOTS", "grabbed screenshots")):
            val = d.get("%s_%s" % (v, key))
            if val not in (None, ""):
                out.append("  * %s: `%s`" % (label, esc(val)))
    pngs = shots(i)
    if pngs:
        out.append("")
        out.append("Screenshots: " + ", ".join("[%s](%s/shots/%s)" % (p[:-4], i, p) for p in pngs))
    out.append("")

out.append("## Screenshots\n")
out.append("Offscreen `--screenshot` output per distro: `results/<distro>/shots/*.png`; live grabs from a compositor: "
           "`results/<kde|gnome|sway|x11>/shots/*.png`.\n")
for i in BUILD_ORDER:
    if shots(i):
        out.append("* %s: %d PNGs" % (i, len(shots(i))))
for i in COMP_ORDER:
    if shots(i):
        out.append("* %s (live): %s" % (i, ", ".join(shots(i))))

notes = os.path.join(res, "notes.md")
if os.path.exists(notes):
    out.append("")
    out.append(open(notes).read().rstrip("\n"))

name = os.path.join(res, datetime.date.today().isoformat() + ".md")
open(name, "w").write("\n".join(out) + "\n")
print("wrote", name)
