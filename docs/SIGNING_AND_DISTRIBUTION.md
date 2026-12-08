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
   xcrun notarytool store-credentials "reelbrief-notary" \
     --apple-id "you@example.com" \
     --team-id "YOUR_TEAM_ID" \
     --password "app-specific-password"
   ```
3. **Build, sign, package `.dmg`, notarize, and staple** in one command using `scripts/release-macos.sh`:
   ```bash
   SIGN_IDENTITY="Developer ID Application: Your Name (YOUR_TEAM_ID)" \
   NOTARY_PROFILE="reelbrief-notary" \
     ./scripts/release-macos.sh
   ```
   Under the hood, `scripts/build-app.sh` signs with Hardened Runtime:
   ```bash
   codesign --deep --force --options runtime --timestamp \
     --entitlements Resources/ReelBrief.entitlements \
     --sign "$SIGN_IDENTITY" \
     ~/Applications/ReelBrief.app
   ```
  Then `release-macos.sh` builds `ReelBrief.dmg` (`hdiutil`), submits to Apple (`xcrun notarytool submit --wait`), staples the ticket to the `.dmg` (`xcrun stapler staple`), and checks it with `spctl -a -vv -t open --context context:primary-signature`. When `spctl` prints `accepted` and `source=Notarized Developer ID`, the `.dmg` is ready to ship anywhere. The ticket on the `.dmg` covers the app inside it, so the app itself is not stapled separately.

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

> **Decision (2026-12-07):** Windows ships **only through the Microsoft Store (MSIX)**. The publisher is an individual
> outside the US/Canada, so Azure Artifact Signing isn't available, and a paid OV certificate isn't worth it while the
> Store signs for free. No direct `.msi`/`.exe` downloads for now. MSIX also gives toasts an app identity (AUMID) and
> allows the borderless-capture capability.

Unsigned `.exe` / `.msi` files trigger the blue **"Windows protected your PC"** SmartScreen blocker. You have three ways to solve it:

| Path | Cost (2026) | Eligibility | SmartScreen Trust | Best For |
| :--- | :--- | :--- | :--- | :--- |
| **Microsoft Store (MSIX)** via Partner Center | **$0 (Free)** | Global (individuals & companies) | **Instant — Zero SmartScreen warnings** *(Microsoft signs the package)* | **#1 Recommended** — easiest, free, instant trust, auto-updates |
| **Azure Artifact Signing** *(formerly Azure Trusted Signing)* | **$9.99/mo** (Basic: 5,000 signs/mo; requires paid Azure Pay-As-You-Go) | Individuals: **US & Canada only** · Businesses: US, Canada, EU, UK (3+ yrs verifiable history) | Builds reputation over initial downloads (no USB token needed; cloud CI/CD ready) | Direct `.msi`/`.exe` downloads outside the Store |
| **Traditional OV / EV Code Signing Cert** (DigiCert, Sectigo, SSL.com) | **~$250–$600/yr** | Global (requires hardware USB token or cloud HSM) | EV/OV certs build reputation; slower & pricier than Azure Artifact Signing | Direct `.exe`/`.msi` if outside US/Canada and not using the Store |

### Recommended Windows Path: Microsoft Store (MSIX) First
If you already have a **Microsoft Partner Center** account (for example, from Edge Extensions):
1. **Enroll in Windows & Xbox** inside Partner Center (**$0** — Microsoft removed the individual registration fee) and reserve the app name **ReelBrief**.
2. **Update `cross-platform/packaging/windows/AppxManifest.xml`** with your Partner Center `Publisher` CN (`CN=XXXXXXXX-XXXX-...`) and `Identity Name`.
3. **Build the `.msix` package** on Windows (Qt 6.8 MSVC kit, Visual Studio Build Tools, Rust, Windows SDK):
   ```powershell
   cd cross-platform\desktop
   cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DREELBRIEF_BUILD_TESTS=OFF "-DCMAKE_PREFIX_PATH=$env:QT_ROOT_DIR"
   cmake --build build
   .\tools\stage-windows.ps1 -BuildDir build -OutDir stage
   cd ..
   .\packaging\windows\build-msix.ps1 -DesktopStage desktop\stage -Publisher "CN=XXXXXXXX-XXXX-..."
   ```
   This builds the tray app (`reelbrief-desktop.exe` + Qt DLLs via `windeployqt`) and `reelbrief-cli.exe`, stages them with `AppxManifest.xml`, the tile images in `packaging\windows\Assets` and the licence texts, and packs `ReelBrief-<version>-x64.msix` using `makeappx.exe`. The release workflow (`cross-platform.yml`, `package-windows`) runs the same steps. See [WINDOWS_HANDOFF.md](WINDOWS_HANDOFF.md) for what is still unverified on a real Windows machine.
4. **Declare `runFullTrust` once in Partner Center**: Under *Submission → Properties → Restricted capabilities*, note that ReelBrief is a local desktop screen recorder and transcription utility that needs `runFullTrust` to capture screens and run local `ffmpeg`/`whisper-cli`. This is routine for Win32/Rust desktop apps.
5. **Submit `ReelBrief.msix`**: Microsoft reviews and **signs the MSIX automatically** — users install with one click, zero SmartScreen popups, and automatic background updates.
6. *(Not planned)* Direct GitHub Releases `.msi`/`.exe` downloads would need an OV certificate (Azure Artifact Signing is US/Canada-only for individuals). Point Windows users to the Store listing.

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

---

## 4. Summary Checklist

| Platform | Primary Distribution | Signing Method | Annual Cost |
| :--- | :--- | :--- | :--- |
| **macOS** | Direct `.dmg` (GitHub Releases / website) | Apple Developer ID + `notarytool` + `stapler` | $99/yr *(already owned)* |
| **Windows** | Microsoft Store (MSIX) + optional GitHub `.msi` | Store auto-signing *(+ optional Azure Artifact Signing)* | **$0** *(+$9.99/mo if direct `.msi`)* |
| **Linux** | Flathub (Flatpak) + GitHub `.AppImage` / `.deb` | Flathub OSTree + GPG + GitHub Attestations | **$0** |
