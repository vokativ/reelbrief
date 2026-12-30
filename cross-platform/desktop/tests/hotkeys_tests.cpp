// Pure tests for #13 XDG Portal GlobalShortcuts state machine, trigger formatting,
// safe rehearsal, and #16 honest pill capture visibility descriptions. No D-Bus bus is touched.
#include "portalshortcuts.h"

#include <QtTest>

using namespace Qt::StringLiterals;

class HotkeysTests : public QObject {
    Q_OBJECT

private slots:
    void formatsTriggerDescriptionsIntoDisplayAndKeycaps()
    {
        const QStringList fallback{u"Ctrl"_s, u"\u21E7"_s, u"9"_s};

        const auto empty = formatShortcutTrigger(u""_s, fallback);
        QVERIFY(!empty.known);
        QCOMPARE(empty.keycaps, fallback);
        QCOMPARE(empty.display, u"Ctrl \u21E7 9"_s);

        const auto xdg = formatShortcutTrigger(u"CTRL+SHIFT+9"_s, fallback);
        QVERIFY(xdg.known);
        QCOMPARE(xdg.keycaps, (QStringList{u"Ctrl"_s, u"\u21E7"_s, u"9"_s}));
        QCOMPARE(xdg.display, u"Ctrl \u21E7 9"_s);

        const auto gtk = formatShortcutTrigger(u"<Control><Shift>8"_s, fallback);
        QVERIFY(gtk.known);
        QCOMPARE(gtk.keycaps, (QStringList{u"Ctrl"_s, u"\u21E7"_s, u"8"_s}));
        QCOMPARE(gtk.display, u"Ctrl \u21E7 8"_s);

        const auto kde = formatShortcutTrigger(u"Meta+Alt+r"_s, fallback);
        QVERIFY(kde.known);
        QCOMPARE(kde.keycaps, (QStringList{u"Super"_s, u"Alt"_s, u"R"_s}));
        QCOMPARE(kde.display, u"Super Alt R"_s);

        const auto space = formatShortcutTrigger(u"Ctrl+Shift+Space"_s, fallback);
        QVERIFY(space.known);
        QCOMPARE(space.keycaps, (QStringList{u"Ctrl"_s, u"\u21E7"_s, u"Space"_s}));

        const QString hyprHint = shortcutBindingHint(true, true, true);
        QVERIFY(hyprHint.contains(u"com.reelbrief.app:toggle"_s));
        QVERIFY(hyprHint.contains(u"com.reelbrief.app:flag"_s));

        const QString cliHint = shortcutBindingHint(false, true, false);
        QVERIFY(cliHint.contains(u"reelbrief-desktop --toggle"_s));
        QVERIFY(cliHint.contains(u"reelbrief-desktop --flag"_s));
    }

    void portalStateMachineHandlesHyprlandV1AndKdeGnomeV2Lifecycles()
    {
        // Hyprland v1: empty ListShortcuts still requires BindShortcuts; empty trigger -> unknown status.
        PortalShortcutState hypr;
        hypr.portalAvailable = true;
        hypr.portalVersion = 1;
        hypr.sessionHandle = u"/sess/1"_s;
        QVERIFY(hypr.applyListResponse(0, {}, true, true));
        QCOMPARE(hypr.phase, PortalPhase::Binding);
        hypr.applyBindResponse(0, {
            {u"toggle"_s, {{u"trigger_description"_s, u""_s}}},
            {u"flag"_s, {{u"trigger_description"_s, u""_s}}},
        });
        QCOMPARE(hypr.phase, PortalPhase::Ready);
        QVERIFY(hypr.toggleBinding.bound);
        QVERIFY(hypr.flagBinding.bound);
        QCOMPARE(hypr.toggleBinding.status, u"Key unknown \u2014 test it"_s);
        QCOMPARE(hypr.flagBinding.status, u"Key unknown \u2014 test it"_s);
        // Only binds once per session.
        QVERIFY(!hypr.applyListResponse(0, {}, true, true));

        // KDE/GNOME v2: existing bindings with triggers do not re-bind.
        PortalShortcutState v2;
        v2.portalAvailable = true;
        v2.portalVersion = 2;
        v2.sessionHandle = u"/sess/2"_s;
        QVERIFY(!v2.applyListResponse(0, {
            {u"toggle"_s, {{u"trigger_description"_s, u"CTRL+SHIFT+9"_s}}},
            {u"flag"_s, {{u"trigger_description"_s, u"<Control><Shift>8"_s}}},
        }, false, true));
        QCOMPARE(v2.phase, PortalPhase::Ready);
        QCOMPARE(v2.toggleBinding.triggerDescription, u"CTRL+SHIFT+9"_s);
        QVERIFY(v2.toggleBinding.status.isEmpty());
        QCOMPARE(v2.flagBinding.triggerDescription, u"<Control><Shift>8"_s);

        // Live ShortcutsChanged updates only matching session.
        v2.applyShortcutsChanged(u"/sess/other"_s, {{u"toggle"_s, {{u"trigger_description"_s, u"ALT+1"_s}}}});
        QCOMPARE(v2.toggleBinding.triggerDescription, u"CTRL+SHIFT+9"_s);
        v2.applyShortcutsChanged(u"/sess/2"_s, {
            {u"toggle"_s, {{u"trigger_description"_s, u"ALT+1"_s}}},
            {u"flag"_s, {{u"trigger_description"_s, u"ALT+2"_s}}},
        });
        QCOMPARE(v2.toggleBinding.triggerDescription, u"ALT+1"_s);
        QCOMPARE(v2.flagBinding.triggerDescription, u"ALT+2"_s);
    }

    void portalStateMachineHandlesCancelConflictSingleActionAndRestart()
    {
        PortalShortcutState s;
        s.sessionHandle = u"/sess/1"_s;
        s.applyBindResponse(1, {});
        QCOMPARE(s.phase, PortalPhase::Declined);
        QVERIFY(s.errorMessage.isEmpty());

        s.applyBindResponse(2, {});
        QCOMPARE(s.phase, PortalPhase::Error);
        QVERIFY(!s.errorMessage.isEmpty());

        // Single action bound: Flag must NOT borrow Record's state.
        s.applyBindResponse(0, {{u"toggle"_s, {{u"trigger_description"_s, u"CTRL+SHIFT+9"_s}}}});
        QCOMPARE(s.phase, PortalPhase::Ready);
        QVERIFY(s.toggleBinding.bound);
        QVERIFY(!s.flagBinding.bound);
        QCOMPARE(s.flagBinding.status, u"Not set"_s);

        // Unbound toggle must NEVER report Ready (e.g., GNOME fresh session before re-bind).
        s.applyBindResponse(0, {});
        QCOMPARE(s.phase, PortalPhase::Idle);
        QVERIFY(!s.toggleBinding.bound);

        // GNOME v2 empty ListShortcuts triggers BindShortcuts when allowed.
        s.bindAttemptedInSession = false;
        QVERIFY(s.applyListResponse(0, {}, false, true));
        QCOMPARE(s.phase, PortalPhase::Binding);

        // Restart resets session, registration, held keys, and bindAttemptedInSession.
        s.registryRegistered = true;
        s.heldIds.insert(u"toggle"_s);
        s.bindAttemptedInSession = true;
        s.resetForPortalRestart();
        QVERIFY(!s.registryRegistered);
        QVERIFY(s.sessionHandle.isEmpty());
        QVERIFY(s.heldIds.isEmpty());
        QVERIFY(!s.bindAttemptedInSession);
        QCOMPARE(s.phase, PortalPhase::Idle);
    }

    void portalStateMachineSuppressesHeldKeyRepeatsAndIgnoresStaleSessions()
    {
        PortalShortcutState s;
        s.sessionHandle = u"/sess/live"_s;
        QCOMPARE(s.handleActivated(u"/sess/old"_s, u"toggle"_s, 1000), QString());
        QCOMPARE(s.handleActivated(u"/sess/live"_s, u"unknown"_s, 1000), QString());
        QCOMPARE(s.handleActivated(u"/sess/live"_s, u"toggle"_s, 1000), u"toggle"_s);
        QCOMPARE(s.handleActivated(u"/sess/live"_s, u"toggle"_s, 1500), QString()); // repeat suppressed
        s.handleDeactivated(u"/sess/old"_s, u"toggle"_s);
        QCOMPARE(s.handleActivated(u"/sess/live"_s, u"toggle"_s, 2000), QString()); // still held
        // Missing Deactivated expires after 3000 ms so Stop can never stay blocked.
        QCOMPARE(s.handleActivated(u"/sess/live"_s, u"toggle"_s, 4500), u"toggle"_s);
        s.handleDeactivated(u"/sess/live"_s, u"toggle"_s);
        QCOMPARE(s.handleActivated(u"/sess/live"_s, u"toggle"_s, 4600), u"toggle"_s);
    }

    void rehearsalConsumesTriggersIncludingAfterTimeoutAndDetectsDuplicates()
    {
        ShortcutRehearsal r;
        QVERIFY(!r.consumesTriggers());
        r.arm();
        QVERIFY(r.consumesTriggers());
        QCOMPARE(r.state, RehearsalState::Armed);

        r.onAction(u"toggle"_s, u"portal"_s);
        QVERIFY(r.recordSeen && r.simulatedRecording && !r.stopSeen);
        r.onAction(u"flag"_s, u"portal"_s);
        QVERIFY(r.flagSeen);
        r.onAction(u"toggle"_s, u"portal"_s);
        QVERIFY(r.stopSeen && !r.simulatedRecording);
        QCOMPARE(r.state, RehearsalState::Passed);
        QVERIFY(r.recordVerified());
        QVERIFY(r.flagVerified());
        QVERIFY(r.consumesTriggers()); // still consumes until Done/end()

        // Duplicate portal + command binding sets warning and blocks verification.
        r.arm();
        r.onAction(u"toggle"_s, u"portal"_s);
        r.onAction(u"toggle"_s, u"command"_s);
        QVERIFY(!r.duplicateWarning.isEmpty());
        QVERIFY(!r.recordVerified());
        QVERIFY(!r.flagVerified());

        // Timeout still consumes triggers until end().
        r.arm();
        r.timeout();
        QCOMPARE(r.state, RehearsalState::TimedOut);
        QVERIFY(r.consumesTriggers());
        r.onAction(u"toggle"_s, u"command"_s);
        QVERIFY(!r.recordSeen);
        r.end();
        QCOMPARE(r.state, RehearsalState::Idle);
        QVERIFY(!r.consumesTriggers());
    }

    void pillCaptureInfoIsHonestAcrossDesktopsAndModes()
    {
        const auto hidden = describePillCapture(true, false, true, false, true);
        QCOMPARE(hidden.label, u"Left out"_s);

        const auto win = describePillCapture(false, true, false, false, false);
        QCOMPARE(win.label, u"Left out"_s);

        const auto hyprPortal = describePillCapture(true, false, true, false, false);
        QCOMPARE(hyprPortal.label, u"Covered by a black box"_s);
        QVERIFY(!hyprPortal.detail.toLower().contains(u"pipewire"_s));

        const auto hyprKms = describePillCapture(true, false, true, true, false);
        QCOMPARE(hyprKms.label, u"Appears in the video"_s);

        const auto gnome = describePillCapture(true, false, false, false, false);
        QCOMPARE(gnome.label, u"Appears in the video"_s);
        QVERIFY(!gnome.detail.toLower().contains(u"pipewire"_s));

        const auto kdeExcluded = describePillCapture(true, false, false, false, false, true, false);
        QCOMPARE(kdeExcluded.label, u"Left out"_s);
        QVERIFY(kdeExcluded.detail.contains(u"KDE Plasma"_s));

        const auto kdeKms = describePillCapture(true, false, false, true, false, true, false);
        QCOMPARE(kdeKms.label, u"Appears in the video"_s);

        const auto oneWindow = describePillCapture(true, false, true, false, false, false, true);
        QCOMPARE(oneWindow.label, u"Left out"_s);
        QVERIFY(oneWindow.detail.contains(u"one window"_s));
    }

    void hyprlandBindInspectionDetectsFreeReelBriefAndConflicts()
    {
        const QString clean = uR"(
bind
	flags: locked
	modmask: 64
	submap:
	key: 9
	keycode: 0
	catchall: false
	description: Workspace 9
	dispatcher: workspace
	arg: 9

bind
	flags:
	modmask: 5
	submap: resize
	key: 9
	keycode: 0
	catchall: false
	description: Resize mode 9
	dispatcher: exec
	arg: foo
)"_s;
        const auto cleanInfo = inspectHyprlandBinds(clean);
        QVERIFY(!cleanInfo.toggleBoundToReelBrief);
        QVERIFY(!cleanInfo.flagBoundToReelBrief);
        QVERIFY(cleanInfo.toggleConflict.isEmpty());
        QVERIFY(cleanInfo.flagConflict.isEmpty());
        QVERIFY(formatHyprlandConflictHint(cleanInfo).isEmpty());

        const QString reelbrief = uR"(
bind
	flags:
	modmask: 5
	submap:
	key: 9
	description: ReelBrief Toggle
	dispatcher: global
	arg: com.reelbrief.app:toggle

bind
	flags:
	modmask: 5
	submap:
	key: 8
	description:
	dispatcher: exec
	arg: reelbrief-desktop --flag
)"_s;
        const auto rbInfo = inspectHyprlandBinds(reelbrief);
        QVERIFY(rbInfo.toggleBoundToReelBrief);
        QVERIFY(rbInfo.flagBoundToReelBrief);
        QVERIFY(rbInfo.toggleConflict.isEmpty());
        QVERIFY(rbInfo.flagConflict.isEmpty());

        const QString conflict = uR"(
bind
	flags:
	modmask: 5
	submap:
	key: 9
	description: Screenshot tool
	dispatcher: exec
	arg: grim

bind
	flags:
	modmask: 5
	submap:
	key: 8
	description:
	dispatcher: exec
	arg: my-other-app
)"_s;
        const auto cInfo = inspectHyprlandBinds(conflict);
        QVERIFY(!cInfo.toggleBoundToReelBrief);
        QVERIFY(!cInfo.flagBoundToReelBrief);
        QCOMPARE(cInfo.toggleConflict, u"Screenshot tool"_s);
        QCOMPARE(cInfo.flagConflict, u"exec my-other-app"_s);
        const QString hint = formatHyprlandConflictHint(cInfo);
        QVERIFY(hint.contains(u"Ctrl+Shift+9"_s));
        QVERIFY(hint.contains(u"Screenshot tool"_s));
        QVERIFY(hint.contains(u"Ctrl+Shift+8"_s));
        QVERIFY(hint.contains(u"exec my-other-app"_s));
    }

    void kwinVersionCheckRequiresPlasma66OrNewer()
    {
        QVERIFY(!kwinSupportsCaptureExclusion(u""_s));
        QVERIFY(!kwinSupportsCaptureExclusion(u"KWin version: 5.27.11\n"_s));
        QVERIFY(!kwinSupportsCaptureExclusion(u"KWin version: 6.5.9\n"_s));
        QVERIFY(kwinSupportsCaptureExclusion(u"KWin version: 6.6.0\n"_s));
        QVERIFY(kwinSupportsCaptureExclusion(u"KWin version: 6.8.4\n"_s));
        QVERIFY(kwinSupportsCaptureExclusion(u"KWin version: 7.0.1\n"_s));
    }
};

QTEST_GUILESS_MAIN(HotkeysTests)
#include "hotkeys_tests.moc"
