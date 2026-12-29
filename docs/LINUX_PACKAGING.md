# Linux Packaging Plan

**Decision (2026-12-07):** ship native packages, not Flatpak. `.deb` (Debian/Ubuntu), `.rpm` (Fedora), and an
Arch `PKGBUILD` (AUR). The AppImage stays as an extra. Keep them working with pinned build tools and an
install test that runs when a distro's dependencies change.

Why not Flatpak (for now): ReelBrief needs real project-folder paths in the AI prompt, host tools (`adb`, `scrcpy`),
and a `reelbrief-cli` on `PATH` — all friction in a sandbox — and the first install pulls a large runtime.

## What's pinned

| Thing | Where | Why |
|---|---|---|
| Rust toolchain `1.100.1` | `cross-platform/rust-toolchain.toml` | Same compiler everywhere |
| Crate versions | `cross-platform/Cargo.lock` (commit it) + `--locked` | No surprise dependency updates |
| `cargo-deb 3.8.0`, `cargo-generate-rpm 0.21.1` | both workflows | Packaging tool changes can't break releases |
| Build host `ubuntu-22.04` | `linux-distros.yml` | Oldest glibc → binary runs on all newer distros |

Bump them on purpose (one PR per bump); the distro check tells us if the bump is safe.

## Change-driven install check — `.github/workflows/linux-distros.yml`

Instead of testing on a fixed schedule, a **daily ~1-minute plan job** (`.github/scripts/distro_watch.py`,
no containers) fingerprints every distro from what our package depends on there:

- the distro's **container image digest** (base system: glibc, libstdc++, OpenSSL…)
- the version of the distro's **ffmpeg** package (our runtime dependency), read from the distro's own API
  (archlinux.org, Fedora mdapi, sources.debian.org, Launchpad)

A distro gets a real test (install the package in a clean container + make a brief from a generated video
with a flag) only when its fingerprint changed, or when a heartbeat is due:

| Distro | Users update… | Test after a change, at most every | Heartbeat (test anyway) |
|---|---|---|---|
| Arch | within days (rolling) | 2 days | 14 days |
| Fedora 44 / 45 | often (frequent updates; we also see `updates-testing` early) | 3 days | 30 days |
| openSUSE Tumbleweed | often (rolling, image rebuilt ~daily) | 7 days | 21 days |
| Ubuntu 22.04 / 24.04 / 26.04 LTS | rarely; changes are security fixes | 1 day | 45 days |
| Debian 12 / 13 | rarely (point releases) | 1 day | 60 days |

Manual runs (`force: all` or `arch,fedora-45`), PRs touching packaging, and release tags test every distro.
A failed distro is retried after its minimum gap and opens/updates a `linux-ci` issue.
Packages are built once per source change (cached by a hash of the Rust sources + packaging files).
Results are remembered in the Actions cache (`.ci-state/distros.json`); if the cache is ever lost,
the next run simply tests everything once.

Tested locally (2026-12-07): the planner against the live APIs (all 9 distros fingerprinted, ~16 s),
the plan → record → plan cycle (no change → nothing runs; Arch ffmpeg change after 3 days → only Arch runs;
a failure waits out the minimum gap), and the brief smoke test against the Rust CLI.
The workflow itself has **not run on GitHub yet** — expect a first round of fixes (container quirks).

### Budget

The repo is private, so Actions minutes count (Linux = 1×; GitHub Free includes 2,000 min/month, Pro 3,000).
Each job is billed rounded up to a whole minute.

| Part | Estimate per month |
|---|---|
| Daily plan job | ≈ 30 min |
| Install tests (≈ 25–35 distro runs × ~3 min, mostly Arch/Fedora/Tumbleweed) | ≈ 75–105 min |
| Build (only when code changed; otherwise a ~1 min cache hit) + record jobs on test days | ≈ 30–70 min |
| **Total** | **≈ 140–210 min** (similar to a fixed weekly run, but tests happen when something actually changed) |

## Known gaps
- **The tray app (`reelbrief-desktop`, Qt Quick) is packaged only in the Arch `PKGBUILD`.** The `.deb`, `.rpm` and AppImage still ship `reelbrief-cli` alone, and their launcher entry starts the CLI in a terminal. Adding the app there means a Qt 6 build step per distro (Ubuntu 24.04 / Mint 22 ship Qt 6.4, the floor `desktop.yml` already tests) and `Depends: qt6 runtime` lines.
- **openSUSE:** the `.rpm` requires the files `/usr/bin/ffmpeg` and `/usr/bin/ffprobe` rather than a package name, so dnf and zypper each find whichever ffmpeg package the distro or RPM Fusion provides.
- **AUR:** ReelBrief is not published to the AUR. The Arch recipe pins `reelbrief-X.Y.Z.tar.gz`, a source archive attached to the release (see "Arch release").
- **APT/DNF repositories** for automatic updates (e.g. a GitHub Pages–hosted repo or Cloudsmith/packagecloud) are not set up yet — today users download packages from Releases.
- **Signing:** the Arch packages attached to releases are unsigned (only their SHA-256 is in the release notes). Signing needs a dedicated release key (`makepkg --sign --key <fingerprint>` or a detached `.sig`) and a trusted place to publish its fingerprint; revisit together with installing through a package manager (AUR or our own repository).
- **Whisper:** on Arch, `whisper-cpp` (in extra) is a dependency of the package, and Setup in the app downloads the voice model. Elsewhere it is an external install: Debian 14 and Ubuntu 26.10+ have `whisper.cpp-tools`; Fedora's `whisper-cpp` has no command-line tool, so it must be built from source.

## Arch release

The source archive leaves the PKGBUILD out, so its checksum can go into the PKGBUILD before the tag exists. It is made
from the tree, not the commit, with a fixed date: the same files give the same archive. Any later change under
`cross-platform/`, `Resources/`, `LICENSE` or `NOTICE` needs a new archive and checksum.

```sh
V=1.1.0
git archive --format=tar.gz --mtime=2026-12-29T00:00:00Z --prefix=reelbrief-$V/ -o reelbrief-$V.tar.gz 'HEAD^{tree}' \
  cross-platform Resources LICENSE NOTICE ':!cross-platform/packaging/linux/PKGBUILD'
sha256sum reelbrief-$V.tar.gz    # goes into sha256sums, then commit
```

Put the archive next to the PKGBUILD in a clean, updated Arch container and run `makepkg` as a normal user (its tests
run too). Install the package in a second clean container and upgrade the previous release in a third. After merging,
tag, then attach the archive and the `.pkg.tar.zst` to the release.

### Next

- Make prebuilt Arch packages resilient to Qt updates. The compiled QML currently uses private Qt symbols; verify that a package built against one Qt 6 minor still launches after upgrading to the next.
