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
3. **Build & sign with Hardened Runtime** (supported directly by `scripts/build-app.sh`):
   ```bash
   SIGN_IDENTITY="Developer ID Application: Your Name (YOUR_TEAM_ID)" \
     ./scripts/build-app.sh
   ```
   Under the hood, this runs:
   ```bash
   codesign --deep --force --options runtime --timestamp \
     --entitlements Resources/ReelBrief.entitlements \
     --sign "$SIGN_IDENTITY" \
     ~/Applications/ReelBrief.app
   ```
4. **Zip, Notarize, and Staple**:
   ```bash
   ditto -c -k --keepParent ~/Applications/ReelBrief.app /tmp/ReelBrief.zip
   xcrun notarytool submit /tmp/ReelBrief.zip \
     --keychain-profile "reelbrief-notary" --wait
   xcrun stapler staple ~/Applications/ReelBrief.app
   spctl --assess --type execute --verbose ~/Applications/ReelBrief.app
   ```
   When `spctl` prints `accepted (source=Notarized Developer ID)`, you can ship the `.dmg` or `.zip` anywhere.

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

Unsigned `.exe` / `.msi` files trigger the blue **"Windows protected your PC"** SmartScreen blocker. You have three ways to solve it:

| Path | Cost (2026) | Eligibility | SmartScreen Trust | Best For |
| :--- | :--- | :--- | :--- | :--- |
| **Microsoft Store (MSIX)** via Partner Center | **$0 (Free)** | Global (individuals & companies) | **Instant — Zero SmartScreen warnings** *(Microsoft signs the package)* | **#1 Recommended** — easiest, free, instant trust, auto-updates |
| **Azure Artifact Signing** *(formerly Azure Trusted Signing)* | **$9.99/mo** (Basic: 5,000 signs/mo; requires paid Azure Pay-As-You-Go) | Individuals: **US & Canada only** · Businesses: US, Canada, EU, UK (3+ yrs verifiable history) | Builds reputation over initial downloads (no USB token needed; cloud CI/CD ready) | Direct `.msi`/`.exe` downloads outside the Store |
| **Traditional OV / EV Code Signing Cert** (DigiCert, Sectigo, SSL.com) | **~$250–$600/yr** | Global (requires hardware USB token or cloud HSM) | EV/OV certs build reputation; slower & pricier than Azure Artifact Signing | Direct `.exe`/`.msi` if outside US/Canada and not using the Store |

### Recommended Windows Path: Microsoft Store (MSIX) First
If you already have a **Microsoft Partner Center** account (e.g., from Edge Extensions):
1. Enroll in the **Windows & Xbox** program in Partner Center (**$0** — Microsoft removed the individual registration fee).
2. Package the Rust Windows build (`reelbrief.exe` + `reelbrief-process.exe` + `ffmpeg.exe`) as an **MSIX** (`MakeAppx.exe` or `cargo-packager`) with `runFullTrust` capability (standard for Win32/Rust desktop apps).
3. Submit to the Microsoft Store. Microsoft reviews and **signs the MSIX automatically** — users install with one click, zero SmartScreen popups, and automatic background updates.
4. For direct GitHub Releases `.msi` downloads alongside the Store, add **Azure Artifact Signing** (`$9.99/mo`) if eligible, or point Windows users to the Store listing for the frictionless install.

---

## 3. Linux (Zero Gatekeeper, Community Trust)

Linux has **no OS-level Gatekeeper or SmartScreen blocker** that stops unsigned binaries from running. Trust comes from clean packaging and verifiable checksums:

1. **Flathub (Flatpak)** *(Best desktop trust)*:
   - Appears natively in GNOME Software and KDE Discover.
   - Integrates cleanly with `xdg-desktop-portal` (`ScreenCast` + `GlobalShortcuts`) on Wayland.
   - Flathub signs the OSTree repository automatically.
2. **Signed `.deb` / `.rpm` Packages**:
   - Sign your APT/RPM repository metadata with a dedicated GPG key for Ubuntu, Debian, and Fedora users.
3. **`.AppImage` on GitHub Releases**:
   - Publish a `SHA256SUMS.txt` file and attach **GitHub Artifact Attestations (Sigstore)** in GitHub Actions so security-conscious users can verify exact provenance (`gh attestation verify`).

---

## 4. Summary Checklist

| Platform | Primary Distribution | Signing Method | Annual Cost |
| :--- | :--- | :--- | :--- |
| **macOS** | Direct `.dmg` (GitHub Releases / website) | Apple Developer ID + `notarytool` + `stapler` | $99/yr *(already owned)* |
| **Windows** | Microsoft Store (MSIX) + optional GitHub `.msi` | Store auto-signing *(+ optional Azure Artifact Signing)* | **$0** *(+$9.99/mo if direct `.msi`)* |
| **Linux** | Flathub (Flatpak) + GitHub `.AppImage` / `.deb` | Flathub OSTree + GPG + GitHub Attestations | **$0** |
