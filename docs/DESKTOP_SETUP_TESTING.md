# Cross-Platform Setup, Permission & Tray Routing Tests (Windows & Linux)

On macOS, ReelBrief fixed the Setup/permissions/menu-bar loop permanently by extracting a pure, zero-UI state machine (`LaunchPresentationRouter`) and exhaustively testing its truth table inside `LaunchPresentationRouterTests`.

This guide documents how to apply the exact same pattern to the Qt6 desktop app (`cross-platform/desktop/`) for **Windows** and **Linux**, where the OS tray/permission quirks differ from macOS.

---

## Platform Quirks to Model in the Pure Router

### Windows (`src/controller.cpp`, `src/tray.cpp`, `src/setupcheck.cpp`, `src/qml/SetupWindow.qml`)
- **Hidden tray icon (`^` overflow menu)**: Windows hides newly installed tray icons behind the taskbar `^` chevron until dragged out. `SetupWindow.qml` already explains this, and clicking a second launch invokes the `"launch"` socket command (`controller.cpp`).
- **Microphone gate states**: `setupcheck::MicAccess` distinguishes `Allowed`, `PromptRequired`, `Denied`, and `Unavailable` via `MicrophoneGate`.
  - Clicking **Record** when `PromptRequired` triggers the Windows consent prompt directly; hotkeys and the control socket never pop a prompt.
- **Window vs. popup mode**: On Windows, `panelIsWindow()` determines whether the app behaves like an ordinary window (`showPanel()`) rather than a transient popup (`togglePanel()`).
- **MSIX / Store packaging**: Verify first-launch behavior when installed from the Store package without any prior `QSettings` keys.

### Linux (`src/tray.cpp`, `src/gsrrecorder.cpp`, `src/qml/PanelWindow.qml`)
- **Missing tray host**: Stock GNOME (without AppIndicator extension) has no StatusNotifier / system tray host (`!trayAvailable`), so closing Setup or re-launching **must** open the main panel as a normal window — never leave the user with zero visible UI.
- **Wayland vs. X11 capture portals**: On Wayland, screen capture goes through the XDG Desktop Portal (`PipeWire`), which handles consent per session rather than a persistent macOS-style `CGPreflightScreenCaptureAccess()` toggle.
- **Dependencies**: Missing `ffmpeg`, `whisper-cli`, or voice model should keep Setup accessible without trapping the user if they click **Finish Later** or close the Setup window.

---

## Core Design Invariants (Same as macOS)

1. **Closing Setup never re-opens Setup.**
   - `Event::SetupClosed(completed = true)` transitions to `ShowPanelPopover` (if tray icon is visible & popup mode is enabled) or `ShowStandalonePanelWindow` (if tray icon is hidden/unavailable or window mode is active).
   - `Event::SetupClosed(completed = false)` always returns `DoNothing` (or keeps the existing main window state unchanged).
2. **Never use live OS queries inside the router.**
   - Pass a plain struct `LaunchState` so every edge case (missing tray, denied mic, second-instance launch) is tested in milliseconds in headless CI (`ctest`) with zero OS dialogs.
3. **Second-instance `"launch"` always reveals UI.**
   - When Setup is already done and the user opens the app again, always reveal the panel (anchored popup when tray is visible, standalone window otherwise).

---

## Draft Header (`cross-platform/desktop/src/launchrouter.h`)

```cpp
#pragma once

namespace launchrouter {

struct State {
    bool hasCompletedSetup = false;
    bool toolsReady = false;
    bool micAllowed = true;
    bool trayAvailable = true;
    bool trayIconVisible = true;
    bool panelIsWindow = false;

    bool needsSetupOnLaunch() const {
        return !hasCompletedSetup || !toolsReady;
    }
};

enum class Event {
    AppLaunched,
    SecondInstanceLaunch,
    SetupClosedCompleted,
    SetupClosedDismissed,
};

enum class Action {
    ShowSetup,
    ShowPanelPopup,
    ShowPanelWindow,
    DoNothing,
};

inline Action decide(Event event, const State &state) {
    const auto showMainPanel = [&]() -> Action {
        if (state.panelIsWindow || !state.trayAvailable || !state.trayIconVisible)
            return Action::ShowPanelWindow;
        return Action::ShowPanelPopup;
    };

    switch (event) {
    case Event::AppLaunched:
    case Event::SecondInstanceLaunch:
        if (state.needsSetupOnLaunch())
            return Action::ShowSetup;
        return showMainPanel();

    case Event::SetupClosedCompleted:
        // Invariant: closing Setup never re-opens Setup.
        return showMainPanel();

    case Event::SetupClosedDismissed:
        return Action::DoNothing;
    }
    return Action::DoNothing;
}

} // namespace launchrouter
```

---

## Draft QtTest Suite (`cross-platform/desktop/tests/setup_launch_router_tests.cpp`)

```cpp
#include <QtTest/QtTest>
#include "launchrouter.h"

using namespace launchrouter;

class SetupLaunchRouterTests : public QObject {
    Q_OBJECT

private slots:
    void setupClosedNeverLoopsBackToSetup() {
        for (bool done : {false, true}) {
            for (bool tools : {false, true}) {
                for (bool mic : {false, true}) {
                    for (bool tray : {false, true}) {
                        for (bool visible : {false, true}) {
                            for (bool asWindow : {false, true}) {
                                State s{done, tools, mic, tray, visible, asWindow};

                                Action afterComplete = decide(Event::SetupClosedCompleted, s);
                                QVERIFY(afterComplete != Action::ShowSetup);

                                Action afterDismiss = decide(Event::SetupClosedDismissed, s);
                                QCOMPARE(afterDismiss, Action::DoNothing);
                            }
                        }
                    }
                }
            }
        }
    }

    void missingTrayOnGnomeOrHiddenWin11IconUsesWindow() {
        State noTray{true, true, true, /*trayAvailable=*/false, /*trayIconVisible=*/false, false};
        QCOMPARE(decide(Event::AppLaunched, noTray), Action::ShowPanelWindow);
        QCOMPARE(decide(Event::SecondInstanceLaunch, noTray), Action::ShowPanelWindow);
        QCOMPARE(decide(Event::SetupClosedCompleted, noTray), Action::ShowPanelWindow);

        State hiddenOverflow{true, true, true, /*trayAvailable=*/true, /*trayIconVisible=*/false, false};
        QCOMPARE(decide(Event::SetupClosedCompleted, hiddenOverflow), Action::ShowPanelWindow);
    }

    void visibleTrayUsesPopupUnlessWindowMode() {
        State popup{true, true, true, true, true, false};
        QCOMPARE(decide(Event::AppLaunched, popup), Action::ShowPanelPopup);

        State windowMode{true, true, true, true, true, true};
        QCOMPARE(decide(Event::AppLaunched, windowMode), Action::ShowPanelWindow);
    }

    void incompleteSetupOpensSetupOnLaunch() {
        State firstRun{false, true, true, true, true, false};
        QCOMPARE(decide(Event::AppLaunched, firstRun), Action::ShowSetup);
        QCOMPARE(decide(Event::SecondInstanceLaunch, firstRun), Action::ShowSetup);
        QCOMPARE(decide(Event::SetupClosedDismissed, firstRun), Action::DoNothing);

        State missingTools{true, false, true, true, true, false};
        QCOMPARE(decide(Event::AppLaunched, missingTools), Action::ShowSetup);
    }
};

QTEST_MAIN(SetupLaunchRouterTests)
#include "setup_launch_router_tests.moc"
```

---

## Wiring into `cross-platform/desktop/CMakeLists.txt` (On a Qt6 Build Host)

```cmake
add_executable(setup_launch_router_tests tests/setup_launch_router_tests.cpp)
target_include_directories(setup_launch_router_tests PRIVATE src)
target_link_libraries(setup_launch_router_tests PRIVATE Qt6::Test)
add_test(NAME setup_launch_router_tests COMMAND setup_launch_router_tests)
```

Once wired on Windows and Linux CI (`cross-platform.yml`), pair it with the existing `tests/ui_tests.cpp` and `tests/control_tests.cpp` suites so both pure state-machine transitions and live QML/controller interactions stay covered.

---

## Multi-Round Install / Uninstall E2E Verification Protocol

Unit tests catch state-machine bugs in milliseconds, but real installer/OS bugs (stale preferences, dual-install collisions, hidden tray icons, respawn loops) only show up when installing and uninstalling the real package repeatedly. Mirror macOS's `scripts/e2e-install-test-macos.sh` with the same 5-round loop on both Windows and Linux.

### Lessons Learned from macOS (Apply Everywhere)
1. **Never keep two signed copies installed at once.** On macOS, leaving both `~/Applications/ReelBrief.app` (dev cert) and `/Applications/ReelBrief.app` (Developer ID DMG) caused shared-prefs confusion and duplicate relaunches. On Windows, uninstall the dev/portable copy before testing the MSIX or Store package; on Linux, avoid running both a local build and the system `.deb`/`.rpm`/Arch package simultaneously.
2. **Isolate headless snapshot/test runs.** Any test mode that launches the real app binary must use a temporary settings store and skip hotkeys, notifications, Setup windows, and exit relaunch helpers.
3. **Treat "in Setup before quit" flags as one-shot.** Clear them on launch and only persist them when a restart-required permission step is actually pending.
4. **Always verify process count after closing or quitting.** Wait ~2 seconds after quitting while in Setup and assert zero leftover ReelBrief processes respawned.
5. **Back up and restore user preferences** around E2E runs; never wipe OS-level permission databases.
6. **Verify accessibility labels on icon/plain buttons.** On macOS, SwiftUI `.buttonStyle(.plain)` buttons may not expose nested `Text` as `AXTitle` — give key buttons explicit accessibility names/tooltips so both screen readers and automated UI scripts can target them reliably.
7. **Test upgrade-in-place AND a second repeatability pass.** Reinstalling over existing preferences verifies migrations and persisted flags, and running the 5-round suite twice back-to-back catches flaky timing or race conditions.

---

### Windows E2E Draft (MSIX / Inno Setup EXE)

#### 1. Clean Uninstall & Preferences Reset (PowerShell)
- Back up `HKCU:\Software\ReelBrief` (via `reg export HKCU\Software\ReelBrief "$backup.reg" /y`) and restore it in a `finally` block.
- Uninstall existing package cleanly:
  - **MSIX:** `Get-AppxPackage *ReelBrief* | Remove-AppxPackage`
  - **EXE:** run the uninstaller silently or remove the install directory.
- Delete test prefs key: `Remove-Item -Path "HKCU:\Software\ReelBrief" -Recurse -ErrorAction SilentlyContinue`.

#### 2. Five Live Rounds
1. **Round 1 — Fresh install → Setup → Finish → Main Panel (no loop):**
   - Install `.msix` / `.exe`, launch ReelBrief, wait 2 s.
   - Capture screenshot via PowerShell (`System.Drawing.Graphics.CopyFromScreen`) and verify Setup window is visible using UI Automation (`System.Windows.Automation.AutomationElement`).
   - Click the Setup completion button; wait 1.5 s; capture screenshot.
   - Assert Setup window is gone, main panel appears (even if the tray icon is tucked inside the taskbar `^` overflow menu), and zero error dialogs popped.
2. **Round 2 — Cold relaunch & second-instance `"launch"`:**
   - Quit ReelBrief cleanly; assert `Get-Process ReelBrief -ErrorAction SilentlyContinue` is empty after 2 s.
   - Launch again; assert Setup does **not** open and main panel appears; capture screenshot.
   - Close/hide panel; launch a second time (exercises the `"launch"` IPC socket path in `controller.cpp`); assert main panel comes forward without opening Setup.
3. **Round 3 — Full reinstall → Dismiss Setup (`X`) → Quit while in Setup:**
   - Uninstall, clear test `QSettings`, reinstall fresh, launch, verify Setup opens.
   - Close Setup via window close button (`X`); wait 1.5 s; capture screenshot; assert **0 windows reopen** (no Setup loop!).
   - Reopen Setup, quit app while Setup is open; wait 2 s; assert zero stray processes remain.
4. **Round 4 — Tray tip dismissal, Settings side panel & `Setup & Guide…` reopen/close:**
   - Fresh install → complete Setup → dismiss any one-time tray tip and assert the persisted preference flips to dismissed.
   - Open the Settings / Devices panel alongside the main panel, assert both windows are present, close Settings with `Esc` or its close button, and verify only the main panel remains.
   - Open **Setup & Guide…** from the main panel, close it via `X`, assert **no Setup loop**, and verify a subsequent launch opens the main panel directly.
5. **Round 5 — Upgrade-in-place (preserving prefs) & multi-shot Review window check:**
   - Quit cleanly **without** deleting `HKCU:\Software\ReelBrief`, reinstall the package over the existing install, relaunch, and assert Setup does **not** open and the dismissed tip flag stayed preserved.
   - Open a saved multi-shot brief in **Check Your Notes**, verify the picture switcher (`< 1 / N >`) cycles cleanly forward and back, then quit and assert zero stray processes remain.

#### 3. Visual Inspection Checklist
- Setup window fits cleanly on 1280×720 and 1920×1080 at 100%, 125%, and 150% DPI scaling.
- `^` tray overflow instructions match Windows 10/11 taskbar layout.
- All text is plain English (no internal tool or codec jargon).

---

### Linux E2E Draft (`.deb` / `.rpm` / Arch / AppImage)

#### 1. Clean Uninstall & Preferences Reset (Bash)
- Back up `~/.config/ReelBrief` (and `~/.local/share/ReelBrief` if present) into a temp directory and restore via `trap cleanup EXIT`.
- Remove existing package:
  - **Debian/Ubuntu:** `sudo apt remove -y reelbrief`
  - **Fedora:** `sudo dnf remove -y reelbrief`
  - **Arch:** `sudo pacman -R --noconfirm reelbrief`
  - **AppImage:** delete the extracted test binary.
- Remove test settings (`rm -rf ~/.config/ReelBrief`).

#### 2. Five Live Rounds (Run on Both Tray-Enabled & Tray-Less Desktops)
Test at least once on a **tray-enabled** session (KDE Plasma, XFCE, or GNOME with AppIndicator) and once on **stock GNOME Wayland (no StatusNotifier tray host)**:
1. **Round 1 — Fresh install → Setup → Finish → Main Panel:**
   - Install package, launch `reelbrief`, wait 2 s.
   - Capture screenshot (`grim` on wlroots/Wayland, `gnome-screenshot -f` on GNOME, or `import -window root` / `scrot` on X11) and verify window titles (`wmctrl -l` on X11, compositor IPC such as `swaymsg -t get_tree` / `hyprctl clients` on Wayland).
   - Finish Setup; wait 1.5 s; capture screenshot; assert Setup closed and main panel is visible (**as a normal window on stock GNOME with no tray!**).
2. **Round 2 — Cold relaunch & second-instance `"launch"`:**
   - Quit cleanly, assert `pgrep -x reelbrief` is empty after 2 s.
   - Relaunch, assert Setup does **not** open and main panel appears; capture screenshot.
   - Close/hide panel, trigger second-instance launch, assert main panel reappears.
3. **Round 3 — Full reinstall → Dismiss Setup (`X`) → Quit while in Setup:**
   - Uninstall, clear test `~/.config/ReelBrief`, reinstall fresh, launch, assert Setup opens.
   - Close Setup via `X`; wait 1.5 s; capture screenshot; assert **no Setup loop**.
   - Reopen Setup, quit app while Setup is open; wait 2 s; assert zero stray processes remain.
4. **Round 4 — Tray tip dismissal, Settings side panel & `Setup & Guide…` reopen/close:**
   - Fresh install → complete Setup → dismiss any one-time tray tip and assert the persisted preference flips to dismissed.
   - Open the Settings / Devices panel alongside the main panel, close it via `Esc` or its close button, and verify only the main panel remains.
   - Open **Setup & Guide…**, close it via `X`, assert **no Setup loop**, and verify a subsequent launch opens the main panel directly.
5. **Round 5 — Upgrade-in-place (preserving prefs) & multi-shot Review window check:**
   - Quit cleanly **without** deleting `~/.config/ReelBrief`, reinstall the package over the existing install, relaunch, and assert Setup does **not** open and persisted preferences stayed intact.
   - Open a saved multi-shot brief in **Check Your Notes**, verify the picture switcher (`< 1 / N >`) cycles cleanly forward and back, then quit and assert zero stray processes remain.

#### 3. Visual Inspection Checklist
- PipeWire / XDG Desktop Portal prompts are clearly explained in plain English on Wayland.
- Missing tray host never leaves ReelBrief invisible with zero way to open it.
- Both light and dark desktop themes maintain readable contrast in Setup, Panel, and Check Your Notes.
