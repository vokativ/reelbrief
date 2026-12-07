// Loads the real QML windows against the real Theme/Controller (offscreen, software scene graph),
// fails on any warning, and checks that nothing in the pill or the panel changes size or position
// while the numbers change.
#include "controller.h"
#include "fonts.h"
#include "platform.h"

#include <QFontDatabase>
#include <QGuiApplication>
#include <QMap>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QSettings>
#include <QTemporaryDir>
#include <QtTest>

#include <memory>

using namespace Qt::StringLiterals;

namespace {
QStringList g_warnings;
QtMessageHandler g_previousHandler = nullptr;

void collectWarnings(QtMsgType type, const QMessageLogContext &context, const QString &message)
{
    if (type == QtWarningMsg || type == QtCriticalMsg || type == QtFatalMsg)
        g_warnings << message;
    if (g_previousHandler)
        g_previousHandler(type, context, message);
}

QQuickItem *findItem(QQuickItem *root, const QString &name)
{
    if (root->objectName() == name)
        return root;
    for (QQuickItem *child : root->childItems())
        if (QQuickItem *found = findItem(child, name))
            return found;
    return nullptr;
}

// Position in window coordinates computed from x/y only: a bouncing `scale` is not a layout change.
QRectF layoutRect(const QQuickItem *item)
{
    QPointF pos;
    for (const QQuickItem *i = item; i && i->parentItem(); i = i->parentItem())
        pos += QPointF(i->x(), i->y());
    return QRectF(pos, QSizeF(item->width(), item->height()));
}

// Everything that has a size or position in the window, by objectName.
using Layout = QMap<QString, QRectF>;

Layout snapshot(QQuickWindow *window, const QStringList &names)
{
    Layout layout;
    layout[u"window"_s] = QRectF(QPointF(), QSizeF(window->width(), window->height()));
    for (const QString &name : names) {
        QQuickItem *item = findItem(window->contentItem(), name);
        if (!item)
            qFatal("no item named %s", qPrintable(name));
        layout[name] = layoutRect(item);
    }
    return layout;
}
} // namespace

class UiTests : public QObject {
    Q_OBJECT

private:
    std::unique_ptr<Platform> m_platform;
    std::unique_ptr<Controller> m_controller;
    std::unique_ptr<QTemporaryDir> m_config; // every test starts with the default settings

    // Renders the window (which also runs polish, so the positioners have laid everything out).
    static QImage render(QQuickWindow *window)
    {
        window->show();
        if (!QTest::qWaitForWindowExposed(window))
            qFatal("window was never exposed");
        return window->grabWindow();
    }

private slots:
    void init()
    {
        g_warnings.clear();
        m_config = std::make_unique<QTemporaryDir>();
        qputenv("REELBRIEF_CONFIG_DIR", m_config->path().toLocal8Bit());
        m_platform = std::make_unique<Platform>(false);
        m_platform->forceReducedMotion(true); // no running animation: renders are deterministic
        m_controller = std::make_unique<Controller>(m_platform.get());
    }

    void cleanup()
    {
        m_controller.reset();
        m_platform.reset();
        m_config.reset();
        QVERIFY2(g_warnings.isEmpty(), qPrintable(u"QML/Qt warnings:\n"_s + g_warnings.join(u'\n')));
    }

    void themeTokens()
    {
        // The same numbers as Sources/FeedbackRecorderApp/Theme.swift.
        QQuickWindow *pill = m_controller->pillWindow();
        QQmlComponent component(qmlEngine(pill));
        component.setData(R"(
            import QtQuick
            import ReelBrief
            QtObject {
                property color rec: Theme.rec
                property color flag: Theme.flag
                property color ready: Theme.ready
                property color voice: Theme.voice
                property color screen: Theme.screen
                property color graphite: Theme.graphite
                property color graphiteRaised: Theme.graphiteRaised
                property string display: Theme.displayFamily
                property string label: Theme.labelFamily
                property real tracking: Theme.labelTracking
            })", QUrl());
        std::unique_ptr<QObject> tokens(component.create());
        QVERIFY2(tokens, qPrintable(component.errorString()));
        const auto rgb = [&](const char *name, double r, double g, double b) {
            const QColor c = tokens->property(name).value<QColor>();
            QVERIFY2(qAbs(c.redF() - r) < 0.005 && qAbs(c.greenF() - g) < 0.005 && qAbs(c.blueF() - b) < 0.005, name);
        };
        rgb("rec", 1.00, 0.23, 0.19);
        QCOMPARE(tokens->property("rec").value<QColor>().name(), u"#ff3b30"_s);
        rgb("flag", 1.00, 0.58, 0.00);
        rgb("ready", 0.20, 0.78, 0.35);
        rgb("voice", 0.25, 0.55, 1.00);
        rgb("screen", 0.62, 0.42, 1.00);
        rgb("graphite", 0.11, 0.11, 0.12);
        rgb("graphiteRaised", 0.19, 0.19, 0.21);
        QCOMPARE(tokens->property("display").toString(), u"Barlow Condensed"_s);
        QCOMPARE(tokens->property("label").toString(), u"JetBrains Mono"_s);
        QVERIFY(qAbs(tokens->property("tracking").toDouble() - 0.9) < 1e-9);

        // The embedded fonts are registered, so output does not depend on what the machine has.
        const QStringList families = QFontDatabase::families();
        QVERIFY(families.contains(u"Barlow Condensed"_s));
        QVERIFY(families.contains(u"JetBrains Mono"_s));
    }

    void windowsLoadInEveryState_data()
    {
        QTest::addColumn<bool>("dark");
        QTest::addColumn<bool>("recording");
        QTest::newRow("light idle") << false << false;
        QTest::newRow("dark idle") << true << false;
        QTest::newRow("light recording") << false << true;
        QTest::newRow("dark recording") << true << true;
    }

    void windowsLoadInEveryState()
    {
        QFETCH(bool, dark);
        QFETCH(bool, recording);
        m_platform->forceDark(dark);
        m_controller->preview(recording, 754, 3, true);

        const QImage panel = render(m_controller->panelWindow());
        QVERIFY(!panel.isNull());
        QCOMPARE(panel.size(), m_controller->panelWindow()->size());
        // The panel follows light/dark: its top-left interior pixel is the panel base colour.
        const QColor base = panel.pixelColor(30, 8);
        QVERIFY2((base.lightness() < 128) == dark, qPrintable(base.name()));

        if (recording) {
            const QImage pill = render(m_controller->pillWindow());
            QVERIFY(!pill.isNull());
            // The pill is always dark, in light mode too.
            const QColor body = pill.pixelColor(pill.width() / 2, pill.height() - 20);
            QVERIFY2(body.lightness() < 80, qPrintable(body.name()));
        }
    }

    void pillNeverChangesSizeOrPosition()
    {
        const QStringList names = {u"capsule"_s, u"content"_s, u"timer"_s, u"flagColumn"_s, u"keyHintBox"_s,
                                   u"keyHint"_s, u"flagKey"_s, u"stopKey"_s};
        m_controller->preview(true, 0, 0, false);
        QQuickWindow *pill = m_controller->pillWindow();
        render(pill);
        const Layout reference = snapshot(pill, names);
        QQuickItem *stop = findItem(pill->contentItem(), u"stopKey"_s);
        QQuickItem *flagKey = findItem(pill->contentItem(), u"flagKey"_s);
        QQuickItem *hintBox = findItem(pill->contentItem(), u"keyHintBox"_s);
        QQuickItem *badge = findItem(pill->contentItem(), u"badge"_s);
        QQuickItem *timer = findItem(pill->contentItem(), u"timer"_s);
        QVERIFY(stop && flagKey && hintBox && badge && timer);
        const QRectF stopRect = reference[u"stopKey"_s];
        const QImage stopReference = render(pill).copy(stopRect.toAlignedRect().adjusted(-3, -3, 3, 3));
        QVERIFY(!stopReference.isNull());
        QVERIFY(!badge->isVisible()); // no flags yet: no badge

        // Every elapsed text a recording can show: 00:00 ... 59:59, 1:00:00 ... 10:00:00 ... 99:59:59.
        const QList<int> seconds = {0, 1, 9, 10, 11, 59, 60, 61, 119, 599, 600, 601, 3599, 3600, 3601, 4000,
                                    7199, 36000, 36001, 359999};
        // Flag counts around every digit boundary, and above the badge's two digits.
        const QList<int> flags = {0, 1, 2, 9, 10, 11, 19, 20, 98, 99, 100, 101, 250, 999};
        QRectF badgeRect;

        const auto check = [&](int s, int f, bool keysLit, const char *what) {
            m_controller->preview(true, s, f, keysLit);
            const QImage image = render(pill);
            const QString state = u"%1: elapsed %2, flags %3, keys lit %4"_s
                                      .arg(QLatin1StringView(what), Controller::formatElapsed(s)).arg(f).arg(keysLit);
            const Layout now = snapshot(pill, names);
            for (const QString &name : names + QStringList{u"window"_s})
                QVERIFY2(now[name] == reference[name],
                         qPrintable(u"%1 moved or resized (%2) in %3"_s.arg(name, QDebug::toString(now[name]), state)));
            QCOMPARE(timer->property("text").toString(), Controller::formatElapsed(s));
            // The key caps and the FLAG button share exactly one width and one axis.
            QCOMPARE(hintBox->width(), flagKey->width());
            QCOMPARE(hintBox->x(), flagKey->x());
            QCOMPARE(badge->isVisible(), f > 0);
            if (f > 0) {
                const QRectF rect(badge->x(), badge->y(), badge->width(), badge->height());
                if (badgeRect.isNull())
                    badgeRect = rect;
                QVERIFY2(rect == badgeRect, qPrintable(u"badge changed (%1) in %2"_s.arg(QDebug::toString(rect), state)));
            }
            // And the Stop key is the same picture, pixel for pixel.
            QVERIFY2(image.copy(stopRect.toAlignedRect().adjusted(-3, -3, 3, 3)) == stopReference,
                     qPrintable(u"Stop key looks different in "_s + state));
        };

        for (const int s : seconds)
            check(s, 0, false, "timer");
        for (const int f : flags)
            check(754, f, false, "flags");
        for (const int s : seconds)
            for (const int f : {0, 3, 100})
                check(s, f, f == 3, "both");
        // The renders really follow the state (so the pixel checks above are not comparing blanks).
        m_controller->preview(true, 0, 0, false);
        const QImage plain = render(pill);
        m_controller->preview(true, 754, 3, true);
        QVERIFY(render(pill) != plain);

        // The same while the FLAG key bounces: flag() through the controller starts the pulse.
        m_controller->preview(true, 5, 0, false);
        m_controller->flag();
        QVERIFY(m_controller->flagPulse());
        QVERIFY(m_controller->keysLit());
        render(pill);
        const Layout pulsing = snapshot(pill, names);
        for (const QString &name : names)
            QVERIFY2(pulsing[name] == reference[name] || name == u"timer"_s, qPrintable(name + u" moved while flagging"_s));
    }

    void panelNeverChangesSizeOrPosition()
    {
        const QStringList names = {u"content"_s, u"modeBox"_s, u"soundRow"_s, u"micSwitch"_s, u"systemSwitch"_s,
                                   u"recordKey"_s, u"shortcutChip"_s, u"flagTip"_s, u"footer"_s};
        m_controller->preview(false, 0, 0, false);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        const Layout reference = snapshot(panel, names);

        const auto check = [&](bool recording, int mode, int seconds, const char *what) {
            m_controller->preview(recording, seconds, 0, false);
            m_controller->setMode(mode);
            if (recording)
                m_controller->pillWindow()->hide();
            render(panel);
            const Layout now = snapshot(panel, names);
            for (auto it = reference.cbegin(); it != reference.cend(); ++it)
                QVERIFY2(now[it.key()] == it.value(),
                         qPrintable(u"%1 changed (%2) in %3 recording=%4 mode=%5 elapsed=%6"_s
                                        .arg(it.key(), QDebug::toString(now[it.key()]), QLatin1StringView(what))
                                        .arg(recording).arg(mode).arg(seconds)));
        };
        for (const int mode : {0, 1, 2})
            check(false, mode, 0, "idle");
        // Any combination of the sound switches, idle or recording, and a notice instead of the explanation.
        for (const bool mic : {false, true}) {
            for (const bool system : {false, true}) {
                m_controller->preview(false, 0, 0, false);
                m_controller->setCaptureMic(mic);
                m_controller->setCaptureSystemAudio(system);
                check(false, 0, 0, "idle with switches");
                check(true, 0, 754, "recording with switches");
            }
        }
        m_controller->preview(false, 0, 0, false);
        m_controller->setCaptureMic(true);
        m_controller->setCaptureSystemAudio(true);
        check(false, 0, 0, "idle");
        for (const int seconds : {0, 9, 59, 60, 754, 3599, 3600, 36000})
            check(true, 0, seconds, "recording");
        QCOMPARE(m_controller->mode(), 0);
    }

    void modeIsLockedWhileRecording()
    {
        m_controller->setMode(2);
        QCOMPARE(m_controller->mode(), 2);
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        m_controller->setMode(1);
        QCOMPARE(m_controller->mode(), 2); // locked
        m_controller->toggle();
        QVERIFY(!m_controller->recording());
        m_controller->setMode(1);
        QCOMPARE(m_controller->mode(), 1);
    }

    void soundSwitchesAreOnByDefaultAndRemembered()
    {
        QVERIFY(m_controller->captureMic());
        QVERIFY(m_controller->captureSystemAudio());
        m_controller->setCaptureSystemAudio(false);
        QVERIFY(m_controller->captureMic());
        QVERIFY(!m_controller->captureSystemAudio());
        // org ReelBrief, app ReelBrief: the next start of the app sees the same switches.
        Controller again(m_platform.get());
        QVERIFY(again.captureMic());
        QVERIFY(!again.captureSystemAudio());
        again.setCaptureMic(false);
        Controller third(m_platform.get());
        QVERIFY(!third.captureMic());
        QVERIFY(!third.captureSystemAudio());
        const QSettings stored(QSettings::IniFormat, QSettings::UserScope, u"ReelBrief"_s, u"ReelBrief"_s);
        QCOMPARE(stored.value(u"captureMic"_s).toBool(), false);
        QCOMPARE(stored.value(u"captureSystemAudio"_s).toBool(), false);
    }

    void soundSwitchesAreLockedWhileRecording()
    {
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        QVERIFY(m_controller->locked());
        m_controller->setCaptureMic(false);
        m_controller->setCaptureSystemAudio(false);
        QVERIFY(m_controller->captureMic());
        QVERIFY(m_controller->captureSystemAudio());
        m_controller->toggle();
        QVERIFY(!m_controller->locked());
        m_controller->setCaptureMic(false);
        QVERIFY(!m_controller->captureMic());
    }

    void panelSwitchesFollowTheSettingsAndLockWhileRecording()
    {
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        QQuickItem *mic = findItem(panel->contentItem(), u"micSwitch"_s);
        QQuickItem *system = findItem(panel->contentItem(), u"systemSwitch"_s);
        QVERIFY(mic && system);
        QCOMPARE(mic->property("title").toString(), u"Microphone"_s);
        QCOMPARE(system->property("title").toString(), u"Computer sound"_s);
        QVERIFY(mic->x() < system->x()); // Mac order: Microphone first
        QVERIFY(mic->property("checked").toBool() && system->property("checked").toBool());
        QVERIFY(!mic->property("locked").toBool());

        const auto center = [&](QQuickItem *item) { return layoutRect(item).center().toPoint(); };
        // A click flips the switch (and the setting).
        QTest::mouseClick(panel, Qt::LeftButton, {}, center(system));
        QVERIFY(!m_controller->captureSystemAudio());
        QVERIFY(!system->property("checked").toBool());
        QVERIFY(m_controller->captureMic());
        QTest::mouseClick(panel, Qt::LeftButton, {}, center(system));
        QVERIFY(m_controller->captureSystemAudio());

        // Recording: both are locked, a click does nothing, and the lock note is what the box says.
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        m_controller->pillWindow()->hide();
        render(panel);
        QVERIFY(mic->property("locked").toBool() && system->property("locked").toBool());
        QTest::mouseClick(panel, Qt::LeftButton, {}, center(mic));
        QTest::mouseClick(panel, Qt::LeftButton, {}, center(system));
        QVERIFY(m_controller->captureMic() && m_controller->captureSystemAudio());
        QQuickItem *lockNote = findItem(panel->contentItem(), u"lockNote"_s);
        QVERIFY(lockNote && lockNote->isVisible());
        QVERIFY(lockNote->property("text").toString().contains(u"Recording in progress"));
        m_controller->toggle();
        render(panel);
        QVERIFY(!mic->property("locked").toBool());
        QTest::mouseClick(panel, Qt::LeftButton, {}, center(mic));
        QVERIFY(!m_controller->captureMic());
    }

    void aRecordingThatCannotStartSaysSoPlainly()
    {
        qputenv("REELBRIEF_FAKE_RECORDER", "unavailable");
        Controller missing(m_platform.get());
        qputenv("REELBRIEF_FAKE_RECORDER", "1");
        const QString sentence = u"Recording needs gpu-screen-recorder on this computer for now."_s;
        QCOMPARE(missing.handleCommand(u"toggle"_s), u"error: "_s + sentence);
        QVERIFY(!missing.recording());
        QVERIFY(!missing.locked());
        QCOMPARE(missing.notice(), sentence);
        QCOMPARE(missing.handleCommand(u"status"_s), u"ok idle"_s);
        QCOMPARE(missing.handleCommand(u"last"_s), u"error: no recording yet"_s);
    }

    void lastRecordingIsReported()
    {
        QCOMPARE(m_controller->handleCommand(u"last"_s), u"error: no recording yet"_s);
        m_controller->toggle();
        QVERIFY(m_controller->lastRecording().isEmpty());
        m_controller->toggle();
        QVERIFY(m_controller->lastRecording().endsWith(u".mp4"));
        QCOMPARE(m_controller->handleCommand(u"last"_s), u"ok "_s + m_controller->lastRecording());
    }

    void hotkeyFlagLightsTheKeysButAClickDoesNot()
    {
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        QVERIFY(!m_controller->keysLit());

        m_controller->flagClick();
        QCOMPARE(m_controller->flags(), 1);
        QVERIFY(m_controller->flagPulse());
        QVERIFY(!m_controller->keysLit());

        m_controller->flag();
        QCOMPARE(m_controller->flags(), 2);
        QVERIFY(m_controller->keysLit());
        // The light is brief.
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->keysLit(), 2000);
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->flagPulse(), 2000);
        m_controller->toggle();
    }

    void commandReplies()
    {
        QCOMPARE(m_controller->handleCommand(u"flag"_s), u"error: not recording"_s);
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok idle"_s);
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok recording"_s);
        QCOMPARE(m_controller->handleCommand(u"flag"_s), u"ok flags=1"_s);
        QCOMPARE(m_controller->handleCommand(u"flag"_s), u"ok flags=2"_s);
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok recording 00:00 flags=2"_s);
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok stopped"_s);
        QVERIFY(m_controller->handleCommand(u"bogus"_s).startsWith(u"error"));
    }

    void elapsedFormat()
    {
        QCOMPARE(Controller::formatElapsed(0), u"00:00"_s);
        QCOMPARE(Controller::formatElapsed(9), u"00:09"_s);
        QCOMPARE(Controller::formatElapsed(59 * 60 + 59), u"59:59"_s);
        QCOMPARE(Controller::formatElapsed(3600), u"1:00:00"_s);
        QCOMPARE(Controller::formatElapsed(10 * 3600), u"10:00:00"_s);
        QCOMPARE(Controller::formatElapsed(-5), u"00:00"_s);
    }
};

int main(int argc, char *argv[])
{
    // Same on every machine: software scene graph, offscreen, no scale factor.
    qputenv("QT_QPA_PLATFORM", "offscreen");
    qputenv("QT_QUICK_BACKEND", "software");
    qunsetenv("QT_SCALE_FACTOR");
    qputenv("REELBRIEF_FAKE_RECORDER", "1"); // no capture in tests
    QGuiApplication app(argc, argv);
    loadEmbeddedFonts();
    g_previousHandler = qInstallMessageHandler(collectWarnings);
    UiTests tests;
    return QTest::qExec(&tests, argc, argv);
}

#include "ui_tests.moc"
