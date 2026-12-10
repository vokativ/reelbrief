# Signing & Distribution Guide (macOS, Windows & Linux)

ReelBrief is a 100% local app. To install cleanly without scary OS security warnings, each platform has its own trust path. This guide covers the exact steps, costs, and trade-offs for all three.

---

## 1. macOS (Direct Distribution with Apple Developer ID)

### Why Direct Distribution (Not the Mac App Store)
The Mac App Store requires App Sandbox. App Sandbox blocks core parts of ReelBrief:
- Spawning local CLI tools (`ffmpeg`, `whisper-cli`, `adb`, `scrcpy`).
- Writing feedback folders freely into any project directory on disk.
- Registering global hotkeys (`⌘⇧9`) across all apps.

Use **Apple Developer ID + Notarization** instead. Users download a `.dmg` or `.zip`, drag `ReelBrief.app` to Applications, and open it with **zero Gatekeeper warnings**.

### Step-by-Step: Sign, Notarize & Staple

1. **Create a Developer ID Application certificate** in Xcode (*Settings → Accounts → Manage Certificates → + → Developer ID Application*) or at `developer.apple.com`.
2. **Store notarization credentials once** in your Mac Keychain:
   ```bash
   xcrun notarytool store-credentials "ReelBriefNotary" \
     --apple-id "you@example.com" \
     --team-id "YOUR_TEAM_ID" \
     --password "app-specific-password"
   ```
3. **Set the version before building a release candidate.** In `Resources/Info.plist`, increment `CFBundleVersion` for each newly built candidate you submit to Apple. For a new public release after `1.0.0`, also advance `CFBundleShortVersionString` and use the matching GitHub tag (`1.0.1` → `v1.0.1`, for example). Checking, retrying, or stapling the same file does not require a version bump.
4. **Build, sign, package, notarize, and staple** using `scripts/release-macos.sh`:
   ```bash
   SIGN_IDENTITY="Developer ID Application: Your Name (YOUR_TEAM_ID)" \
   NOTARY_PROFILE="ReelBriefNotary" \
     ./scripts/release-macos.sh
   ```
   Under the hood, `scripts/build-app.sh` signs with Hardened Runtime:
   ```bash
   codesign --deep --force --options runtime --timestamp \
     --entitlements Resources/ReelBrief.entitlements \
     --sign "$SIGN_IDENTITY" \
     ~/Applications/ReelBrief.app
   ```
   `release-macos.sh` uses the app's `CFBundleShortVersionString` in the DMG name (for example, `dist/ReelBrief-1.0.0-macos.dmg`). It signs and submits the DMG, staples and validates the ticket, then runs a Gatekeeper check. Attach the finished DMG to the matching GitHub Release (see [Releasing a Version](#4-releasing-a-version-all-platforms)). The ticket covers the app inside the DMG; no separate staple is needed. The build is Apple silicon (`arm64`) only; say so in the release notes.

### Which Build Did Apple Notarize?
The version identifies the release, not the exact uploaded file. To check a local DMG against Apple's record, list submissions:

```bash
xcrun notarytool history --keychain-profile ReelBriefNotary
```

Replace `PASTE_SUBMISSION_UUID_HERE` with the ID from the history and set `dmg` to the local file you want to verify:

```bash
submission_id=PASTE_SUBMISSION_UUID_HERE
dmg=dist/ReelBrief-1.0.0-macos.dmg
xcrun notarytool log "$submission_id" --keychain-profile ReelBriefNotary
shasum -a 256 "$dmg"
```

Check that the log says `Accepted` and its `sha256` matches the local hash **before** stapling. Stapling changes the file's hash; renaming alone does not.

### Offline Launches: Staple the Ticket
Submitting and stapling require internet access on the release Mac. The stapled ticket lets Gatekeeper verify notarization on the user's Mac without fetching the ticket from Apple.

```bash
dmg=dist/ReelBrief-1.0.0-macos.dmg
xcrun stapler staple "$dmg" && xcrun stapler validate "$dmg"
```

If the release script stops after submission, check the existing file against Apple's log and staple it once accepted. You can rename an accepted DMG before or after stapling without resubmitting. Do not rebuild or re-sign it just to change the filename.

### Bonus: No More Permission Resets on Updates
Ad-hoc signed builds (`--sign -`) change their code-directory hash (`cdhash`) every time you recompile. macOS TCC treats each new build as a stranger and forgets your Screen Recording and Microphone permissions.

A **Developer ID** signature binds permissions to your Team ID + Bundle ID (`com.reelbrief.app`). Users grant permissions once and keep them across updates.

### About the macOS 15+ "Bypass Private Window Picker" Popup
On macOS 15 (Sequoia) and newer, the first time ReelBrief records directly, macOS shows:
> *"ReelBrief is requesting to bypass the system private window picker and directly access your screen and audio."*

- **Why it happens**: Even **notarized** apps (OBS, CleanShot X, Loom) trigger this recurring consent prompt when they use `SCShareableContent` + `SCStream` directly.
- **The trade-off vs. `SCContentSharingPicker`**:
  - **Direct `SCStream` (ReelBrief's current path)**: Gives instant 1-click / `⌘⇧9` recording of your chosen display, at the cost of Apple's periodic "Allow" prompt.
  - **Apple's `SCContentSharingPicker`**: Eliminates the "bypass" prompt completely, **but** forces Apple's system picker modal to appear every time you start a recording so you manually pick a screen or window.
- **Recommendation**: Keep direct `SCStream` as default for fast 1-click recording, warn users calmly in Setup, and optionally add a *"Use macOS Window Picker"* toggle in `Advanced` later for privacy-strict users.

---

## 2. Windows (Beating Microsoft SmartScreen)

> **Decision (2026-12-07), confirmed 2026-12-10:** Windows ships **only through the Microsoft Store (MSIX)**. The Partner
> Center account is an **Individual** account registered in **Singapore**, so Azure Artifact Signing isn't available
> (individuals: US and Canada only), and a paid OV certificate isn't worth it while the Store signs for free. No
> direct `.msi`/`.exe` downloads for now. MSIX also gives toasts an app identity (AUMID).

Unsigned `.exe` / `.msi` files trigger the blue **"Windows protected your PC"** SmartScreen blocker. You have three ways to solve it:

| Path | Cost (2026) | Eligibility | SmartScreen Trust | Best For |
| :--- | :--- | :--- | :--- | :--- |
| **Microsoft Store (MSIX)** via Partner Center | **$0 (Free)** | Global (individuals & companies) | **Instant — Zero SmartScreen warnings** *(Microsoft signs the package)* | **#1 Recommended** — easiest, free, instant trust, auto-updates |
| **Azure Artifact Signing** *(formerly Azure Trusted Signing)* | **$9.99/mo** (Basic: 5,000 signs/mo; requires paid Azure Pay-As-You-Go) | Individuals: **US & Canada only** · Businesses: US, Canada, EU, UK (3+ yrs verifiable history) | Builds reputation over initial downloads (no USB token needed; cloud CI/CD ready) | Direct `.msi`/`.exe` downloads outside the Store |
| **Traditional OV / EV Code Signing Cert** (DigiCert, Sectigo, SSL.com) | **~$250–$600/yr** | Global (requires hardware USB token or cloud HSM) | EV/OV certs build reputation; slower & pricier than Azure Artifact Signing | Direct `.exe`/`.msi` if outside US/Canada and not using the Store |

### Recommended Windows Path: Microsoft Store (MSIX) First

1. **Partner Center and the app name.** Done: the product is reserved and its identity is in `AppxManifest.xml` (see [Partner Center account and product identity](#partner-center-account-and-product-identity) below). The first submission is due by **2027-03-10**.
2. **Tile images** (only when `Resources\AppIcon.png` changes): `cross-platform\packaging\windows\make-assets.ps1` regenerates every scale and target size in `packaging\windows\Assets`; the PNGs are committed.
3. **Build the `.msix`** on Windows (Qt 6.8 MSVC kit **with the Qt Multimedia module** (`modules: qtmultimedia` in `install-qt-action`, or `aqt install-qt windows desktop 6.8.3 win64_msvc2022_64 -m qtmultimedia`), Visual Studio Build Tools with the C++ workload, Rust, Windows SDK):
   ```powershell
   cd cross-platform\desktop
   cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DREELBRIEF_BUILD_TESTS=OFF "-DCMAKE_PREFIX_PATH=$env:QT_ROOT_DIR"
   cmake --build build
   .\tools\stage-windows.ps1 -BuildDir build -OutDir stage            # Qt DLLs and plugins, Visual C++ runtime, licences
   cd ..
   .\packaging\windows\fetch-tools.ps1                                # FFmpeg, whisper.cpp, speech models -> target\bundled-tools
   .\packaging\windows\build-msix.ps1 -DesktopStage desktop\stage -ToolsDir target\bundled-tools -Version 1.0.0.0 -Store
   ```
   The package holds the tray app (`reelbrief-desktop.exe` + Qt DLLs via `windeployqt`), `reelbrief-cli.exe`, and, because the speech model is core functionality, everything the notes need, so users install nothing else for a voice brief: `tools\` (`ffmpeg.exe`, `ffprobe.exe` from the BtbN **LGPL** shared FFmpeg build, CPU `whisper-cli.exe` and their DLLs), `models\` (`ggml-base.en.bin`, `ggml-silero-v5.1.2.bin`) and `licenses\` (their licence texts plus `BUNDLED-COMPONENTS.txt` with versions and SHA-256). `fetch-tools.ps1` verifies every download against a pinned SHA-256 (FFmpeg: against the checksums file BtbN publishes with the build, or `-FfmpegSha256`) and fails on any mismatch. `adb` and `scrcpy` for phone mode are **not** bundled: users install them with `winget install -e --id Genymobile.scrcpy` (scrcpy ships adb). `build-msix.ps1` also runs `makepri` (so Windows picks the right tile for the display scale) and packs `dist\ReelBrief-<version>-x64.msix`, printing its SHA-256. `AppxManifest.xml` holds the Store identity, so `-Store` needs no identity parameters; it only refuses a placeholder identity or the development publisher. `-IdentityName`, `-Publisher` and `-PublisherDisplayName` still override the manifest (another Partner Center product, a test build). The release workflow (`cross-platform.yml`, `package-windows`) runs the same steps and builds with `-Store` when the repository variable `MSIX_PUBLISHER` is set (optionally with `MSIX_IDENTITY_NAME` and `MSIX_PUBLISHER_DISPLAY_NAME`; Settings, Secrets and variables, Actions, Variables). See [WINDOWS_HANDOFF.md](WINDOWS_HANDOFF.md) for what is still open.
   After install, `reelbrief-cli` works from any console through an app execution alias (Settings, Apps, Advanced app settings, App execution aliases). The manifest has one `Application`, as the Store requires, and the schema allows one alias extension per application, so the tray app has no alias; start it from the Start menu.
4. **Declare `runFullTrust` once in Partner Center**: Under *Submission → Properties → Restricted capabilities*, note that ReelBrief is a local desktop screen recorder and transcription utility that needs `runFullTrust` to capture screens and run its bundled `ffmpeg`/`whisper-cli`. This is routine for Win32/Rust desktop apps. The `microphone` capability is not restricted. Packaged desktop apps also need a **privacy policy URL**: state that recordings, voice and screenshots stay on this computer and nothing is uploaded.
5. **Submit `ReelBrief-<version>-x64.msix`**: Microsoft reviews and **signs the MSIX automatically**: users install with one click, zero SmartScreen popups, and automatic background updates. [Microsoft's readiness checklist](https://learn.microsoft.com/en-us/windows/apps/publish/store-readiness-checklist) lists what else fails uploads (identity match, four-part version, Windows App Certification Kit).
6. *(Not planned)* Direct GitHub Releases `.msi`/`.exe` downloads would need an OV certificate (Azure Artifact Signing is not available to an individual in Singapore). Point Windows users to the Store listing.

### Local test install (sideload)
Test the real package on your own PC before uploading anything. A sideloaded package must be signed by a certificate Windows trusts, so use a throw-away self-signed one whose subject (`CN=ReelBrief Dev`) becomes the package's `Publisher`. Requires the same build inputs as above (stage + `fetch-tools.ps1`).
```powershell
cd cross-platform
# Once: create the dev certificate (target\dev-cert\dev.pfx, not tracked by git) and trust it. -Trust shows one UAC prompt;
# without it the script prints the one elevated command (Import-Certificate ... Cert:\LocalMachine\TrustedPeople) to run yourself.
.\packaging\windows\make-dev-cert.ps1 -Trust
# Every build: pack, sign and install (removes an installed ReelBrief first)
.\packaging\windows\build-msix.ps1 -DesktopStage desktop\stage -ToolsDir target\bundled-tools `
    -SignPfx target\dev-cert\dev.pfx -SignPassword reelbrief-dev -Install
```
Without `-Install`, run `Add-AppxPackage dist\ReelBrief-1.1.0.0-x64.msix` yourself. Start ReelBrief from the Start menu. To uninstall and clean up:
```powershell
Get-AppxPackage -Name NemanjaG.ReelBrief | Remove-AppxPackage
.\packaging\windows\make-dev-cert.ps1 -Untrust      # removes the trust again (UAC prompt)
Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -eq 'CN=ReelBrief Dev' | Remove-Item
```
Do not distribute packages signed this way or hand the `.cer` to other people (trusting it lets its owner install packages on your PC). `build-msix.ps1 -Store` rejects the dev publisher on purpose.

### Partner Center account and product identity
The Partner Center account is an **Individual** developer account, country **Singapore** (free, no registration fee). The Store is the only Windows channel it can use: Azure Artifact Signing is not available to individuals outside the US and Canada.

The product **ReelBrief** was reserved on **2026-12-10** (*Apps & Games → New product → MSIX or PWA app → Reserve product name*). A reservation lapses after three months unused, so the **first submission is due by 2027-03-10** or the name has to be reserved again. [Reserve your MSIX app's name](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msix/reserve-your-apps-name).

The identity (*Product management → Product identity*) is already in `cross-platform/packaging/windows/AppxManifest.xml`, so builds need no parameters for it:

| Partner Center field | Value |
| :--- | :--- |
| `Package/Identity/Name` | `NemanjaG.ReelBrief` |
| `Package/Identity/Publisher` | `CN=AE09B92B-C43C-409D-9D9D-39C7180403EF` |
| `Package/Properties/PublisherDisplayName` | `Nemanja G` |
| Store ID | `9N6X3ZPKLD3Q` |

Partner Center rejects a package whose identity differs from these by one character ([View app identity details](https://learn.microsoft.com/en-us/windows/apps/publish/view-app-identity-details)). If the product is ever re-reserved, copy the three new values into `AppxManifest.xml` and into this table.

If **Apps & Games** is missing for an account (a developer account opened only to publish Edge add-ons need not include it): open <https://aka.ms/submitwindowsapp>; if there is no **New product** button, create the free Store developer account at <https://storedeveloper.microsoft.com> (**Individual developer**, government ID and selfie verification; it can take up to about 30 minutes before the tile appears). Sources: [Steps to open a developer account](https://learn.microsoft.com/en-us/windows/apps/publish/partner-center/open-a-developer-account), [Pages or capabilities aren't appearing](https://learn.microsoft.com/en-us/partner-center/account-settings/pages-or-capabilities-not-showing).

### Windows Release Checks
There is no notarization step: Microsoft certifies and re-signs the package inside the Store. These checks keep track of which build you submitted and which one users get.

1. **Version**: CI stamps the MSIX from the tag: `vX.Y.Z` becomes `X.Y.Z.0`. The Store requires the last number to be `0`, and every new package must have a higher version than the one it replaces. A rejected submission needs a new tag with a higher version.
2. **Get the package**: the tag's `cross-platform.yml` run uploads it as a workflow artifact, not to the GitHub Release:
   ```powershell
   gh run list --workflow cross-platform.yml --branch vX.Y.Z   # wait for "success"
   gh run download <run-id> -n reelbrief-windows-x64 -D dist\windows
   ```
3. **Check it before uploading**:
   ```powershell
   [xml](Get-Content dist\windows\target\msix-stage\AppxManifest.xml) | ForEach-Object { $_.Package.Identity }  # Name, Publisher, Version
   Get-FileHash dist\windows\dist\ReelBrief-X.Y.Z.0-x64.msix -Algorithm SHA256                             # record with the submission
   ```
   `Publisher` must be the Partner Center `CN=AE09B92B-C43C-409D-9D9D-39C7180403EF`, not a `REPLACE_WITH_…` placeholder or `CN=ReelBrief Dev`. Partner Center rejects the upload otherwise.
4. **After certification**: the Store package is re-signed, so its hash differs from your upload; check the version instead. Install it from the Store on a test machine:
   ```powershell
   Get-AppxPackage -Name NemanjaG.ReelBrief | Select-Object Name, Version, SignatureKind   # Version X.Y.Z.0, SignatureKind Store
   ```

### Windows App Certification Kit (WACK)
Run the kit on the Store package before submitting (`appcert.exe test -appxpackagepath <msix> -reportoutputpath report.xml`). The package passes the required tests: one `Application`, every image under 204,800 bytes (`make-assets.ps1` omits the scale-400 variants of the 150×150 and wide tiles, which cannot be that small), and a manifest embedded in `reelbrief-desktop.exe` that declares per-monitor DPI awareness. The one remaining finding is the optional "Blocked executables" test: it flags process-launch API references and strings such as `cmd`/`reg` inside Qt, FFmpeg, whisper and D3D DLLs. Microsoft documents that for Desktop Bridge apps this test is informational only and "If the flagged file(s) is part of your application, you may ignore the warning" ([Windows Desktop Bridge app tests](https://learn.microsoft.com/en-us/windows/uwp/debug-test-perf/windows-desktop-bridge-app-tests)); it only affects Windows 10 S mode, which cannot run `runFullTrust` apps anyway.

---

## 3. Linux (Zero Gatekeeper & Getting on Every Distro's Radar)

Linux has **no OS-level Gatekeeper or SmartScreen blocker** that stops unsigned binaries from running. The real challenge on Linux is **discoverability and trust** across many distributions.

### What Gets ReelBrief onto Linux Distributions' Radar

| Channel | File / Recipe in This Repo | Distros Reached | Why It Matters |
| :--- | :--- | :--- | :--- |
| **AppStream Metadata** | `cross-platform/packaging/linux/com.reelbrief.app.metainfo.xml` | All modern desktops | Required for GNOME Software, KDE Discover, Flathub, and AppImageHub to display ReelBrief's name, icon, summary, and screenshots. |
| **Flathub (Flatpak)** | — | Ubuntu, Fedora, Arch, SteamOS, Linux Mint, Pop!_OS | **Not planned** — native packages instead, see [LINUX_PACKAGING.md](LINUX_PACKAGING.md). Kept for reference: appears in Software Centers and integrates with `xdg-desktop-portal`. |
| **Arch AUR** | `cross-platform/packaging/linux/PKGBUILD` | Arch, Manjaro, EndeavourOS, CachyOS | Lets Arch users install and update with `yay -S reelbrief`. |
| **Fedora COPR / RPM** | `cross-platform/packaging/linux/reelbrief.spec` + `cargo generate-rpm` | Fedora, RHEL, openSUSE | Native `.rpm` packages and auto-built COPR repos (`dnf copr enable`). |
| **Debian / Ubuntu `.deb`** | `[package.metadata.deb]` (`cargo deb`) · Ubuntu PPA / openSUSE Build Service (OBS) | Ubuntu, Debian, Mint, Pop!_OS | Native `.deb` downloads on GitHub Releases; publish to a PPA or OBS for `apt upgrade` updates with GPG-signed repo metadata. |
| **AppImage + AppImageHub** | `cross-platform/packaging/linux/build-appimage.sh` | Any Linux distro (zero install) | Runs anywhere right away; submitting the release URL to **AppImageHub** adds ReelBrief to the main AppImage catalog. |

### AppImage: Should You Enable `zsync`?
**Yes — enable `zsync` (`gh-releases-zsync`).**

- **Zero extra infrastructure**: `build-appimage.sh` embeds update metadata directly via:
  ```bash
  appimagetool -u "gh-releases-zsync|vokativ|reelbrief|latest|ReelBrief-*x86_64.AppImage.zsync" ...
  ```
  It outputs a tiny `.AppImage.zsync` file right alongside `.AppImage` on GitHub Releases.
- **Fast delta updates**: Modern Linux AppImage managers (**Gear Lever**, **AppImageUpdate**) download only the changed binary blocks instead of re-downloading the whole app on every release.
- **Zero downside for everyone else**: Users who just download and double-click `ReelBrief-x86_64.AppImage` never see or need the `.zsync` file.
- **Extra trust**: Publish `SHA256SUMS.txt` and attach **GitHub Artifact Attestations (Sigstore)** in `.github/workflows/cross-platform.yml` so users can verify exact provenance (`gh attestation verify`).

### Linux Release Checks
Linux has no notarization equivalent. Users can verify a download only against checksums (and, later, attestations) published with the release, so these are part of every release:

1. **Versions match the tag**: `.deb` and `.rpm` take their version from `cross-platform/Cargo.toml`, while the AppImage name comes from the tag. Bump all the version sources listed in [Releasing a Version](#4-releasing-a-version-all-platforms) first, then check the built files:
   ```bash
   gh run download <run-id> -n reelbrief-linux-x86_64 -D dist/linux
   dpkg-deb -f dist/linux/*.deb Version
   rpm -qp --queryformat '%{VERSION}\n' dist/linux/*.rpm
   ls dist/linux/*.AppImage dist/linux/*.AppImage.zsync
   ```
2. **Checksums**: `(cd dist/linux && sha256sum * > SHA256SUMS.txt)` and attach `SHA256SUMS.txt` with the packages. Users verify with `sha256sum -c SHA256SUMS.txt --ignore-missing`.
3. **AppImage updates**: the `.AppImage.zsync` must sit on the **latest** GitHub Release next to its AppImage, or delta updates break. Mark the newest release as latest.
4. **AUR**: set real `sha256sums` in `PKGBUILD` from the published files (see [LINUX_PACKAGING.md](LINUX_PACKAGING.md)).
5. *(Planned)* GitHub Artifact Attestations in `cross-platform.yml`, so users can run `gh attestation verify <file> -R vokativ/reelbrief`.

---

## 4. Releasing a Version (All Platforms)

One version number per release, one tag: `vX.Y.Z`. The GitHub Release for that tag carries the macOS DMG and the Linux packages; the Windows MSIX for the same version goes to the Microsoft Store.

**Pushing a `v*` tag starts CI.** `cross-platform.yml` builds the Windows and Linux packages, and `linux-distros.yml` test-installs on every distro. This also happens when `gh release create` creates the tag. The packages stay as workflow artifacts until you attach them.

**Version sources to bump together** (all must equal `X.Y.Z` before tagging):

| Platform | File | Field |
| :--- | :--- | :--- |
| macOS | `Resources/Info.plist` | `CFBundleShortVersionString` (+ increment `CFBundleVersion` per notarized build) |
| Windows / Linux | `cross-platform/Cargo.toml` | `[workspace.package] version` (used by `.deb` / `.rpm`) |
| Windows / Linux desktop | `cross-platform/desktop/CMakeLists.txt` | `project(... VERSION X.Y.Z)` |
| Windows | `cross-platform/packaging/windows/AppxManifest.xml` | `Identity Version` (CI overrides it from the tag; keep it in step) |
| Linux | `cross-platform/packaging/linux/PKGBUILD`, `reelbrief.spec` | `pkgver`, `Version` |
| Linux | `cross-platform/packaging/linux/com.reelbrief.app.metainfo.xml` | new `<release version="X.Y.Z" date="…">` entry |

`v1.0.0` shipped macOS only. `v1.1.0` is the first shared release: macOS, the Windows MSIX (Microsoft Store) and the Linux packages all carry `1.1.0`.

**Steps**:
```bash
# 1. Bump versions, commit, push. Then build and notarize the macOS DMG (section 1).
git tag -a vX.Y.Z -m "ReelBrief X.Y.Z" && git push origin vX.Y.Z

# 2. Wait for the tag's CI run, then download the Linux packages (Windows: see Windows Release Checks).
gh run list --workflow cross-platform.yml --branch vX.Y.Z
gh run download <run-id> -n reelbrief-linux-x86_64 -D dist/linux
(cd dist/linux && sha256sum * > SHA256SUMS.txt)

# 3. Publish the release on the existing tag.
gh release create vX.Y.Z --verify-tag --title "ReelBrief X.Y.Z" --notes-file notes.md \
  dist/ReelBrief-X.Y.Z-macos.dmg dist/linux/*

# 4. Confirm GitHub stored the files you checked: each digest must equal your local SHA-256.
gh release view vX.Y.Z --json assets --jq '.assets[] | [.name, .digest] | @tsv'
shasum -a 256 dist/ReelBrief-X.Y.Z-macos.dmg dist/linux/*
```

Release notes: supported systems (macOS 15+ Apple silicon; Windows via Store; Linux x86_64), the SHA-256 of each download, and what changed.

---

## 5. Summary Checklist

| Platform | Primary Distribution | Signing / Verification | Annual Cost |
| :--- | :--- | :--- | :--- |
| **macOS** | Direct `.dmg` on GitHub Releases | Apple Developer ID + `notarytool` + `stapler` | $99/yr *(already owned)* |
| **Windows** | Microsoft Store (MSIX) only | Store certification + Store signing | **$0** |
| **Linux** | GitHub `.deb` / `.rpm` / `.AppImage`, AUR, later distro repos | `SHA256SUMS.txt` (+ planned GitHub Attestations) | **$0** |
