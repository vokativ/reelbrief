#!/usr/bin/env python3
"""Decides which Linux distros need an install test today.

Runs daily in CI (≈ 30 s, no containers). For every distro it builds a *fingerprint* from what our
package depends on there:
  * the distro's container image digest (base system: glibc, libstdc++, ...)
  * the version of the distro's ffmpeg package (our one runtime dependency)
and compares it with the fingerprint of the last *passing* test. A distro is tested when:
  * it was never tested, or a run was forced (manual run, packaging change), or
  * its fingerprint changed AND at least `min_days` passed since its last test
    (stops fast-moving distros from running every day), or
  * `max_days` passed since its last test (heartbeat, catches things we don't fingerprint), or
  * its last test failed and `min_days` passed since (a failure is retried, not left until the heartbeat).

Cadence per distro reflects how its users update:
  * Arch: rolling, users update within days → test soon after changes.
  * openSUSE Tumbleweed: rolling, image rebuilt almost daily → at most weekly.
  * Fedora: frequent updates, users update often → every few days at most.
  * Debian stable / Ubuntu LTS: conservative, changes are rare and important (security) → test on change.

Usage:
  distro_watch.py plan   --state state.json [--force all|<id,...>] --out plan.json
  distro_watch.py record --state state.json --plan plan.json --passed <id,...> --failed <id,...> --out state.json
"""
import argparse
import datetime as dt
import functools
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

DISTROS = [
    # id,             image,                  family, min_days, max_days, ffmpeg probe
    {"id": "ubuntu-22.04", "image": "ubuntu:22.04", "family": "deb", "min_days": 1, "max_days": 45, "probe": ("ubuntu", "jammy")},
    {"id": "ubuntu-24.04", "image": "ubuntu:24.04", "family": "deb", "min_days": 1, "max_days": 45, "probe": ("ubuntu", "noble")},
    {"id": "ubuntu-26.04", "image": "ubuntu:26.04", "family": "deb", "min_days": 1, "max_days": 45, "probe": ("ubuntu", "resolute")},
    {"id": "debian-12", "image": "debian:12", "family": "deb", "min_days": 1, "max_days": 60, "probe": ("debian", "bookworm")},
    {"id": "debian-13", "image": "debian:13", "family": "deb", "min_days": 1, "max_days": 60, "probe": ("debian", "trixie")},
    {"id": "fedora-44", "image": "fedora:44", "family": "rpm", "min_days": 3, "max_days": 30, "probe": ("fedora", "f44")},
    {"id": "fedora-45", "image": "fedora:45", "family": "rpm", "min_days": 3, "max_days": 30, "probe": ("fedora", "f45")},
    {"id": "tumbleweed", "image": "opensuse/tumbleweed", "family": "suse", "min_days": 7, "max_days": 21, "probe": None},
    {"id": "arch", "image": "archlinux:latest", "family": "arch", "min_days": 2, "max_days": 14, "probe": ("arch", None)},
]

TIMEOUT = 20


@functools.lru_cache(maxsize=None)
def get_json(url):
    req = urllib.request.Request(url, headers={"User-Agent": "reelbrief-ci"})
    with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
        return json.load(r)


def image_digest(image):
    repo, _, tag = image.partition(":")
    tag = tag or "latest"
    if "/" not in repo:
        repo = f"library/{repo}"
    token = get_json(
        "https://auth.docker.io/token?service=registry.docker.io&scope=" + urllib.parse.quote(f"repository:{repo}:pull")
    )["token"]
    req = urllib.request.Request(
        f"https://registry-1.docker.io/v2/{repo}/manifests/{tag}",
        method="HEAD",
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json",
            "User-Agent": "reelbrief-ci",
        },
    )
    with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
        return r.headers.get("Docker-Content-Digest", "")


def ffmpeg_version(probe):
    if probe is None:
        return "-"
    kind, release = probe
    if kind == "arch":
        r = get_json("https://archlinux.org/packages/search/json/?name=ffmpeg")["results"][0]
        return f"{r['epoch']}:{r['pkgver']}-{r['pkgrel']}"
    if kind == "fedora":
        r = get_json(f"https://mdapi.fedoraproject.org/{release}/pkg/ffmpeg-free")
        return f"{r['version']}-{r['release']}"
    if kind == "debian":
        versions = get_json("https://sources.debian.org/api/src/ffmpeg/")["versions"]
        hits = [v["version"] for v in versions if any(s == release or s.startswith(release + "-") for s in v["suites"])]
        return ",".join(sorted(hits)) or "none"
    if kind == "ubuntu":
        series = f"https://api.launchpad.net/1.0/ubuntu/{release}"
        url = ("https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedSources"
               "&source_name=ffmpeg&exact_match=true&status=Published&distro_series=" + urllib.parse.quote(series, safe=""))
        entries = get_json(url)["entries"]
        return ",".join(sorted(f"{e['source_package_version']}@{e['pocket']}" for e in entries)) or "none"
    raise ValueError(kind)


def fingerprint(distro):
    parts = []
    for name, fn in (("image", lambda: image_digest(distro["image"])), ("ffmpeg", lambda: ffmpeg_version(distro["probe"]))):
        try:
            parts.append(f"{name}={fn()}")
        except (urllib.error.URLError, KeyError, IndexError, ValueError, TimeoutError) as e:
            # A flaky API must not trigger (or block) runs: mark it unknown and let max_days decide
            print(f"::warning::{distro['id']}: could not read {name}: {e}", file=sys.stderr)
            parts.append(f"{name}=?")
    return ";".join(parts)


def load(path):
    if path and os.path.exists(path):
        with open(path) as f:
            return json.load(f)
    return {}


def plan(args):
    state = load(args.state)
    now = dt.datetime.now(dt.timezone.utc)
    forced = set()
    if args.force == "all":
        forced = {d["id"] for d in DISTROS}
    elif args.force:
        forced = set(args.force.split(","))

    selected, report = [], []
    for d in DISTROS:
        fp = fingerprint(d)
        prev = state.get(d["id"], {})
        last_run = dt.datetime.fromisoformat(prev["last_run"]) if prev.get("last_run") else None
        days = (now - last_run).total_seconds() / 86400 if last_run else None
        changed = "?" not in fp and fp != prev.get("fingerprint")

        if d["id"] in forced:
            reason = "forced"
        elif last_run is None:
            reason = "never tested"
        elif changed and days >= d["min_days"]:
            reason = "dependencies changed"
        elif prev.get("last_failure") and days >= d["min_days"]:
            reason = "retry after failure"
        elif days >= d["max_days"]:
            reason = f"heartbeat ({d['max_days']} days)"
        else:
            reason = None

        report.append((d["id"], reason or ("changed, waiting" if changed else "no change"),
                       f"{days:.1f}d" if days is not None else "-", fp))
        if reason:
            selected.append({"id": d["id"], "image": d["image"], "family": d["family"], "fingerprint": fp, "reason": reason})

    width = max(len(r[0]) for r in report)
    for distro_id, reason, age, fp in report:
        print(f"{distro_id:<{width}}  {reason:<22} last test {age:>6}   {fp}")

    with open(args.out, "w") as f:
        json.dump({"include": selected}, f)
    gh_out = os.environ.get("GITHUB_OUTPUT")
    if gh_out:
        with open(gh_out, "a") as f:
            f.write(f"matrix={json.dumps({'include': selected})}\n")
            f.write(f"any={'true' if selected else 'false'}\n")


def record(args):
    state = load(args.state)
    planned = {p["id"]: p for p in load(args.plan).get("include", [])}
    now = dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")
    for distro_id in filter(None, (args.passed or "").split(",")):
        if distro_id in planned:
            state[distro_id] = {"fingerprint": planned[distro_id]["fingerprint"], "last_run": now}
    for distro_id in filter(None, (args.failed or "").split(",")):
        # Keep the old fingerprint so it is retried; count the attempt so min_days still applies
        entry = state.get(distro_id, {})
        entry["last_run"] = now
        entry["last_failure"] = now
        state[distro_id] = entry
    with open(args.out, "w") as f:
        json.dump(state, f, indent=2, sort_keys=True)
    print(json.dumps(state, indent=2, sort_keys=True))


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--state")
    p.add_argument("--force", default="")
    p.add_argument("--out", required=True)
    r = sub.add_parser("record")
    r.add_argument("--state")
    r.add_argument("--plan", required=True)
    r.add_argument("--passed", default="")
    r.add_argument("--failed", default="")
    r.add_argument("--out", required=True)
    args = ap.parse_args()
    plan(args) if args.cmd == "plan" else record(args)


if __name__ == "__main__":
    main()
