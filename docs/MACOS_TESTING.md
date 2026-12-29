# macOS Automated Testing

ReelBrief uses a 4-layer testing stack on macOS so most changes can be verified automatically without manual clicking or extra permissions.

## Layer 1: Unit, Performance & SwiftUI Render Tests (`swift test`)

Runs in seconds locally and in headless CI with no permissions required:

```bash
swift test
```

- **`FeedbackCoreTests`**: covers `ADBDeviceParser`, `IOSSyslogNormalizer`, `LogSlicer`, `ShotPlanner`, `ImageDiff`, `SessionProcessor`, and `PerformanceTests` (throughput checks + fast timestamp parity + reusable `FrameExtractor`).
- **`FeedbackRecorderAppTests`**: covers `PopoverViewModel` source selection/counts and plain-English jargon checks, `ProcessingProgress` step mapping, isolated `AppSettings` persistence, `EventRecorder` mobile-mode behavior, and offscreen `ImageRenderer` snapshots for desktop, multi-device, iPhone, cold-install Android, and recording/processing HUD pills.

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
