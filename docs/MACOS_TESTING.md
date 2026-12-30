# macOS Automated Testing

ReelBrief uses a 5-layer testing stack on macOS so most changes can be verified automatically without manual clicking or extra permissions.

## Layer 1: Unit, Performance & SwiftUI Render Tests (`swift test`)

Runs in seconds locally and in headless CI with no permissions required:

```bash
swift test
```

- **`FeedbackCoreTests`**: covers `ADBDeviceParser`, `IOSSyslogNormalizer`, `LogSlicer`, `ShotPlanner`, `ImageDiff`, `SessionProcessor`, and `PerformanceTests` (throughput checks + fast timestamp parity + reusable `FrameExtractor`).
- **`FeedbackRecorderAppTests`**: covers `LaunchPresentationRouterTests` (exhaustive truth table proving closing Setup can never loop back into Setup, occluded menu-bar fallback, launch/reopen transitions), `PopoverViewModel` source selection/counts and plain-English jargon checks, `ProcessingProgress` step mapping, isolated `AppSettings` persistence, `EventRecorder` mobile-mode behavior, and offscreen `ImageRenderer` snapshots for desktop, multi-device, iPhone, cold-install Android, recording/processing HUD pills, Setup (`OnboardingView`), and multi-shot `ReviewView`.

For cross-platform Rust core parity:

```bash
cd cross-platform && cargo test
```

## Layer 2: Headless Offscreen UI Snapshot Verification

Renders every key macOS popover, side settings panel, and processing pill state to PNG using `REELBRIEF_MENU_SNAPSHOT_DIR` (without moving the mouse or needing Accessibility permission), then verifies every image exists, is non-empty, and has valid pixel dimensions:

```bash
./scripts/build-app.sh
./scripts/verify-macos-ui.sh /tmp/reelbrief-ui-verify
```

Generated images include:
- `menu-desktop.png`, `settings-desktop.png`
- `menu-multi-device.png`
- `menu-mobile-iphone.png`, `settings-mobile-iphone.png`
- `menu-cold-android.png`, `settings-cold-android.png`
- `processing-pill-step2.png`, `processing-pill-step3.png`

## Layer 3: Optional Local AppleScript Smoke Test

Exercises opening and closing the real menu bar popover via `System Events`:

```bash
./scripts/smoke-ui-applescript.sh
```

**Caveats**: requires an unlocked desktop and Accessibility permission for your terminal app (*System Settings → Privacy & Security → Accessibility*). If permission is not granted, the script exits cleanly with status `2` and points back to Layers 1–2. It is intended for optional local checks, not headless CI.

## Layer 4: Local Hardware Readiness Check

Checks installed Android/iOS helper tools and lists connected devices without recording or modifying device settings:

```bash
./scripts/smoke-test-devices.sh
```

Physical iPhone capture requires a USB cable (wireless iPhone recording is not supported).

## Layer 5: Live 5-Round DMG Install / Uninstall E2E

Tests real DMG installs against `/Applications/ReelBrief.app` across 5 rounds (while backing up and restoring `com.reelbrief.app` preferences and never modifying macOS TCC permissions):

1. **Fresh install → Setup → Done → Main UI** (no Setup loop).
2. **Cold relaunch & reopen (`open -a`)** (main UI opens directly without Setup).
3. **Second reinstall → red close button `X` → Quit in Setup** (zero respawn loop, `wasInSetupBeforeQuit == 0` when Screen Recording is granted).
4. **Menu bar tip dismissal, Settings side panel & `Setup & Guide…`** (dismissing the one-time tip persists `hasDismissedMenuBarHint=1`, opening/closing the attached Settings side panel transitions `count=2 → 1`, and opening/closing `Setup & Guide…` via `X` never loops back into Setup).
5. **Upgrade-in-place (preserving prefs) & Review preview** (replacing `/Applications/ReelBrief.app` without wiping prefs keeps `hasDismissedMenuBarHint=1` and skips Setup; launching `--design-preview` opens `ReelBrief — Check Your Notes` and quits cleanly with 0 stray processes).

```bash
./scripts/e2e-install-test-macos.sh dist/ReelBrief-1.2.0-macos.dmg /tmp/reelbrief-e2e-rounds [preview-session-dir]
```

Requires Accessibility permission for your terminal app (*System Settings → Privacy & Security → Accessibility*). Screenshots are captured automatically via `screencapture` when allowed. When testing a Developer ID build after using a local development build, remove the old Screen Recording entry in *System Settings → Privacy & Security → Screen & System Audio Recording* and add `/Applications/ReelBrief.app` once so Round 4 & Round 5's post-onboarding checks run. Avoid keeping both `/Applications/ReelBrief.app` and `~/Applications/ReelBrief.app` installed during manual testing.
