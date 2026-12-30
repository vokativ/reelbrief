// Real QtDBus integration tests against fake_portal running on a private dbus-daemon.
// Never touches the user's real session bus.
#include "hotkeys.h"
#include "screencastportal.h"

#include <QDBusConnection>
#include <QDBusInterface>
#include <QDBusReply>
#include <QProcess>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QtTest>

using namespace Qt::StringLiterals;

namespace {
constexpr auto kControlService = "com.reelbrief.FakePortalControl";
constexpr auto kControlPath = "/com/reelbrief/FakePortalControl";
constexpr auto kControlIface = "com.reelbrief.FakePortalControl";

QString startPrivateBus(QProcess &daemon)
{
    const QString bin = QStandardPaths::findExecutable(u"dbus-daemon"_s);
    if (bin.isEmpty())
        return {};
    daemon.start(bin, {u"--session"_s, u"--nofork"_s, u"--print-address=1"_s});
    if (!daemon.waitForStarted(5000))
        return {};
    if (!daemon.waitForReadyRead(5000)) {
        daemon.terminate();
        daemon.waitForFinished(2000);
        return {};
    }
    const QString addr = QString::fromLocal8Bit(daemon.readLine()).trimmed();
    if (addr.isEmpty()) {
        daemon.terminate();
        daemon.waitForFinished(2000);
        return {};
    }
    return addr;
}

QDBusInterface controlInterface()
{
    return QDBusInterface(QLatin1String(kControlService), QLatin1String(kControlPath),
                          QLatin1String(kControlIface), QDBusConnection::sessionBus());
}
} // namespace

class PortalDbusTests : public QObject {
    Q_OBJECT

public:
    explicit PortalDbusTests(bool busAvailable) : m_busAvailable(busAvailable) {}

private:
    bool m_busAvailable = false;
    QProcess m_fakePortal;

    QStringList callLog()
    {
        auto iface = controlInterface();
        QDBusReply<QStringList> reply = iface.call(u"callLog"_s);
        return reply.isValid() ? reply.value() : QStringList{};
    }

    void clearLog()
    {
        controlInterface().call(u"clearLog"_s);
    }

private slots:
    void initTestCase()
    {
        if (!m_busAvailable)
            QSKIP("dbus-daemon not available");
        const QString portalBin = qEnvironmentVariable("FAKE_PORTAL_BIN");
        QVERIFY2(!portalBin.isEmpty(), "FAKE_PORTAL_BIN must point to fake_portal");
        m_fakePortal.start(portalBin);
        QVERIFY2(m_fakePortal.waitForStarted(5000), qPrintable(m_fakePortal.errorString()));
        QVERIFY2(m_fakePortal.waitForReadyRead(5000), "fake_portal did not emit READY");
        QCOMPARE(QString::fromLocal8Bit(m_fakePortal.readLine()).trimmed(), u"READY"_s);
    }

    void cleanupTestCase()
    {
        if (m_fakePortal.state() != QProcess::NotRunning) {
            controlInterface().call(u"quit"_s);
            if (!m_fakePortal.waitForFinished(3000)) {
                m_fakePortal.terminate();
                m_fakePortal.waitForFinished(2000);
            }
        }
    }

    void hyprlandV1RegisterFirstBindDedupAndRestart()
    {
        auto ctrl = controlInterface();
        QVERIFY(ctrl.isValid());
        ctrl.call(u"configure"_s, u"hyprland_v1"_s, false);
        clearLog();
        qputenv("XDG_CURRENT_DESKTOP", "Hyprland");

        GlobalHotkeys hotkeys;
        QSignalSpy toggleSpy(&hotkeys, &GlobalHotkeys::toggleRequested);
        QSignalSpy invalidatedSpy(&hotkeys, &GlobalHotkeys::assignmentInvalidated);
        hotkeys.initialize(u"portal"_s);

        QTRY_VERIFY2_WITH_TIMEOUT(hotkeys.portalState() == u"ready"_s,
            qPrintable(u"state=%1 calls=%2"_s.arg(hotkeys.portalState(), callLog().join(u", "_s))), 5000);
        QVERIFY(hotkeys.portalAvailable());
        QCOMPARE(hotkeys.portalVersion(), 1u);
        QVERIFY(hotkeys.recordBound());
        QVERIFY(hotkeys.flagBound());
        QCOMPARE(hotkeys.recordStatus(), u"Key unknown \u2014 test it"_s);
        QCOMPARE(hotkeys.flagStatus(), u"Key unknown \u2014 test it"_s);

        const QStringList log = callLog();
        QVERIFY(!log.isEmpty());
        QCOMPARE(log.first(), u"Registry.Register:com.reelbrief.app"_s);
        QVERIFY(log.contains(u"GlobalShortcuts.ListShortcuts"_s));
        QVERIFY(log.contains(u"GlobalShortcuts.BindShortcuts"_s));

        // Held-key repeat suppression over real D-Bus signals.
        ctrl.call(u"triggerActivated"_s, u"toggle"_s);
        QTRY_COMPARE_WITH_TIMEOUT(toggleSpy.count(), 1, 3000);
        ctrl.call(u"triggerActivated"_s, u"toggle"_s);
        QTest::qWait(150);
        QCOMPARE(toggleSpy.count(), 1);
        ctrl.call(u"triggerDeactivated"_s, u"toggle"_s);
        QTest::qWait(80);
        ctrl.call(u"triggerActivated"_s, u"toggle"_s);
        QTRY_COMPARE_WITH_TIMEOUT(toggleSpy.count(), 2, 3000);

        // Portal restart (drop -> reacquire) triggers invalidation, re-register, and re-bind.
        clearLog();
        const int beforeInvalidated = invalidatedSpy.count();
        ctrl.call(u"dropAndReacquireName"_s, 120);
        QTRY_VERIFY_WITH_TIMEOUT(invalidatedSpy.count() > beforeInvalidated, 5000);
        QTRY_VERIFY_WITH_TIMEOUT(callLog().contains(u"Registry.Register:com.reelbrief.app"_s)
                                 && callLog().contains(u"GlobalShortcuts.BindShortcuts"_s), 5000);
        QTRY_VERIFY2_WITH_TIMEOUT(hotkeys.portalState() == u"ready"_s,
            qPrintable(u"state=%1 calls=%2"_s.arg(hotkeys.portalState(), callLog().join(u", "_s))), 5000);
    }

    void kdeV2ReusesBindingsUpdatesLiveAndConfigures()
    {
        auto ctrl = controlInterface();
        ctrl.call(u"configure"_s, u"kde_v2"_s, false);
        clearLog();
        qputenv("XDG_CURRENT_DESKTOP", "KDE");

        GlobalHotkeys hotkeys;
        QSignalSpy invalidatedSpy(&hotkeys, &GlobalHotkeys::assignmentInvalidated);
        hotkeys.initialize(u"portal"_s);

        QTRY_VERIFY2_WITH_TIMEOUT(hotkeys.portalState() == u"ready"_s,
            qPrintable(u"state=%1 calls=%2"_s.arg(hotkeys.portalState(), callLog().join(u", "_s))), 5000);
        QCOMPARE(hotkeys.portalVersion(), 2u);
        QCOMPARE(hotkeys.recordTrigger(), u"CTRL+SHIFT+9"_s);
        QCOMPARE(hotkeys.flagTrigger(), u"CTRL+SHIFT+8"_s);
        const QStringList log = callLog();
        QCOMPARE(log.first(), u"Registry.Register:com.reelbrief.app"_s);
        QVERIFY(!log.contains(u"GlobalShortcuts.BindShortcuts"_s));

        // Live ShortcutsChanged updates trigger text and invalidates saved verification.
        const int before = invalidatedSpy.count();
        ctrl.call(u"emitShortcutsChanged"_s, u"ALT+SHIFT+R"_s, u"ALT+SHIFT+F"_s);
        QTRY_COMPARE_WITH_TIMEOUT(hotkeys.recordTrigger(), u"ALT+SHIFT+R"_s, 3000);
        QCOMPARE(hotkeys.flagTrigger(), u"ALT+SHIFT+F"_s);
        QVERIFY(invalidatedSpy.count() > before);

        hotkeys.configureShortcuts();
        QTRY_VERIFY_WITH_TIMEOUT(callLog().contains(u"GlobalShortcuts.ConfigureShortcuts"_s), 3000);
    }

    void gnomeV2RebindsDeclinesRetriesAndHandlesSessionClosed()
    {
        auto ctrl = controlInterface();
        ctrl.call(u"configure"_s, u"gnome_v2"_s, true);
        clearLog();
        qputenv("XDG_CURRENT_DESKTOP", "GNOME");

        GlobalHotkeys hotkeys;
        hotkeys.initialize(u"portal"_s);
        QTRY_COMPARE_WITH_TIMEOUT(hotkeys.portalState(), u"declined"_s, 5000);
        QVERIFY(callLog().contains(u"GlobalShortcuts.BindShortcuts"_s));

        // Retry with bind allowed closes the old session and binds cleanly in a fresh session.
        ctrl.call(u"configure"_s, u"gnome_v2"_s, false);
        clearLog();
        hotkeys.setupShortcuts();
        QTRY_VERIFY2_WITH_TIMEOUT(hotkeys.portalState() == u"ready"_s,
            qPrintable(u"state=%1 calls=%2"_s.arg(hotkeys.portalState(), callLog().join(u", "_s))), 5000);
        QVERIFY(callLog().contains(u"Session.Close:gs"_s));
        QVERIFY(callLog().contains(u"GlobalShortcuts.BindShortcuts"_s));
        QVERIFY(hotkeys.recordBound() && hotkeys.flagBound());

        // Session.Closed resets phase and bindings cleanly.
        ctrl.call(u"closeLastGlobalSession"_s);
        QTRY_COMPARE_WITH_TIMEOUT(hotkeys.portalState(), u"idle"_s, 3000);
        QVERIFY(!hotkeys.recordBound());
        QVERIFY(!hotkeys.flagBound());
    }

    void screenCastEnforcesWindowOnlyAndHandlesCancelAndClose()
    {
        auto ctrl = controlInterface();
        QVERIFY(ctrl.isValid());

        // Desktop advertising WINDOW (bit 2) passes probe and grants a real fd + nodeId.
        ctrl.call(u"setScreenCastPreset"_s, u"window_ok"_s, 7u);
        clearLog();
        ScreenCastPortal sc;
        sc.probeAvailability();
        QTRY_VERIFY_WITH_TIMEOUT(sc.portalAvailable() && sc.windowCaptureSupported(), 5000);
        QCOMPARE(callLog().first(), u"Registry.Register:com.reelbrief.app"_s);

        QSignalSpy readySpy(&sc, &ScreenCastPortal::streamReady);
        QSignalSpy cancelledSpy(&sc, &ScreenCastPortal::cancelled);
        QSignalSpy failedSpy(&sc, &ScreenCastPortal::failed);
        QSignalSpy closedSpy(&sc, &ScreenCastPortal::sessionClosed);

        sc.requestWindowStream();
        QTRY_COMPARE_WITH_TIMEOUT(readySpy.count(), 1, 5000);
        const auto args = readySpy.takeFirst();
        const auto fd = args.at(0).value<QDBusUnixFileDescriptor>();
        QVERIFY(fd.isValid());
        QCOMPARE(args.at(1).toUInt(), 42u);
        QCOMPARE(args.at(2).toSize(), QSize(1280, 720));
        QVERIFY(callLog().contains(u"ScreenCast.SelectSources:types=2,multiple=0,persist=0"_s));
        QVERIFY(callLog().contains(u"ScreenCast.OpenPipeWireRemote"_s));

        ctrl.call(u"closeLastScreenCastSession"_s);
        QTRY_COMPARE_WITH_TIMEOUT(closedSpy.count(), 1, 3000);

        // Monitor returned when Window was requested MUST be rejected and session closed.
        ctrl.call(u"setScreenCastPreset"_s, u"monitor_rejected"_s, 7u);
        clearLog();
        sc.requestWindowStream();
        QTRY_COMPARE_WITH_TIMEOUT(failedSpy.count(), 1, 5000);
        QVERIFY(failedSpy.takeFirst().at(0).toString().contains(u"screen, not a window"_s));
        QVERIFY(callLog().contains(u"Session.Close:sc"_s));
        QVERIFY(!callLog().contains(u"ScreenCast.OpenPipeWireRemote"_s));

        // Missing source_type MUST be rejected too.
        ctrl.call(u"setScreenCastPreset"_s, u"missing_type"_s, 7u);
        clearLog();
        sc.requestWindowStream();
        QTRY_COMPARE_WITH_TIMEOUT(failedSpy.count(), 1, 5000);
        QVERIFY(failedSpy.takeFirst().at(0).toString().contains(u"Couldn't confirm"_s));
        QVERIFY(callLog().contains(u"Session.Close:sc"_s));

        // User cancel emits cancelled(), never failed().
        ctrl.call(u"setScreenCastPreset"_s, u"user_cancel"_s, 7u);
        clearLog();
        sc.requestWindowStream();
        QTRY_COMPARE_WITH_TIMEOUT(cancelledSpy.count(), 1, 5000);
        QCOMPARE(failedSpy.count(), 0);
        QVERIFY(callLog().contains(u"Session.Close:sc"_s));

        // Desktop without WINDOW bit (only MONITOR = 1) reports unsupported.
        ctrl.call(u"setScreenCastPreset"_s, u"window_ok"_s, 1u);
        sc.probeAvailability();
        QTRY_VERIFY_WITH_TIMEOUT(sc.portalAvailable() && !sc.windowCaptureSupported(), 5000);
    }
};

int main(int argc, char **argv)
{
    QProcess daemon;
    const QString addr = startPrivateBus(daemon);
    const bool ok = !addr.isEmpty();
    if (ok)
        qputenv("DBUS_SESSION_BUS_ADDRESS", addr.toLocal8Bit());
    else
        qputenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent-reelbrief-test-bus");

    QCoreApplication app(argc, argv);
    PortalDbusTests tc(ok);
    const int rc = QTest::qExec(&tc, argc, argv);

    if (daemon.state() != QProcess::NotRunning) {
        daemon.terminate();
        if (!daemon.waitForFinished(2000)) {
            daemon.kill();
            daemon.waitForFinished(1000);
        }
    }
    return rc;
}

#include "portal_dbus_tests.moc"
