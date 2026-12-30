// Loads the real QML windows against the real Theme/Controller (offscreen, software scene graph),
// fails on any warning, and checks that nothing in the pill or the panel changes size or position
// while the numbers change.
#include "controller.h"
#include "fake_cli.h"
#include "fonts.h"
#include "platform.h"
#include "recorder.h"
#include "prefs.h"

#include <QClipboard>
#include <QFile>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QMap>
#include <QRegularExpression>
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
    std::unique_ptr<QTemporaryDir> m_work;   // folders and fake-CLI files of one test

    // The file the fake recorder reports as its recording (the test makes it).
    static QString fakeRecording() { return QDir::temp().filePath(u"reelbrief-fake-recording.mp4"_s); }
    static void makeFakeRecording()
    {
        QFile file(fakeRecording());
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("not really an mp4");
    }
    QString cliFile(const QString &name) const { return m_work->filePath(u"cli/"_s + name); }
    void setCliHold(bool hold) const
    {
        QFile file(cliFile(u"hold"_s));
        if (hold)
            (void)file.open(QIODevice::WriteOnly);
        else
            file.remove();
    }
    // Points the controller at the fake reelbrief-cli (this test binary, see fake_cli.h): its exit code, and
    // whether it waits until setCliHold(false).
    void useFakeCli(int exitCode, bool hold) const
    {
        QDir().mkpath(cliFile({}));
        QFile exit(cliFile(u"exit"_s));
        QVERIFY(exit.open(QIODevice::WriteOnly));
        exit.write(QByteArray::number(exitCode));
        exit.close();
        setCliHold(hold);
        qputenv("REELBRIEF_CLI", QCoreApplication::applicationFilePath().toLocal8Bit());
        qputenv("REELBRIEF_FAKE_CLI_DIR", cliFile({}).toLocal8Bit());
    }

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
        m_work = std::make_unique<QTemporaryDir>();
        qputenv("REELBRIEF_CONFIG_DIR", m_config->path().toLocal8Bit());
        // The settings the tests rely on (the Prefs singleton lives for the whole run): no review window after a
        // brief, no question before recording, nothing else that changes what a brief is made with.
        Prefs *prefs = Prefs::instance();
        prefs->setReviewAfterRecording(false);
        prefs->setAskBeforeRecording(false);
        prefs->setLogClicks(false);
        prefs->setNameClicks(false);
        prefs->setOnlyAppId({});
        prefs->setOnlyAppName({});
        prefs->setSaveSubtitles(true);
        prefs->setSpeechLanguage({});
        prefs->setSensitivity(u"medium"_s);
        prefs->setHidePillWhileRecording(false);
        prefs->setShortcutsMode({});
        prefs->setVerifiedShortcutsSig({});
        prefs->setVerifiedShortcutSource({});
        prefs->setRecordShortcutVerified(false);
        prefs->setFlagShortcutVerified(false);
        MicrophoneGate::instance()->reset(); // no request, watch or count of an earlier test
        m_platform = std::make_unique<Platform>(false);
        m_platform->forceReducedMotion(true); // no running animation: renders are deterministic
        m_controller = std::make_unique<Controller>(m_platform.get());
        // Nothing a test makes lands in the user's own Documents or Videos.
        m_controller->setSaveFolder(m_work->filePath(u"Documents/ReelBrief"_s));
        m_controller->setVideosFolder(m_work->filePath(u"Videos/ReelBrief"_s));
    }

    void cleanup()
    {
        m_controller.reset();
        m_platform.reset();
        QFile::remove(fakeRecording());
        QFile::remove(QFileInfo(fakeRecording()).dir().filePath(u"reelbrief-fake-recording.events.json"_s));
        qunsetenv("REELBRIEF_CLI");
        qunsetenv("REELBRIEF_VERIFY_HOLD");
        qunsetenv("REELBRIEF_FAKE_CLI_DIR");
        qunsetenv("REELBRIEF_FAKE_MICROPHONE");
        MicrophoneGate::instance()->reset();
        m_work.reset();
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
        rgb("rec", 1.000, 0.271, 0.227);
        QCOMPARE(tokens->property("rec").value<QColor>().name(), u"#ff453a"_s);
        rgb("flag", 1.000, 0.624, 0.039);
        rgb("ready", 0.188, 0.820, 0.345);
        rgb("voice", 0.039, 0.518, 1.000);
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
                                   u"sourcePicker"_s, u"projectPicker"_s, u"projectNote"_s,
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

    void aRecordingThatFailsAfterThePanelWentAwayBringsThePanelBack()
    {
        m_controller->showPanel();
        QVERIFY(m_controller->panelShowing());
        m_controller->toggle(); // started from the panel
        QVERIFY(m_controller->recording());
        m_controller->hidePanel(); // what Record does to a popup panel
        QVERIFY(!m_controller->panelShowing());
        Recorder *recorder = m_controller->findChild<Recorder *>();
        QVERIFY(recorder);
        const QString sentence = u"ReelBrief can't use the microphone. Turn on microphone access in Windows Settings \u2192 Privacy & security \u2192 Microphone."_s;
        emit recorder->failed(sentence);
        QVERIFY(!m_controller->recording());
        QVERIFY(m_controller->panelShowing());
        QCOMPARE(m_controller->notice(), sentence);
        QCOMPARE(m_controller->noticeAction(), u"microphone"_s);
    }

    void lastRecordingIsReported()
    {
        // Video mode: the recording moves into the videos folder under its Mac name.
        m_controller->setMode(2);
        QCOMPARE(m_controller->handleCommand(u"last"_s), u"error: no recording yet"_s);
        m_controller->toggle();
        QVERIFY(m_controller->lastRecording().isEmpty());
        makeFakeRecording();
        m_controller->toggle();
        const QString last = m_controller->lastRecording();
        QVERIFY2(QRegularExpression(uR"(/ReelBrief_\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.mp4$)"_s).match(last).hasMatch(), qPrintable(last));
        QCOMPARE(QFileInfo(last).absolutePath(), m_controller->videosFolder());
        QVERIFY(QFileInfo::exists(last));
        QVERIFY(!QFileInfo::exists(fakeRecording()));
        QVERIFY(m_controller->notice().isEmpty());
        QCOMPARE(m_controller->handleCommand(u"last"_s), u"ok "_s + last);
    }

    void theModeIsRememberedAndTheFoldersHaveDefaults()
    {
        QCOMPARE(m_controller->mode(), 0); // Brief
        m_controller->setMode(1);
        Controller second(m_platform.get());
        QCOMPARE(second.mode(), 1);
        // A fresh settings file: Documents/ReelBrief and Videos/ReelBrief of this user.
        QTemporaryDir fresh;
        qputenv("REELBRIEF_CONFIG_DIR", fresh.path().toLocal8Bit());
        Controller defaults(m_platform.get());
        qputenv("REELBRIEF_CONFIG_DIR", m_config->path().toLocal8Bit());
        QCOMPARE(defaults.mode(), 0);
        QVERIFY(defaults.saveFolder().endsWith(u"/ReelBrief"));
        QVERIFY(defaults.videosFolder().endsWith(u"/ReelBrief"));
        QVERIFY(defaults.saveFolder() != defaults.videosFolder());
    }

    void aModeChangedWhileTheNotesAreMadeAppliesToTheNextRecording()
    {
        useFakeCli(0, /*hold*/ true);
        m_controller->setMode(1); // Brief + Video
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QVERIFY(m_controller->processing());
        m_controller->setMode(0);
        QCOMPARE(m_controller->mode(), 0);
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(cliFile(u"args.txt"_s)), 10000);
        setCliHold(false);
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        QFile args(cliFile(u"args.txt"_s));
        QVERIFY(args.open(QIODevice::ReadOnly));
        QVERIFY(args.readAll().contains("--keep-video"));
        QVERIFY(!QFileInfo::exists(fakeRecording())); // and the original is gone once the kept copy exists
    }

    void aBriefShowsProgressThenDeletesTheRecording()
    {
        useFakeCli(0, /*hold*/ true);
        QQuickWindow *panel = m_controller->panelWindow();
        QQuickItem *note = findItem(panel->contentItem(), u"modeNote"_s);
        QQuickItem *status = findItem(panel->contentItem(), u"status"_s);
        QVERIFY(note && status);
        QVERIFY(note->property("text").toString().startsWith(u"You get notes"));

        m_controller->toggle();
        makeFakeRecording();
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok stopped"_s);
        QVERIFY(m_controller->processing());
        QVERIFY(!m_controller->locked());
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok processing"_s);
        QCOMPARE(note->property("text").toString(), u"Step 1 of 4: Transcribing voice"_s);
        QCOMPARE(m_controller->processingStep(), 1);
        QCOMPARE(m_controller->processingTotalSteps(), 4);
        QCOMPARE(status->property("text").toString(), u"Working"_s);
        // A new recording has to wait; nothing is deleted yet.
        QVERIFY(m_controller->handleCommand(u"toggle"_s).startsWith(u"error: "));
        QVERIFY(QFileInfo::exists(fakeRecording()));

        setCliHold(false);
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok idle"_s);
        QVERIFY(!QFileInfo::exists(fakeRecording()));
        QVERIFY(m_controller->notice().isEmpty());
        QCOMPARE(m_controller->lastRecording(), m_controller->saveFolder() + u"/feedback/fake/FEEDBACK.md"_s);
        QVERIFY(note->property("text").toString().startsWith(u"You get notes"));
        QCOMPARE(status->property("text").toString(), u"Ready"_s);
    }

    void aBriefThatFailsKeepsTheRecordingAndSaysWhereItIs()
    {
        useFakeCli(1, /*hold*/ false);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        QVERIFY(QFileInfo::exists(fakeRecording()));
        QVERIFY2(m_controller->notice().contains(QDir::toNativeSeparators(fakeRecording())), qPrintable(m_controller->notice()));
        QCOMPARE(m_controller->lastRecording(), fakeRecording());
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok idle"_s);
    }

    void copyAiPromptCopiesTheGeneratedPromptOfTheLastBrief()
    {
        useFakeCli(0, /*hold*/ false);
        QClipboard *clipboard = QGuiApplication::clipboard();
        // Before any brief there is only the sample.
        m_controller->copyPrompt();
        QVERIFY2(clipboard->text().startsWith(u"You are reviewing a ReelBrief recording"), qPrintable(clipboard->text()));

        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        const QString generated = u"Prompt for session fake.\nSecond line."_s;
        m_controller->copyPrompt();
        QCOMPARE(clipboard->text(), generated);
        QCOMPARE(m_controller->handleCommand(u"copy"_s), u"ok"_s);
        QCOMPARE(clipboard->text(), generated);

        // A newer brief gives its own prompt.
        makeFakeRecording();
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        m_controller->copyPrompt();
        QCOMPARE(clipboard->text(), u"Prompt for session fake-2.\nSecond line."_s);
        // A brief that failed does not replace it.
        useFakeCli(1, false);
        makeFakeRecording();
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        m_controller->copyPrompt();
        QCOMPARE(clipboard->text(), u"Prompt for session fake-2.\nSecond line."_s);
        QVERIFY(QFileInfo::exists(fakeRecording()));

        // After a restart it is still the prompt of the last finished brief, while that brief's notes exist.
        clipboard->setText(u"something else"_s);
        Controller restarted(m_platform.get());
        restarted.copyPrompt();
        QCOMPARE(clipboard->text(), u"Prompt for session fake-2.\nSecond line."_s);
    }

    void aPromptWhoseNotesAreGoneIsNotOfferedAfterARestart()
    {
        useFakeCli(0, false);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        QVERIFY(QFile::remove(m_controller->lastRecording()));
        Controller restarted(m_platform.get());
        restarted.copyPrompt();
        QVERIFY(QGuiApplication::clipboard()->text().startsWith(u"You are reviewing a ReelBrief recording"));
    }

    void cancelingTheNotesKeepsTheRecordingAndGoesBackToIdle()
    {
        useFakeCli(0, /*hold*/ true);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QVERIFY(m_controller->processing());
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(cliFile(u"args.txt"_s)), 10000);
        m_controller->cancelNotes();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 15000);
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok idle"_s);
        QVERIFY(QFileInfo::exists(fakeRecording()));
        QVERIFY(QFileInfo::exists(QFileInfo(fakeRecording()).dir().filePath(u"reelbrief-fake-recording.events.json"_s)));
        QVERIFY2(m_controller->notice().contains(QDir::toNativeSeparators(fakeRecording())), qPrintable(m_controller->notice()));
        QCOMPARE(m_controller->lastRecording(), fakeRecording());
        // Nothing to cancel any more; and a new recording can start.
        m_controller->cancelNotes();
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok recording"_s);
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok stopped"_s);
    }

    // Brief + Video: the CLI has copied the recording into the notes folder and is still busy when the user stops it.
    // The CLI never moves the recording, so it is exactly where it was, and that is what the user is told.
    void cancelingAfterTheCliCopiedTheVideoLeavesTheRecordingIntactAndSaysWhere()
    {
        useFakeCli(0, /*hold*/ false);
        QFile mode(cliFile(u"mode"_s));
        QVERIFY(mode.open(QIODevice::WriteOnly));
        mode.write("keephang");
        mode.close();
        m_controller->setMode(1);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QVERIFY(m_controller->processing());
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(cliFile(u"keep-reached"_s)), 10000);
        QVERIFY(QFileInfo::exists(m_controller->saveFolder() + u"/feedback/fake/reelbrief-fake-recording.mp4"_s)); // the copy
        m_controller->cancelNotes();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 15000);
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok idle"_s);
        QFile recording(fakeRecording());
        QVERIFY(recording.open(QIODevice::ReadOnly));
        QCOMPARE(recording.readAll(), QByteArray("not really an mp4"));
        QVERIFY(QFileInfo::exists(QFileInfo(fakeRecording()).dir().filePath(u"reelbrief-fake-recording.events.json"_s)));
        QVERIFY2(m_controller->notice().contains(QDir::toNativeSeparators(fakeRecording())), qPrintable(m_controller->notice()));
        QCOMPARE(m_controller->lastRecording(), fakeRecording());
        QCOMPARE(m_controller->handleCommand(u"last"_s), u"ok "_s + fakeRecording());
    }

    // The CLI has exited with 0 and its receipt is being checked (parked by REELBRIEF_VERIFY_HOLD): the tray still offers
    // Stop Making Notes. Pressing it keeps everything; without it the same run deletes the recording as usual.
    void cancelingWhileTheReceiptIsBeingCheckedKeepsTheRecording_data()
    {
        QTest::addColumn<int>("appMode");
        QTest::addColumn<bool>("cancel");
        QTest::newRow("brief, cancelled") << 0 << true;
        QTest::newRow("brief + video, cancelled") << 1 << true;
        QTest::newRow("brief, left alone") << 0 << false;
        QTest::newRow("brief + video, left alone") << 1 << false;
    }

    void cancelingWhileTheReceiptIsBeingCheckedKeepsTheRecording()
    {
        QFETCH(int, appMode);
        QFETCH(bool, cancel);
        useFakeCli(0, /*hold*/ false);
        const QString hold = cliFile(u"verify-hold"_s);
        QFile holdFile(hold);
        QVERIFY(holdFile.open(QIODevice::WriteOnly));
        holdFile.close();
        qputenv("REELBRIEF_VERIFY_HOLD", hold.toLocal8Bit());
        m_controller->setMode(appMode);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QVERIFY(m_controller->processing());
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(hold + u".reached"_s), 10000); // the CLI is done, the check waits
        QVERIFY(m_controller->processing()); // and the app still says so
        QVERIFY(QFileInfo::exists(fakeRecording()));
        const QString events = QFileInfo(fakeRecording()).dir().filePath(u"reelbrief-fake-recording.events.json"_s);

        if (!cancel) {
            QVERIFY(QFile::remove(hold));
            QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
            QVERIFY(!QFileInfo::exists(fakeRecording()));
            QVERIFY(!QFileInfo::exists(events));
            QCOMPARE(m_controller->lastRecording(), m_controller->saveFolder() + u"/feedback/fake/FEEDBACK.md"_s);
            return;
        }
        m_controller->cancelNotes();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 5000); // no waiting for the file to be compared in full
        QVERIFY(QFile::remove(hold)); // letting go afterwards changes nothing
        QTest::qWait(200);
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok idle"_s);
        QFile recording(fakeRecording());
        QVERIFY(recording.open(QIODevice::ReadOnly));
        QCOMPARE(recording.readAll(), QByteArray("not really an mp4"));
        QVERIFY(QFileInfo::exists(events));
        QVERIFY2(m_controller->notice().contains(QDir::toNativeSeparators(fakeRecording())), qPrintable(m_controller->notice()));
        QCOMPARE(m_controller->lastRecording(), fakeRecording());
        QVERIFY(QFileInfo::exists(m_controller->saveFolder() + u"/feedback/fake/FEEDBACK.md"_s)); // the CLI's own work stays

        // Nothing is stuck: a new recording can start.
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok recording"_s);
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok stopped"_s);
    }

    void aMissingNotesToolKeepsTheRecordingAndSaysWhereItIs()
    {
        qputenv("REELBRIEF_CLI", m_work->filePath(u"no-such-cli"_s).toLocal8Bit());
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QVERIFY(!m_controller->processing());
        QVERIFY(QFileInfo::exists(fakeRecording()));
        QVERIFY2(m_controller->notice().contains(QDir::toNativeSeparators(fakeRecording())), qPrintable(m_controller->notice()));
        QCOMPARE(m_controller->lastRecording(), fakeRecording());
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

    // --- Screen or Device, Save to, the latest brief -----------------------------------------------

    static AndroidDevice pixel() { return AndroidDevice{u"R5CT123"_s, u"Pixel 8"_s, u"device"_s}; }
    static AndroidDevice lockedPhone() { return AndroidDevice{u"ABC999"_s, u"Galaxy S24"_s, u"unauthorized"_s}; }
    QString mainScreen() const { return m_controller->sources().first().toMap().value(u"id"_s).toString(); }
    static QPoint centerOf(QQuickItem *item) { return layoutRect(item).center().toPoint(); }

    void theSourceListStartsWithTheMainScreenAndShowsPhonesAfterIt()
    {
        const QVariantList screens = m_controller->sources();
        QVERIFY(!screens.isEmpty());
        QCOMPARE(screens.first().toMap().value(u"kind"_s).toString(), u"screen"_s);
        QCOMPARE(m_controller->selectedSource(), mainScreen());
        QVERIFY(!m_controller->phoneSelected());
        QCOMPARE(m_controller->phoneHint(), u"Connect an Android phone with USB debugging on."_s);
        QCOMPARE(m_controller->sourceLabel(), u"Desktop"_s);

        m_controller->previewSources({pixel(), lockedPhone()});
        const QVariantList all = m_controller->sources();
        QCOMPARE(all.size(), screens.size() + 2);
        const QVariantMap ready = all.at(screens.size()).toMap();
        QCOMPARE(ready.value(u"kind"_s).toString(), u"phone"_s);
        QCOMPARE(ready.value(u"title"_s).toString(), u"Android \u00b7 Pixel 8"_s);
        QVERIFY(ready.value(u"ready"_s).toBool());
        QVERIFY(ready.value(u"hint"_s).toString().isEmpty());
        const QVariantMap notReady = all.at(screens.size() + 1).toMap();
        QVERIFY(!notReady.value(u"ready"_s).toBool());
        QCOMPARE(notReady.value(u"hint"_s).toString(), u"Allow USB debugging on the phone"_s);
        QVERIFY(m_controller->phoneHint().isEmpty()); // phones are listed: no hint under the list

        // A phone that is not ready cannot be chosen; a ready one can, and the pill then says its model.
        m_controller->selectSource(u"phone:ABC999"_s);
        QCOMPARE(m_controller->selectedSource(), mainScreen());
        m_controller->selectSource(u"phone:R5CT123"_s);
        QCOMPARE(m_controller->selectedSource(), u"phone:R5CT123"_s);
        QVERIFY(m_controller->phoneSelected());
        QCOMPARE(m_controller->sourceLabel(), u"Pixel 8"_s);
        // An id that is not in the list changes nothing.
        m_controller->selectSource(u"phone:nobody"_s);
        QCOMPARE(m_controller->selectedSource(), u"phone:R5CT123"_s);

        // The phone is unplugged: selection stays on the missing phone (NEVER silently falls back to Desktop).
        m_controller->previewSources({});
        QCOMPARE(m_controller->selectedSource(), u"phone:R5CT123"_s);
        QVERIFY(m_controller->phoneSelected());
        QVERIFY(m_controller->selectedSourceMissing());
        QVERIFY(m_controller->selectedSourceProblem().contains(u"isn't connected"));

        // Recording must be blocked while the selected phone is missing.
        m_controller->toggle();
        QVERIFY(!m_controller->recording());
        QVERIFY(m_controller->notice().contains(u"isn't connected"));

        // Explicitly switching to Screen restores the desktop source.
        m_controller->switchToScreen();
        QCOMPARE(m_controller->selectedSource(), mainScreen());
        QVERIFY(!m_controller->phoneSelected());
        QVERIFY(!m_controller->selectedSourceMissing());
        QCOMPARE(m_controller->sourceLabel(), u"Desktop"_s);
    }

    void theChosenSourceIsLockedAndFrozenWhileRecording()
    {
        m_controller->previewSources({pixel()});
        m_controller->selectSource(u"phone:R5CT123"_s);
        m_controller->preview(true, 5, 0, false);
        QVERIFY(m_controller->phoneSelected());
        m_controller->selectSource(mainScreen()); // locked: ignored
        QVERIFY(m_controller->phoneSelected());
        // The phone going away does not change what this recording shows ...
        m_controller->previewSources({});
        QVERIFY(m_controller->phoneSelected());
        QCOMPARE(m_controller->sourceLabel(), u"Pixel 8"_s);
        // ... and once it is over the missing phone stays selected (blocked) until reconnected or explicitly switched.
        m_controller->preview(false, 0, 0, false);
        QVERIFY(m_controller->phoneSelected());
        QVERIFY(m_controller->selectedSourceMissing());
        QCOMPARE(m_controller->selectedSource(), u"phone:R5CT123"_s);
        m_controller->switchToScreen();
        QVERIFY(!m_controller->phoneSelected());
        QCOMPARE(m_controller->selectedSource(), mainScreen());
    }

    void thePanelOffersPhonesAndAPhoneHasNoComputerSound()
    {
        m_controller->previewSources({pixel(), lockedPhone()});
        QQuickWindow *panel = m_controller->panelWindow();
        for (const bool dark : {false, true}) {
            m_platform->forceDark(dark);
            const QImage image = render(panel);
            QVERIFY(!image.isNull());
        }
        QQuickItem *mic = findItem(panel->contentItem(), u"micSwitch"_s);
        QQuickItem *system = findItem(panel->contentItem(), u"systemSwitch"_s);
        QQuickItem *row = findItem(panel->contentItem(), u"source:phone:R5CT123"_s);
        QQuickItem *dimmed = findItem(panel->contentItem(), u"source:phone:ABC999"_s);
        QQuickItem *hint = findItem(panel->contentItem(), u"phoneHint"_s);
        QQuickItem *soundNote = findItem(panel->contentItem(), u"phoneSoundNote"_s);
        QVERIFY(mic && system && row && dimmed && hint && soundNote);
        QVERIFY(!hint->isVisible());       // phones are shown, so there is nothing to explain
        QVERIFY(!soundNote->isVisible());
        QVERIFY(!system->property("locked").toBool());
        QVERIFY(dimmed->opacity() < 1.0);  // not ready: dimmed

        // A click on the phone chooses it. The Computer sound switch is then off and cannot be switched on;
        // the Microphone switch still works (it records the voice on this computer).
        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(row));
        QVERIFY(m_controller->phoneSelected());
        render(panel);
        QVERIFY(system->property("locked").toBool());
        QVERIFY(!system->property("checked").toBool());
        QVERIFY(!mic->property("locked").toBool());
        QVERIFY(soundNote->isVisible());
        const bool soundWas = m_controller->captureSystemAudio();
        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(system));
        QCOMPARE(m_controller->captureSystemAudio(), soundWas);
        // The phone that is not ready cannot be clicked into.
        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(dimmed));
        QCOMPARE(m_controller->selectedSource(), u"phone:R5CT123"_s);

        // Back to the screen: the switch is the setting again.
        QQuickItem *screenRow = findItem(panel->contentItem(), u"source:"_s + mainScreen());
        QVERIFY(screenRow);
        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(screenRow));
        render(panel);
        QVERIFY(!m_controller->phoneSelected());
        QVERIFY(!system->property("locked").toBool());
        QCOMPARE(system->property("checked").toBool(), m_controller->captureSystemAudio());

        // Recording locks the list: a click on the phone does nothing.
        m_controller->preview(true, 0, 0, false);
        m_controller->pillWindow()->hide();
        render(panel);
        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(row));
        QVERIFY(!m_controller->phoneSelected());
        QQuickItem *refresh = findItem(panel->contentItem(), u"refreshSources"_s);
        QVERIFY(refresh && refresh->opacity() < 1.0);
    }

    void thePanelNeverChangesSizeWhenAPhoneIsChosenAndTheRecordingStarts()
    {
        const QStringList names = {u"content"_s, u"modeBox"_s, u"sourcePicker"_s, u"projectPicker"_s, u"recordKey"_s,
                                   u"flagTip"_s, u"footer"_s};
        m_controller->previewSources({pixel(), lockedPhone()});
        m_controller->selectSource(u"phone:R5CT123"_s);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        const Layout reference = snapshot(panel, names);
        for (const bool recording : {true, false, true}) {
            m_controller->preview(recording, recording ? 90 : 0, 0, false);
            if (recording)
                m_controller->pillWindow()->hide();
            render(panel);
            const Layout now = snapshot(panel, names);
            for (auto it = reference.cbegin(); it != reference.cend(); ++it)
                QVERIFY2(now[it.key()] == it.value(), qPrintable(it.key() + u" changed with the phone chosen, recording=%1"_s.arg(recording)));
        }
    }

    void aSaveFolderIsRememberedAsAProjectAndTheDefaultComesBack()
    {
        QSignalSpy changed(m_controller.get(), &Controller::saveFolderChanged);
        const QString folder = m_work->filePath(u"Projects/shop"_s);
        QVERIFY(QDir().mkpath(folder));
        m_controller->setSaveFolder(folder);
        QCOMPARE(changed.count(), 1);
        QCOMPARE(m_controller->saveFolder(), folder);
        QCOMPARE(Prefs::instance()->recentProjects().value(0), QDir::cleanPath(folder));
        m_controller->setSaveFolder(folder); // the same again: nothing changed
        QCOMPARE(changed.count(), 1);

        const QString other = m_work->filePath(u"Projects/blog"_s);
        QVERIFY(QDir().mkpath(other));
        m_controller->useSaveFolder(QUrl::fromLocalFile(other)); // what the folder dialog hands over
        QCOMPARE(m_controller->saveFolder(), other);
        QCOMPARE(Prefs::instance()->recentProjects().mid(0, 2), (QStringList{QDir::cleanPath(other), QDir::cleanPath(folder)}));
        m_controller->useSaveFolder(QUrl(u"https://example.com/not-a-folder"_s)); // not a local folder: ignored
        QCOMPARE(m_controller->saveFolder(), other);

        m_controller->setSaveFolder({}); // "Use Default Folder"
        QCOMPARE(m_controller->saveFolder(), brief::defaultSaveFolder());
        QCOMPARE(changed.count(), 3);
    }

    void theProjectRowShowsTheFolderAndItsMenuChoosesRecentProjectsAndTheDefault()
    {
        const QString shop = m_work->filePath(u"Projects/shop"_s);
        const QString blog = m_work->filePath(u"Projects/blog"_s);
        QVERIFY(QDir().mkpath(shop) && QDir().mkpath(blog));
        m_controller->setSaveFolder(shop);
        m_controller->setSaveFolder(blog);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        QQuickItem *name = findItem(panel->contentItem(), u"projectName"_s);
        QQuickItem *field = findItem(panel->contentItem(), u"projectField"_s);
        QQuickItem *menu = findItem(panel->contentItem(), u"projectMenu"_s);
        QVERIFY(name && field && menu);
        QCOMPARE(name->property("text").toString(), u"blog"_s);
        QVERIFY(!menu->isVisible());

        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(field));
        render(panel);
        QVERIFY(menu->isVisible());
        QQuickItem *recentShop = findItem(panel->contentItem(), u"recent:"_s + QDir::cleanPath(shop));
        QQuickItem *chooseFolder = findItem(panel->contentItem(), u"chooseFolder"_s);
        QQuickItem *defaultFolder = findItem(panel->contentItem(), u"defaultFolder"_s);
        QVERIFY(recentShop && chooseFolder && defaultFolder);
        QVERIFY(recentShop->isVisible() && chooseFolder->isVisible() && defaultFolder->isVisible());

        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(recentShop));
        render(panel);
        QCOMPARE(m_controller->saveFolder(), shop);
        QCOMPARE(name->property("text").toString(), u"shop"_s);
        QVERIFY(!menu->isVisible());

        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(field));
        render(panel);
        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(defaultFolder));
        render(panel);
        QCOMPARE(m_controller->saveFolder(), brief::defaultSaveFolder());
        QCOMPARE(name->property("text").toString(), u"ReelBrief"_s);
        QVERIFY(!menu->isVisible());

        // Locked while recording: the field does not open its menu.
        m_controller->preview(true, 1, 0, false);
        m_controller->pillWindow()->hide();
        render(panel);
        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(field));
        render(panel);
        QVERIFY(!menu->isVisible());
    }

    void theLatestBriefAndTheLatestVideoShowInThePanel()
    {
        useFakeCli(0, /*hold*/ false);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        QQuickItem *card = findItem(panel->contentItem(), u"latestCard"_s);
        QVERIFY(card);
        QVERIFY(!card->isVisible());
        QCOMPARE(m_controller->latestKind(), QString());
        QVERIFY(m_controller->lastSession().isEmpty());

        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        QCOMPARE(m_controller->lastSession(), m_controller->saveFolder() + u"/feedback/fake"_s);
        QCOMPARE(m_controller->latestKind(), u"brief"_s);
        QCOMPARE(m_controller->latestName(), u"ReelBrief"_s); // the project folder's name
        render(panel);
        QVERIFY(card->isVisible());
        QCOMPARE(findItem(panel->contentItem(), u"latestTitle"_s)->property("text").toString(), u"Latest brief"_s);
        QCOMPARE(findItem(panel->contentItem(), u"latestName"_s)->property("text").toString(), u"ReelBrief"_s);
        for (const QString &button : {u"openNotes"_s, u"checkNotes"_s, u"showInFolder"_s}) {
            QQuickItem *item = findItem(panel->contentItem(), button);
            QVERIFY(item && item->isVisible());
            QVERIFY2(item->width() > 40 && item->x() + item->width() <= card->width(), qPrintable(button));
        }

        // A Video-only recording is the latest thing now; the brief's session stays what lastSession says.
        m_controller->setMode(2);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(m_controller->latestKind() == u"video", 5000);
        QVERIFY(QRegularExpression(uR"(^ReelBrief_\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.mp4$)"_s).match(m_controller->latestName()).hasMatch());
        QCOMPARE(m_controller->lastSession(), m_controller->saveFolder() + u"/feedback/fake"_s);
        render(panel);
        QCOMPARE(findItem(panel->contentItem(), u"latestTitle"_s)->property("text").toString(), u"Latest video"_s);
        QVERIFY(!findItem(panel->contentItem(), u"openNotes"_s)->isVisible());
        QVERIFY(!findItem(panel->contentItem(), u"checkNotes"_s)->isVisible());
        QVERIFY(findItem(panel->contentItem(), u"showInFolder"_s)->isVisible());
    }

    void aReviewedBriefIsTheLatestBriefWithItsOwnPrompt()
    {
        useFakeCli(0, /*hold*/ false);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        QSignalSpy sessions(m_controller.get(), &Controller::lastSessionChanged);
        const QString session = m_work->filePath(u"Documents/ReelBrief/feedback/reviewed"_s);
        QVERIFY(QDir().mkpath(session));
        QFile report(session + u"/FEEDBACK.md"_s);
        QVERIFY(report.open(QIODevice::WriteOnly));
        report.write("# reviewed\n");
        report.close();
        m_controller->briefReviewed(report.fileName(), u"Prompt after the review."_s);
        QCOMPARE(m_controller->lastRecording(), report.fileName());
        QCOMPARE(m_controller->lastSession(), session);
        QCOMPARE(sessions.count(), 1);
        m_controller->copyPrompt();
        QCOMPARE(QGuiApplication::clipboard()->text(), u"Prompt after the review."_s);
        // It survives a restart like any brief.
        QGuiApplication::clipboard()->setText(u"something else"_s);
        Controller restarted(m_platform.get());
        QCOMPARE(restarted.lastSession(), session);
        restarted.copyPrompt();
        QCOMPARE(QGuiApplication::clipboard()->text(), u"Prompt after the review."_s);
    }

    void flagsBelongToTheNotesAndVideoModeHasNone()
    {
        m_controller->setMode(2);
        QVERIFY(!m_controller->flagsAvailable());
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        QVERIFY(!m_controller->flagsAvailable());
        m_controller->flag();
        m_controller->flagClick();
        QCOMPARE(m_controller->flags(), 0);
        QCOMPARE(m_controller->handleCommand(u"flag"_s), u"error: flags are not used in Video mode"_s);
        m_controller->toggle();
        m_controller->setMode(0);
        QVERIFY(m_controller->flagsAvailable());
        m_controller->toggle();
        m_controller->flagClick();
        QCOMPARE(m_controller->flags(), 1);
        m_controller->toggle();
    }

    // --- what a phone and the settings do to a brief ------------------------------------------------

    static void writeFile(const QString &path, const QByteArray &bytes)
    {
        QVERIFY(QDir().mkpath(QFileInfo(path).absolutePath()));
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write(bytes);
    }
    QStringList cliArgs() const
    {
        QFile file(cliFile(u"args.txt"_s));
        return file.open(QIODevice::ReadOnly) ? QString::fromUtf8(file.readAll()).split(u'\n', Qt::SkipEmptyParts) : QStringList();
    }
    // What a stopped recording looks like to the controller; the fake recorder is the one it listens to.
    void endTheRecordingWith(const RecordingResult &result)
    {
        Recorder *recorder = m_controller->findChild<Recorder *>();
        QVERIFY(recorder);
        emit recorder->finished(result);
    }
    RecordingResult aPhoneRecording() const
    {
        RecordingResult r;
        r.ok = true;
        r.filePath = fakeRecording();
        r.audioPath = m_work->filePath(u"phone/mic.wav"_s);
        r.logPath = m_work->filePath(u"phone/logcat.txt"_s);
        r.logFormat = u"android"_s;
        r.sourceLabel = u"Android Pixel 8"_s; // ASCII: the fake CLI reads its arguments as the ANSI code page on Windows
        r.videoWidth = 1080;
        r.videoHeight = 2400;
        return r;
    }

    void aPhoneRecordingGoesToTheCliWithItsMicrophoneAndLogAndTheyGoWhenTheBriefIsMade()
    {
        useFakeCli(0, /*hold*/ false);
        Prefs::instance()->setSpeechLanguage(u"de-DE"_s);
        Prefs::instance()->setSensitivity(u"high"_s);
        Prefs::instance()->setSaveSubtitles(false);
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        makeFakeRecording();
        RecordingResult result = aPhoneRecording();
        writeFile(result.audioPath, "RIFF");
        writeFile(result.logPath, "01-01 log");
        result.error = u"The phone was disconnected. The recording up to that moment was kept."_s;
        // The phone was unplugged: the recorder ends by itself, with a recording that is good.
        endTheRecordingWith(result);
        QVERIFY(!m_controller->recording());
        QVERIFY(m_controller->processing());
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);

        const QStringList args = cliArgs();
        const auto after = [&](const QString &option) { return args.value(int(args.indexOf(option)) + 1); };
        QCOMPARE(after(u"--audio"_s), result.audioPath);
        QCOMPARE(after(u"--logs"_s), result.logPath);
        QCOMPARE(after(u"--log-format"_s), u"android"_s);
        QCOMPARE(after(u"--source-label"_s), u"Android Pixel 8"_s);
        QCOMPARE(after(u"--language"_s), u"de-DE"_s);
        QCOMPARE(after(u"--sensitivity"_s), u"high"_s);
        QVERIFY(args.contains(u"--no-subtitles"));
        QVERIFY(!args.contains(u"--keep-video"));
        // The brief was made: the recording, its flags, the microphone and the log are gone ...
        QVERIFY(!QFileInfo::exists(fakeRecording()));
        QVERIFY(!QFileInfo::exists(result.audioPath));
        QVERIFY(!QFileInfo::exists(result.logPath));
        QCOMPARE(m_controller->latestKind(), u"brief"_s);
        // ... and the word the recorder had about the recording is still there.
        QCOMPARE(m_controller->notice(), result.error);
        QCOMPARE(m_controller->handleCommand(u"status"_s), u"ok idle"_s);
    }

    void aDesktopBriefNamesTheDesktopAsItsSource()
    {
        useFakeCli(0, /*hold*/ false);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing(), 10000);
        const QStringList args = cliArgs();
        QCOMPARE(args.value(int(args.indexOf(u"--source-label"_s)) + 1), u"Desktop"_s);
        QCOMPARE(args.value(int(args.indexOf(u"--sensitivity"_s)) + 1), u"medium"_s);
        QVERIFY(!args.contains(u"--audio") && !args.contains(u"--logs") && !args.contains(u"--language"));
        QVERIFY(!args.contains(u"--no-subtitles"));
    }

    void aBriefThatFailsKeepsAPhonesMicrophoneAndLogAndNamesThem()
    {
        useFakeCli(1, /*hold*/ false);
        m_controller->toggle();
        makeFakeRecording();
        const RecordingResult result = aPhoneRecording();
        writeFile(result.audioPath, "RIFF");
        writeFile(result.logPath, "01-01 log");
        endTheRecordingWith(result);
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing() && m_controller->handleCommand(u"status"_s) == u"ok idle", 10000);
        QVERIFY(QFileInfo::exists(fakeRecording()));
        QVERIFY(QFileInfo::exists(result.audioPath));
        QVERIFY(QFileInfo::exists(result.logPath));
        const QString notice = m_controller->notice();
        QVERIFY2(notice.contains(QDir::toNativeSeparators(fakeRecording())), qPrintable(notice));
        QVERIFY2(notice.contains(QDir::toNativeSeparators(result.audioPath)), qPrintable(notice));
        QVERIFY2(notice.contains(QDir::toNativeSeparators(result.logPath)), qPrintable(notice));
    }

    // Brief + Video with a phone: the CLI keeps a combined .mov (new bytes), which is still accepted.
    void aKeptVideoThatCombinesThePhonesMicrophoneIsAcceptedAndEverythingGoes()
    {
        useFakeCli(0, /*hold*/ false);
        QFile mode(cliFile(u"mode"_s));
        QVERIFY(mode.open(QIODevice::WriteOnly));
        mode.write("keptshort"); // the kept video has the recording's length but other bytes
        mode.close();
        m_controller->setMode(1);
        m_controller->toggle();
        makeFakeRecording();
        const RecordingResult result = aPhoneRecording();
        writeFile(result.audioPath, "RIFF");
        writeFile(result.logPath, "01-01 log");
        endTheRecordingWith(result);
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing() && m_controller->handleCommand(u"status"_s) == u"ok idle", 10000);
        QVERIFY(cliArgs().contains(u"--keep-video"));
        QVERIFY(!QFileInfo::exists(fakeRecording()));
        QVERIFY(!QFileInfo::exists(result.audioPath));
        QVERIFY(!QFileInfo::exists(result.logPath));
        QCOMPARE(m_controller->latestKind(), u"brief"_s);
    }

    // The same without a separate audio file: a kept video with other bytes is not the recording's copy.
    void aKeptVideoWithOtherBytesIsNotAcceptedForADesktopRecording()
    {
        useFakeCli(0, /*hold*/ false);
        QFile mode(cliFile(u"mode"_s));
        QVERIFY(mode.open(QIODevice::WriteOnly));
        mode.write("keptshort");
        mode.close();
        m_controller->setMode(1);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing() && m_controller->handleCommand(u"status"_s) == u"ok idle", 10000);
        QVERIFY(QFileInfo::exists(fakeRecording()));
    }

    // Video mode with a phone: ffmpeg puts the microphone into the video. Here the "video" is not a video, so ffmpeg
    // fails (or is missing): the video goes into the videos folder as it is and the microphone recording stays beside
    // it, named in the notice.
    void aPhoneVideoWhoseMicrophoneCannotBeAddedKeepsItBesideTheVideo()
    {
        m_controller->setMode(2);
        m_controller->toggle();
        makeFakeRecording();
        const RecordingResult result = aPhoneRecording();
        writeFile(result.audioPath, "RIFF");
        writeFile(result.logPath, "01-01 log");
        endTheRecordingWith(result);
        QTRY_VERIFY_WITH_TIMEOUT(m_controller->handleCommand(u"status"_s) == u"ok idle", 20000);
        const QString video = m_controller->lastRecording();
        QCOMPARE(QFileInfo(video).absolutePath(), m_controller->videosFolder());
        QVERIFY(QFileInfo::exists(video));
        QVERIFY(!QFileInfo::exists(fakeRecording()));
        const QString beside = QFileInfo(video).absolutePath() + u"/"_s + QFileInfo(video).completeBaseName() + u"-microphone.wav"_s;
        QVERIFY2(QFileInfo::exists(beside), qPrintable(beside));
        QVERIFY(!QFileInfo::exists(result.audioPath)); // moved, not copied
        QVERIFY(!QFileInfo::exists(result.logPath));   // a saved video does not need the log
        QVERIFY2(m_controller->notice().contains(u"kept beside it as"), qPrintable(m_controller->notice()));
        QCOMPARE(m_controller->latestKind(), u"video"_s);
    }

    // --- the microphone ------------------------------------------------------------------------------

    // The panel and the tests look at Windows' answer (REELBRIEF_FAKE_MICROPHONE, see MicrophoneGate) and at what was
    // asked of Windows: the gate counts the requests of each rung and the times Settings was opened.
    static MicrophoneGate *gate() { return MicrophoneGate::instance(); }
    static QQuickItem *itemOf(QQuickWindow *window, const char *name)
    {
        QQuickItem *item = findItem(window->contentItem(), QString::fromLatin1(name));
        if (!item)
            qFatal("no item named %s", name);
        return item;
    }
    // A click on the item, after the layout has settled.
    static void clickOn(QQuickWindow *window, const char *name)
    {
        render(window);
        QQuickItem *item = itemOf(window, name);
        if (!item->isVisible())
            qFatal("%s is not visible", name);
        QTest::mouseClick(window, Qt::LeftButton, {}, centerOf(item));
    }

    // Windows' answer decides the state the panel, the chip and Record go by.
    void theStateFollowsWhatWindowsSays_data()
    {
        using setupcheck::MicAccess;
        QTest::addColumn<QByteArray>("fake");
        QTest::addColumn<QString>("state");
        QTest::addColumn<int>("access");
        QTest::addColumn<bool>("fixable");
        QTest::newRow("allowed") << QByteArray() << u"allowed"_s << int(MicAccess::Allowed) << false;
        QTest::newRow("not asked yet") << QByteArray("prompt") << u"prompt"_s << int(MicAccess::PromptRequired) << false;
        QTest::newRow("off for ReelBrief: user") << QByteArray("user") << u"denied"_s << int(MicAccess::BlockedForApp) << true;
        QTest::newRow("off for ReelBrief: app") << QByteArray("app") << u"denied"_s << int(MicAccess::BlockedForApp) << true;
        QTest::newRow("off for all apps: system") << QByteArray("system") << u"denied"_s << int(MicAccess::BlockedForAll) << true;
        QTest::newRow("off for all apps: all") << QByteArray("all") << u"denied"_s << int(MicAccess::BlockedForAll) << true;
        QTest::newRow("no microphone") << QByteArray("none") << u"nodevice"_s << int(MicAccess::NoDevice) << false;
    }

    void theStateFollowsWhatWindowsSays()
    {
        QFETCH(QByteArray, fake);
        QFETCH(QString, state);
        QFETCH(int, access);
        QFETCH(bool, fixable);
        qputenv("REELBRIEF_FAKE_MICROPHONE", fake);
        m_controller->refreshMicrophone();
        QCOMPARE(m_controller->microphoneState(), state);
        QCOMPARE(m_controller->microphoneWarning(), setupcheck::microphoneProblem(setupcheck::MicAccess(access)));
        QCOMPARE(m_controller->microphoneWarning().isEmpty(), state == u"allowed");
        QCOMPARE(m_controller->microphoneWarningFixable(), fixable);
    }

    // The Microphone chip: orange when Windows does not allow the microphone, and then a click FIXES it (asks Windows, or
    // opens Settings) instead of turning the microphone off. Only an allowed microphone is turned off by the chip.
    void theOrangeChipFixesAndNeverTurnsTheMicrophoneOff_data()
    {
        QTest::addColumn<QByteArray>("fake");
        QTest::addColumn<bool>("orange");
        QTest::addColumn<bool>("micStaysOn");
        QTest::addColumn<QString>("finalState");
        QTest::addColumn<int>("firstRequests");
        QTest::addColumn<int>("secondRequests");
        QTest::addColumn<int>("settingsOpened");
        const auto row = [](const char *name, const char *fake, bool orange, bool on, const char *state, int first, int second,
                            int settings) {
            QTest::newRow(name) << QByteArray(fake) << orange << on << QString::fromLatin1(state) << first << second << settings;
        };
        row("allowed: the chip turns the microphone off", "", false, false, "allowed", 0, 0, 0);
        row("not asked: a person says yes", "prompt:allow", true, true, "allowed", 1, 0, 0);
        row("not asked: the second request is answered", "prompt:allow2", true, true, "allowed", 1, 1, 0);
        row("not asked: nothing can ask, so Settings", "prompt", true, true, "prompt", 1, 1, 1);
        row("off in Settings: opens Settings", "user", true, true, "denied", 0, 0, 1);
        row("off for all apps: opens Settings", "system", true, true, "denied", 0, 0, 1);
        row("no microphone: only says so", "none", true, true, "nodevice", 0, 0, 0);
    }

    void theOrangeChipFixesAndNeverTurnsTheMicrophoneOff()
    {
        QFETCH(QByteArray, fake);
        QFETCH(bool, orange);
        QFETCH(bool, micStaysOn);
        QFETCH(QString, finalState);
        QFETCH(int, firstRequests);
        QFETCH(int, secondRequests);
        QFETCH(int, settingsOpened);
        qputenv("REELBRIEF_FAKE_MICROPHONE", fake);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel); // showing the panel reads Windows' answer
        QCOMPARE(itemOf(panel, "micSwitch")->property("warning").toBool(), orange);
        clickOn(panel, "micSwitch");
        QTRY_COMPARE(m_controller->microphoneState(), finalState); // (a question in flight is "asking" until it ends)
        QCOMPARE(m_controller->captureMic(), micStaysOn);
        QCOMPARE(gate()->requestsMade(1), firstRequests);
        QCOMPARE(gate()->requestsMade(2), secondRequests);
        QCOMPARE(gate()->settingsOpened(), settingsOpened);
        if (finalState == u"allowed" && micStaysOn)
            QCOMPARE(m_controller->notice(), u"Microphone is ready."_s);
        if (finalState == u"nodevice")
            QCOMPARE(m_controller->notice(), u"No microphone was found."_s);
        render(panel);
        QCOMPARE(itemOf(panel, "micSwitch")->property("warning").toBool(), micStaysOn && finalState != u"allowed");
        QVERIFY(!m_controller->locked()); // a chip never records
    }

    // Off to on is one click: it turns the microphone on and then does what the orange chip does.
    void aChipThatIsOffTurnsOnAndFixesInOneClick()
    {
        qputenv("REELBRIEF_FAKE_MICROPHONE", "user");
        m_controller->setCaptureMic(false);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        QVERIFY(!itemOf(panel, "micSwitch")->property("warning").toBool()); // off: nothing is checked, nothing warned
        QVERIFY(!itemOf(panel, "micWarning")->isVisible());
        clickOn(panel, "micSwitch");
        QVERIFY(m_controller->captureMic());
        QCOMPARE(gate()->settingsOpened(), 1);
        render(panel);
        QVERIFY(itemOf(panel, "micSwitch")->property("warning").toBool());
        QVERIFY(itemOf(panel, "micWarning")->isVisible());
    }

    // Record in the panel with the microphone on.
    void recordInThePanelFollowsTheMicrophone_data()
    {
        using setupcheck::MicAccess;
        QTest::addColumn<QByteArray>("fake");
        QTest::addColumn<bool>("recording");
        QTest::addColumn<QString>("state");
        QTest::addColumn<int>("settingsOpened");
        QTest::addColumn<int>("access");
        const auto row = [](const char *name, const char *fake, bool recording, const char *state, int settings, MicAccess access) {
            QTest::newRow(name) << QByteArray(fake) << recording << QString::fromLatin1(state) << settings << int(access);
        };
        row("allowed: starts", "", true, "allowed", 0, MicAccess::Allowed);
        row("not asked: a person says yes, then it starts", "prompt:allow", true, "allowed", 0, MicAccess::Allowed);
        row("not asked: the second request is answered, then it starts", "prompt:allow2", true, "allowed", 0, MicAccess::Allowed);
        row("not asked: a person says no", "prompt:deny", false, "denied", 0, MicAccess::BlockedForApp);
        row("not asked: nothing can ask, so Settings", "prompt", false, "prompt", 1, MicAccess::PromptRequired);
        row("off in Settings", "user", false, "denied", 0, MicAccess::BlockedForApp);
        row("off for all apps", "system", false, "denied", 0, MicAccess::BlockedForAll);
        row("no microphone", "none", false, "nodevice", 0, MicAccess::NoDevice);
    }

    void recordInThePanelFollowsTheMicrophone()
    {
        QFETCH(QByteArray, fake);
        QFETCH(bool, recording);
        QFETCH(QString, state);
        QFETCH(int, settingsOpened);
        QFETCH(int, access);
        qputenv("REELBRIEF_FAKE_MICROPHONE", fake);
        m_controller->setMode(2);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        clickOn(panel, "recordKey");
        if (recording) {
            QTRY_VERIFY(m_controller->recording());
            QCOMPARE(m_controller->microphoneState(), state);
            QVERIFY(m_controller->notice().isEmpty());
            QVERIFY(m_controller->captureMic());
            m_controller->toggle();
            return;
        }
        // Not started: the panel says why and offers the way out. (The ladder, when it ran, is over once the state is
        // no longer "asking".)
        QTRY_COMPARE(m_controller->microphoneState(), state);
        QTRY_COMPARE(gate()->settingsOpened(), settingsOpened);
        QVERIFY(!m_controller->locked());
        QVERIFY(m_controller->panelShowing());
        QCOMPARE(m_controller->notice(), setupcheck::microphoneProblem(setupcheck::MicAccess(access)));
        QVERIFY(m_controller->noticeInWarning());
        QVERIFY(m_controller->noticeAction().isEmpty());
        render(panel);
        QVERIFY(itemOf(panel, "micWarning")->isVisible());
        QVERIFY(!itemOf(panel, "noticeButton")->isVisible());
        QVERIFY(itemOf(panel, "micRecordWithout")->isVisible());
        QCOMPARE(itemOf(panel, "micAllow")->isVisible(), state == u"prompt");
        QCOMPARE(itemOf(panel, "micWarningAction")->isVisible(), state == u"denied");
        QVERIFY(!itemOf(panel, "micCancel")->isVisible());
        // The sentence is said once: the note beside the mode cards shows the mode again.
        QVERIFY(itemOf(panel, "modeNote")->property("text").toString() != m_controller->notice());

        // The way out: Record without microphone switches it off and records.
        clickOn(panel, "micRecordWithout");
        QTRY_VERIFY(m_controller->recording());
        QVERIFY(!m_controller->captureMic());
        QVERIFY(m_controller->notice().isEmpty());
        m_controller->toggle();
    }

    // The shortcut, the control socket and the tray have no window to show Windows' question in, and a message has no
    // button: they never ask. They do not start either, and the panel comes up with the sentence and its buttons.
    void theShortcutAndTheSocketNeverAskWindows_data()
    {
        using setupcheck::MicAccess;
        QTest::addColumn<QByteArray>("fake");
        QTest::addColumn<int>("access");
        QTest::newRow("not asked") << QByteArray("prompt") << int(MicAccess::PromptRequired);
        QTest::newRow("off in Settings") << QByteArray("user") << int(MicAccess::BlockedForApp);
        QTest::newRow("off for all apps") << QByteArray("system") << int(MicAccess::BlockedForAll);
        QTest::newRow("no microphone") << QByteArray("none") << int(MicAccess::NoDevice);
    }

    void theShortcutAndTheSocketNeverAskWindows()
    {
        QFETCH(QByteArray, fake);
        QFETCH(int, access);
        qputenv("REELBRIEF_FAKE_MICROPHONE", fake);
        const auto mic = setupcheck::MicAccess(access);
        QString sentence = setupcheck::microphoneProblem(mic);
        if (mic == setupcheck::MicAccess::PromptRequired)
            sentence += u" Open ReelBrief and press Allow microphone."_s;
        m_controller->hidePanel();
        QVERIFY(!m_controller->panelShowing());
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"error: "_s + sentence);
        QVERIFY(!m_controller->locked());
        QVERIFY(m_controller->panelShowing()); // a tray message has no button to fix it
        QCOMPARE(m_controller->notice(), sentence);
        QVERIFY(m_controller->noticeInWarning());
        m_controller->hidePanel();
        m_controller->toggle(); // the shortcut
        QVERIFY(!m_controller->locked());
        QVERIFY(m_controller->panelShowing());
        QCOMPARE(gate()->requestsMade(1), 0);
        QCOMPARE(gate()->requestsMade(2), 0);
        QCOMPARE(gate()->settingsOpened(), 0);
        QVERIFY(!gate()->asking());
    }

    // A question that is open (nobody has answered, or Windows drew nothing) is escapable, is not asked twice, and
    // blocks Record meanwhile.
    void waitingForWindowsIsEscapable()
    {
        qputenv("REELBRIEF_FAKE_MICROPHONE", "prompt:hang");
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        clickOn(panel, "micSwitch");
        QCOMPARE(m_controller->microphoneState(), u"asking"_s);
        QCOMPARE(gate()->requestsMade(1), 1);
        render(panel);
        QVERIFY(itemOf(panel, "micSwitch")->property("warning").toBool());
        QVERIFY(itemOf(panel, "recordKey")->property("waiting").toBool());
        QVERIFY(itemOf(panel, "micCancel")->isVisible());
        QVERIFY(!itemOf(panel, "micRecordWithout")->isVisible());
        QVERIFY(!itemOf(panel, "micAllow")->isVisible());

        clickOn(panel, "micSwitch"); // ignored: neither asks again nor turns the microphone off
        QVERIFY(m_controller->captureMic());
        QCOMPARE(gate()->requestsMade(1), 1);
        clickOn(panel, "recordKey");
        QVERIFY(!m_controller->locked());
        QCOMPARE(gate()->requestsMade(1), 1);
        // The shortcut meanwhile says what is going on, and asks nothing.
        QCOMPARE(m_controller->handleCommand(u"toggle"_s),
                 u"error: Windows is asking whether ReelBrief may use the microphone. Answer it first."_s);
        QCOMPARE(gate()->requestsMade(1), 1);

        clickOn(panel, "micCancel");
        QCOMPARE(m_controller->microphoneState(), u"prompt"_s);
        QVERIFY(!gate()->asking());
        render(panel);
        QVERIFY(!itemOf(panel, "recordKey")->property("waiting").toBool());
        QVERIFY(itemOf(panel, "micAllow")->isVisible());
        // Record asks again; giving up on a Record that asked starts nothing.
        clickOn(panel, "recordKey");
        QCOMPARE(m_controller->microphoneState(), u"asking"_s);
        QCOMPARE(gate()->requestsMade(1), 2);
        m_controller->cancelMicrophoneRequest();
        QVERIFY(!m_controller->locked());
        QVERIFY(!gate()->asking());
    }

    // Settings was opened and the switch gets turned on: the warning goes, "Microphone is ready." is said, and nothing
    // starts by itself (the user is probably still in Settings).
    void microphoneIsReadyWhenWindowsAllowsItLater()
    {
        qputenv("REELBRIEF_FAKE_MICROPHONE", "user");
        m_controller->setMode(2);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        clickOn(panel, "recordKey"); // blocked: the panel says so
        QVERIFY(m_controller->noticeInWarning());
        clickOn(panel, "micWarningAction"); // Open Settings
        QCOMPARE(gate()->settingsOpened(), 1);
        QVERIFY(gate()->watching());
        qputenv("REELBRIEF_FAKE_MICROPHONE", ""); // the user turns ReelBrief on in Settings
        QTRY_COMPARE(m_controller->microphoneState(), u"allowed"_s);
        QCOMPARE(m_controller->notice(), u"Microphone is ready."_s);
        QVERIFY(!m_controller->noticeInWarning());
        QVERIFY(!m_controller->locked());
        QTRY_VERIFY(!gate()->watching());
        render(panel);
        QVERIFY(!itemOf(panel, "micWarning")->isVisible());
        QVERIFY(!itemOf(panel, "micSwitch")->property("warning").toBool());
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok recording"_s);
        QVERIFY(m_controller->notice().isEmpty());
        m_controller->toggle();
    }

    // Windows (or a policy) turns the microphone off in the middle of a recording: it goes on (the screen and the
    // computer's sound are still worth having), the panel and the result say when the voice stopped.
    void windowsTurningTheMicrophoneOffWhileRecordingIsKeptAndSaid()
    {
        qputenv("REELBRIEF_FAKE_MICROPHONE", "flip:300:user");
        m_controller->setMode(2);
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        QVERIFY(m_controller->microphoneLostNote().isEmpty());
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->microphoneLostNote().isEmpty(), 5000);
        QVERIFY(m_controller->recording());
        const QString note = m_controller->microphoneLostNote();
        QVERIFY2(QRegularExpression(uR"(^Windows turned the microphone off at \d\d:\d\d; the rest has no voice\.$)"_s).match(note).hasMatch(),
                 qPrintable(note));
        QCOMPARE(m_controller->notice(), note);
        QCOMPARE(m_controller->noticeAction(), u"microphone"_s);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        QCOMPARE(itemOf(panel, "lockNote")->property("text").toString(), note);

        makeFakeRecording();
        m_controller->toggle(); // Stop
        QVERIFY(!m_controller->locked());
        QVERIFY(m_controller->notice().contains(note));
        QCOMPARE(m_controller->noticeAction(), u"microphone"_s);

        // The next recording starts clean.
        qunsetenv("REELBRIEF_FAKE_MICROPHONE");
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        QVERIFY(m_controller->microphoneLostNote().isEmpty());
        m_controller->toggle();
    }

    void aMicrophoneThatIsUnpluggedWhileRecordingIsSaidDifferently()
    {
        qputenv("REELBRIEF_FAKE_MICROPHONE", "flip:200:none");
        m_controller->setMode(2);
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->microphoneLostNote().isEmpty(), 5000);
        QVERIFY(m_controller->microphoneLostNote().startsWith(u"The microphone was disconnected at "_s));
        m_controller->toggle();
    }

    void aRecordingWithoutTheMicrophoneIsNotToldAboutIt()
    {
        qputenv("REELBRIEF_FAKE_MICROPHONE", "flip:200:user");
        m_controller->setMode(2);
        m_controller->setCaptureMic(false);
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        QTest::qWait(900);
        QVERIFY(m_controller->microphoneLostNote().isEmpty());
        QVERIFY(m_controller->recording());
        m_controller->toggle();
        QVERIFY(m_controller->notice().isEmpty() || !m_controller->notice().contains(u"microphone off"_s));
    }

    // The Setup window's microphone row: not asked yet -> an Allow microphone button that asks; the answer shows there.
    void theSetupWindowAsksForTheMicrophone()
    {
        qputenv("REELBRIEF_FAKE_MICROPHONE", "prompt:allow");
        m_controller->showSetup();
        QQuickWindow *setup = windowTitled(u"Welcome to ReelBrief"_s);
        QVERIFY(setup);
        render(setup);
        QQuickItem *allow = itemOf(setup, "allowMicrophone");
        QTRY_VERIFY(allow->isVisible()); // reading the setting happens when the window shows
        QVERIFY(itemOf(setup, "microphoneAsk")->isVisible());
        QVERIFY(!itemOf(setup, "openMicrophoneSettings")->isVisible());
        QTest::mouseClick(setup, Qt::LeftButton, {}, centerOf(allow));
        QTRY_COMPARE(m_controller->microphoneState(), u"allowed"_s);
        QTRY_VERIFY(!allow->isVisible());
        QVERIFY(!itemOf(setup, "microphoneAsk")->isVisible());
        QCOMPARE(gate()->requestsMade(1), 1);
    }

    // Windows has the microphone off for this app: the control socket answers with the sentence; the panel says it once.
    void aBlockedMicrophoneStopsRecordAndIsSaidOnceInThePanel()
    {
        qputenv("REELBRIEF_FAKE_MICROPHONE", "app");
        const QString sentence = setupcheck::microphoneProblem(setupcheck::MicAccess::BlockedForApp);
        QVERIFY(!sentence.isEmpty());
        m_controller->setMode(2);
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel); // showing the panel reads the setting
        QCOMPARE(m_controller->microphoneWarning(), sentence);
        QVERIFY(m_controller->microphoneWarningFixable());
        QQuickItem *warning = itemOf(panel, "micWarning");
        QQuickItem *button = itemOf(panel, "noticeButton");
        QVERIFY(warning->isVisible() && itemOf(panel, "micWarningAction")->isVisible());
        QVERIFY(!button->isVisible());

        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"error: "_s + sentence);
        QVERIFY(!m_controller->locked() && !m_controller->recording());
        render(panel);
        QVERIFY(warning->isVisible()); // the one place that says it ...
        QVERIFY(!button->isVisible());
        QVERIFY(itemOf(panel, "modeNote")->property("text").toString() != sentence); // ... and not the note beside the cards

        // Without the microphone there is nothing to block; the notice is gone with the next try.
        m_controller->setCaptureMic(false);
        render(panel);
        QVERIFY(!warning->isVisible());
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok recording"_s);
        QVERIFY(m_controller->notice().isEmpty() && m_controller->noticeAction().isEmpty());
        m_controller->toggle();

        // Off for all apps, and no microphone at all (nothing to open in Settings for that one).
        m_controller->setCaptureMic(true);
        qputenv("REELBRIEF_FAKE_MICROPHONE", "all");
        QCOMPARE(m_controller->handleCommand(u"toggle"_s),
                 u"error: "_s + setupcheck::microphoneProblem(setupcheck::MicAccess::BlockedForAll));
        qputenv("REELBRIEF_FAKE_MICROPHONE", "none");
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"error: No microphone was found."_s);
        m_controller->refreshMicrophone();
        QVERIFY(!m_controller->microphoneWarningFixable());
        QVERIFY(!m_controller->microphoneWarning().isEmpty());

        // Allowed again: the warning goes and Record works.
        qunsetenv("REELBRIEF_FAKE_MICROPHONE");
        m_controller->refreshMicrophone();
        QVERIFY(m_controller->microphoneWarning().isEmpty());
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok recording"_s);
        QVERIFY(m_controller->notice().isEmpty());
        m_controller->toggle();
    }

    // The recorder can find out later that Windows says no (the first frame is captured before the microphone is opened).
    void aMicrophoneThatFailsWhileStartingOffersWindowsSettingsToo()
    {
        m_controller->setMode(2);
        Recorder *recorder = m_controller->findChild<Recorder *>();
        QVERIFY(recorder);
        m_controller->toggle();
        emit recorder->failed(u"ReelBrief can't use the microphone. Turn on microphone access in Windows Settings "
                              u"\u2192 Privacy & security \u2192 Microphone."_s);
        QVERIFY(!m_controller->locked());
        QVERIFY(m_controller->notice().contains(u"microphone access"));
        QCOMPARE(m_controller->noticeAction(), u"microphone"_s);

        m_controller->toggle();
        emit recorder->failed(u"The screen is not connected."_s);
        QCOMPARE(m_controller->notice(), u"The screen is not connected."_s);
        QVERIFY(m_controller->noticeAction().isEmpty());
    }

    // The recorder only knows that opening the microphone failed ("Recording couldn't open the microphone."). When
    // Windows says the microphone is not allowed, that is the reason the user is told, with the panel's buttons.
    void aMicrophoneThatCannotBeOpenedIsExplainedByWindowsAnswer()
    {
        m_controller->setMode(2);
        Recorder *recorder = m_controller->findChild<Recorder *>();
        QVERIFY(recorder);
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        qputenv("REELBRIEF_FAKE_MICROPHONE", "prompt"); // Windows' answer changed on the way (or was never "allowed")
        emit recorder->failed(u"Recording couldn't open the microphone."_s);
        QVERIFY(!m_controller->locked());
        QCOMPARE(m_controller->notice(), setupcheck::microphoneProblem(setupcheck::MicAccess::PromptRequired));
        QVERIFY(m_controller->noticeInWarning());
        QVERIFY(m_controller->panelShowing());
        QCOMPARE(m_controller->microphoneState(), u"prompt"_s);

        // Allowed after all: the recorder's own sentence stands.
        qunsetenv("REELBRIEF_FAKE_MICROPHONE");
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        emit recorder->failed(u"Recording couldn't open the microphone."_s);
        QCOMPARE(m_controller->notice(), u"Recording couldn't open the microphone."_s);
        QVERIFY(!m_controller->noticeInWarning());
    }

    // --- the panel as an ordinary window and the side windows beside it ------------------------------

    QQuickWindow *windowTitled(const QString &title) const
    {
        for (QQuickWindow *window : m_controller->findChildren<QQuickWindow *>())
            if (window->title() == title)
                return window;
        return nullptr;
    }

    // Settings, Setup, Check Your Notes and the Record prompt open directly left of the panel, top edges level (right of it
    // when the left has no room, over it when neither side has), one at a time, and follow the panel when it moves.
    void sideWindowsDockBesideTheNormalPanelOneAtATime()
    {
        m_platform->forcePanelFramed(true);
        const QRect screen = QGuiApplication::primaryScreen()->availableGeometry();
        if (screen.width() < 800)
            QSKIP("needs a screen of 800 pixels or more");
        constexpr int gap = 8;
        // Top edges level, unless the window is so tall that it would hang below the screen: then it is moved up.
        const auto levelWithPanel = [&](QQuickWindow *window, QQuickWindow *panelWindow) {
            const int tallest = screen.bottom() + 1 - window->frameGeometry().height();
            return window->frameGeometry().top() == qMax(screen.top(), qMin(panelWindow->frameGeometry().top(), tallest));
        };

        // Record asks first: the prompt opens with the panel away, so the panel comes first, in the bottom-right
        // corner (as far down as it fits), and the prompt sits directly left of it, top edges level.
        Prefs::instance()->setAskBeforeRecording(true);
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok asking"_s);
        QQuickWindow *panel = m_controller->panelWindow();
        QQuickWindow *prompt = nullptr;
        for (QQuickWindow *window : m_controller->findChildren<QQuickWindow *>())
            if (window->property("initialMode").isValid())
                prompt = window;
        QVERIFY(prompt);
        QVERIFY(panel->isVisible() && prompt->isVisible());
        QVERIFY(!(panel->flags() & Qt::FramelessWindowHint) && !(panel->flags() & Qt::WindowStaysOnTopHint));
        QVERIFY(panel->flags() & Qt::WindowTitleHint);
        QTRY_COMPARE(panel->frameGeometry().right() + 1, screen.right() + 1 - gap);
        QVERIFY(panel->frameGeometry().top() >= screen.top());
        QTRY_COMPARE(prompt->frameGeometry().right() + 1 + gap, panel->frameGeometry().left());
        QVERIFY(levelWithPanel(prompt, panel));

        // One at a time: the other goes when this one opens. The setup is too wide for either side of the panel here:
        // it covers the panel, top edges level, and stays on the screen.
        m_controller->showSetup();
        QQuickWindow *setup = windowTitled(u"Welcome to ReelBrief"_s);
        QVERIFY(setup && setup->isVisible());
        QVERIFY(!prompt->isVisible());
        QVERIFY(levelWithPanel(setup, panel));
        QVERIFY(setup->frameGeometry().intersects(panel->frameGeometry()));
        QVERIFY(setup->frameGeometry().left() >= screen.left() && setup->frameGeometry().right() <= screen.right());

        // The panel moves to the left edge: the window that is open follows it, now to its right (there is room).
        m_controller->showSettings();
        QQuickWindow *settings = windowTitled(u"ReelBrief Settings"_s);
        QVERIFY(settings && settings->isVisible());
        QVERIFY(!setup->isVisible());
        panel->setFramePosition(QPoint(screen.left(), panel->frameGeometry().top()));
        QTRY_COMPARE(panel->frameGeometry().left(), screen.left());
        QTRY_COMPARE(settings->frameGeometry().left(), panel->frameGeometry().right() + 1 + gap);
        QVERIFY(levelWithPanel(settings, panel));

        // Where the panel was left is where it opens next time.
        m_controller->hidePanel();
        QVERIFY(!panel->isVisible());
        m_controller->showPanel();
        QTRY_COMPARE(panel->frameGeometry().left(), screen.left());
    }


    // Without the ordinary window (Linux popup) the panel closes when a side window opens, as before.
    void aPopupPanelClosesWhenASideWindowOpens()
    {
        m_controller->showPanel();
        QVERIFY(m_controller->panelWindow()->isVisible());
        m_controller->showSettings();
        QVERIFY(!m_controller->panelWindow()->isVisible());
    }

    // Screens are named by what they are for, with their size under the name. Offscreen has no DisplayConfig to ask,
    // so the one screen is the main one.
    void aScreenIsNamedByItsRoleAndShowsItsSize()
    {
        const QVariantMap main = m_controller->sources().first().toMap();
#ifdef Q_OS_WIN
        QCOMPARE(main.value(u"title"_s).toString(), u"Main screen"_s);
        QVERIFY2(QRegularExpression(uR"(^\d+\x{00d7}\d+ \x{00b7} main$)"_s).match(main.value(u"detail"_s).toString()).hasMatch(),
                 qPrintable(main.value(u"detail"_s).toString()));
#else
        QCOMPARE(main.value(u"title"_s).toString(), u"Screen"_s);
#endif
        m_controller->previewSources({pixel()});
        QVERIFY(m_controller->sources().last().toMap().value(u"detail"_s).toString().isEmpty()); // phones: unchanged
    }

    // --- the window contract -------------------------------------------------------------------------

    void theSettingsAndSetupWindowsAreMadeOnceAndShownAgain()
    {
        const auto windows = [&] { return m_controller->findChildren<QQuickWindow *>().size(); };
        const int before = windows();
        m_controller->showSettings();
        QCOMPARE(windows(), before + 1);
        m_controller->showSettings();
        QCOMPARE(windows(), before + 1);
        m_controller->showSetup();
        QCOMPARE(windows(), before + 2);
        m_controller->showSetup();
        QCOMPARE(windows(), before + 2);
    }

    // Record asks first when the setting says so; the answer starts the recording like Record would.
    void recordAsksFirstWhenTheSettingSaysSo()
    {
        Prefs::instance()->setAskBeforeRecording(true);
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok asking"_s);
        QVERIFY(!m_controller->recording() && !m_controller->locked());
        QQuickWindow *prompt = nullptr;
        for (QQuickWindow *window : m_controller->findChildren<QQuickWindow *>())
            if (window->property("initialMode").isValid())
                prompt = window;
        QVERIFY(prompt);
        QVERIFY(prompt->isVisible());
        QCOMPARE(prompt->property("initialMode").toInt(), 0); // the mode the panel shows
        // "Brief + Video", and do not ask again.
        QVERIFY(QMetaObject::invokeMethod(prompt, "confirmed", Q_ARG(int, 1), Q_ARG(bool, true)));
        QVERIFY(m_controller->recording());
        QCOMPARE(m_controller->mode(), 1);
        QVERIFY(!Prefs::instance()->askBeforeRecording());
        m_controller->toggle();
        QVERIFY(!m_controller->recording());
        // From now on Record starts at once.
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok recording"_s);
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

    void processingPillShowsFourStepsAndRestoresRecordingLayout()
    {
        m_controller->preview(true, 42, 0, false);
        QQuickWindow *pill = m_controller->pillWindow();
        QVERIFY(QTest::qWaitForWindowExposed(pill));
        const QSize recordingSize = pill->size();

        m_controller->previewProcessing(2, 4, u"Scanning recording"_s, u"Looking for screen changes\u2026"_s);
        QQuickItem *proc = findItem(pill->contentItem(), u"processingContent"_s);
        QQuickItem *rec = findItem(pill->contentItem(), u"content"_s);
        QQuickItem *stepLabel = findItem(pill->contentItem(), u"processingStepLabel"_s);
        QQuickItem *title = findItem(pill->contentItem(), u"processingTitle"_s);
        QVERIFY(proc && rec && stepLabel && title);
        QTRY_VERIFY(proc->isVisible() && !rec->isVisible());
        QCOMPARE(stepLabel->property("text").toString(), u"Step 2 of 4"_s);
        QCOMPARE(title->property("text").toString(), u"Scanning recording"_s);

        m_controller->preview(true, 42, 0, false);
        QTRY_VERIFY(!proc->isVisible() && rec->isVisible());
        QTRY_COMPARE(pill->size(), recordingSize);
        m_controller->preview(false, 0, 0, false);
    }

    void plainEnglishJargonCheck()
    {
        const QStringList forbidden = {
            u"avfoundation"_s, u"pipewire"_s, u"x11grab"_s, u"coremediaio"_s,
            u"yuv420p"_s, u"codec_name"_s, u"stderr"_s, u"sigterm"_s, u"xdg_runtime_dir"_s,
        };
        const auto scan = [&](QQuickWindow *win, const QString &label) {
            if (!win)
                return;
            QList<QQuickItem *> stack{win->contentItem()};
            while (!stack.isEmpty()) {
                QQuickItem *item = stack.takeLast();
                stack.append(item->childItems());
                if (!item->isVisible())
                    continue;
                const QString text = item->property("text").toString().toLower();
                if (text.isEmpty())
                    continue;
                for (const QString &word : forbidden)
                    QVERIFY2(!text.contains(word), qPrintable(u"%1 leaked jargon '%2' in '%3'"_s.arg(label, word, text)));
            }
        };
        m_controller->showPanel();
        scan(m_controller->panelWindow(), u"Panel"_s);
        m_controller->preview(true, 5, 1, false);
        scan(m_controller->pillWindow(), u"Pill"_s);
        m_controller->previewProcessing(3, 4, u"Capturing screenshots"_s, u"Note 1 of 2"_s);
        scan(m_controller->pillWindow(), u"ProcessingPill"_s);
        m_controller->preview(false, 0, 0, false);
        m_controller->showSetup();
        for (QQuickWindow *w : m_controller->findChildren<QQuickWindow *>())
            if (w->title() == u"Welcome to ReelBrief")
                scan(w, u"Setup"_s);
        m_controller->showSettings();
        for (QQuickWindow *w : m_controller->findChildren<QQuickWindow *>())
            if (w->title() == u"ReelBrief Settings")
                scan(w, u"Settings"_s);
    }

    void videoModeSubtitlesStatusAndPauseResume()
    {
        useFakeCli(0, /*hold*/ true);
        QFile outcome(m_work->filePath(u"subtitles-outcome"_s));
        QVERIFY(outcome.open(QIODevice::WriteOnly));
        outcome.write("written");
        outcome.close();
        Prefs::instance()->setSaveSubtitles(true);
        m_controller->setMode(2); // Video
        QQuickWindow *panel = m_controller->panelWindow();
        QQuickItem *subtitleRow = findItem(panel->contentItem(), u"subtitleRow"_s);
        QQuickItem *subtitleNote = findItem(panel->contentItem(), u"subtitleNote"_s);
        QQuickItem *subtitleBtn = findItem(panel->contentItem(), u"subtitleActionButton"_s);
        QVERIFY(subtitleRow && subtitleNote && subtitleBtn);

        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_COMPARE_WITH_TIMEOUT(m_controller->subtitleState(), u"working"_s, 10000);
        QVERIFY(subtitleRow->isVisible());
        QCOMPARE(subtitleNote->property("text").toString(), u"Video saved. Writing subtitles\u2026"_s);
        QCOMPARE(subtitleBtn->property("text").toString(), u"Stop"_s);

        // Starting a second recording pauses the running subtitle job; stopping resumes it.
        m_controller->toggle();
        QTRY_COMPARE_WITH_TIMEOUT(m_controller->subtitleState(), u"paused"_s, 10000);
        QCOMPARE(subtitleNote->property("text").toString(), u"Video saved. Subtitles will continue afterwards."_s);
        setCliHold(false);
        m_controller->setMode(2); // still Video
        m_controller->toggle();
        QTRY_COMPARE_WITH_TIMEOUT(m_controller->subtitleState(), u"done"_s, 10000);
        QCOMPARE(subtitleNote->property("text").toString(), u"Subtitles saved next to your video."_s);
        QCOMPARE(subtitleBtn->property("text").toString(), u"Show in Folder"_s);

        // With mic off, no CLI runs and message says so.
        m_controller->setCaptureMic(false);
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_COMPARE_WITH_TIMEOUT(m_controller->subtitleState(), u"micOff"_s, 10000);
        QCOMPARE(subtitleNote->property("text").toString(), u"The microphone was off, so there are no subtitles."_s);
        QVERIFY(!subtitleBtn->isVisible());
    }

    void duplicateModelsAndTransportsAreDistinguishedAndDuplicateSerialsBlocked()
    {
        const AndroidDevice usb{u"R5CT123"_s, u"Pixel 7"_s, u"device"_s, AndroidTransport::Usb, u"1"_s};
        const AndroidDevice wifi{u"adb-p7._adb-tls-connect._tcp"_s, u"Pixel 7"_s, u"device"_s, AndroidTransport::Wifi, u"6"_s};
        m_controller->previewSources({usb, wifi});
        const QVariantList list = m_controller->sources();
        QCOMPARE(list.size(), 3);
        QCOMPARE(list.at(1).toMap().value(u"title"_s).toString(), u"Android \u00b7 Pixel 7 \u00b7 USB"_s);
        QCOMPARE(list.at(2).toMap().value(u"title"_s).toString(), u"Android \u00b7 Pixel 7 \u00b7 Wi-Fi"_s);
        QVERIFY(!list.at(1).toMap().value(u"canDisconnect"_s).toBool());
        QVERIFY(list.at(2).toMap().value(u"canDisconnect"_s).toBool());

        // Duplicate serials cannot be addressed uniquely by scrcpy, so both are blocked.
        const AndroidDevice dup1{u"SAME123"_s, u"Pixel 7"_s, u"device"_s, AndroidTransport::Wifi, u"2"_s};
        const AndroidDevice dup2{u"SAME123"_s, u"Pixel 7"_s, u"device"_s, AndroidTransport::Wifi, u"3"_s};
        m_controller->previewSources({dup1, dup2});
        const QVariantList dups = m_controller->sources();
        QVERIFY(!dups.at(1).toMap().value(u"ready"_s).toBool());
        QVERIFY(!dups.at(2).toMap().value(u"ready"_s).toBool());
        QVERIFY(dups.at(1).toMap().value(u"hint"_s).toString().contains(u"Duplicate"));
    }

    void missingPhoneDuringPromptBlocksRecording()
    {
        Prefs::instance()->setAskBeforeRecording(true);
        m_controller->previewSources({pixel()});
        m_controller->selectSource(u"phone:R5CT123"_s);
        QCOMPARE(m_controller->selectedSource(), u"phone:R5CT123"_s);
        // Simulate phone disappearing before confirming the recording prompt.
        m_controller->previewSources({});
        QVERIFY(m_controller->selectedSourceMissing());
        m_controller->toggle();
        QVERIFY(!m_controller->recording());
        QVERIFY(m_controller->notice().contains(u"isn't connected"));

        // Reconnect, open prompt, remove phone while prompt is open, confirm -> still blocked.
        m_controller->previewSources({pixel()});
        m_controller->selectSource(u"phone:R5CT123"_s);
        QMetaObject::invokeMethod(m_controller.get(), "recordClicked");
        QQuickWindow *prompt = nullptr;
        for (QQuickWindow *w : m_controller->findChildren<QQuickWindow *>())
            if (w->isVisible() && findItem(w->contentItem(), u"modes"_s))
                prompt = w;
        if (prompt) {
            m_controller->previewSources({});
            QMetaObject::invokeMethod(prompt, "confirm");
            QVERIFY(!m_controller->recording());
            QVERIFY(m_controller->notice().contains(u"isn't connected"));
        } else {
            // If phone tools are missing on this test host, start() rightly stopped before opening the prompt.
            QVERIFY(!m_controller->recording());
        }
        Prefs::instance()->setAskBeforeRecording(false);
    }

    void disconnectNoticeSurvivesDownstreamFailure()
    {
        useFakeCli(1, /*hold*/ false);
        qputenv("REELBRIEF_FAKE_RESULT_ERROR", "The phone was disconnected. The recording up to that point was kept.");
        struct ClearEnv {
            ~ClearEnv() { qunsetenv("REELBRIEF_FAKE_RESULT_ERROR"); }
        } clear;
        m_controller->setMode(0); // Brief
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_VERIFY_WITH_TIMEOUT(!m_controller->processing() && !m_controller->recording(), 10000);
        QVERIFY2(m_controller->notice().contains(u"The phone was disconnected"),
                 qPrintable(m_controller->notice()));
        QVERIFY2(m_controller->notice().contains(u"couldn't make your notes"),
                 qPrintable(m_controller->notice()));
    }

    void thePanelBlocksRecordingWhenTheChosenPhoneDisappearsAndOffersSwitchToScreen()
    {
        m_controller->previewSources({pixel()});
        m_controller->selectSource(u"phone:R5CT123"_s);
        m_controller->previewSources({});
        QQuickWindow *panel = m_controller->panelWindow();
        render(panel);
        QQuickItem *banner = findItem(panel->contentItem(), u"missingPhoneBanner"_s);
        QQuickItem *switchBtn = findItem(panel->contentItem(), u"switchToScreen"_s);
        QVERIFY(banner && switchBtn);
        QVERIFY(banner->isVisible());
        QTest::mouseClick(panel, Qt::LeftButton, {}, centerOf(switchBtn));
        render(panel);
        QVERIFY(!m_controller->selectedSourceMissing());
        QVERIFY(!banner->isVisible());
        QCOMPARE(m_controller->selectedSource(), mainScreen());
    }

    void theAndroidConnectWindowOpensRendersAndClearsPairingCodeOnClose()
    {
        m_controller->showConnectAndroid();
        QQuickWindow *sheet = nullptr;
        for (QQuickWindow *w : m_controller->findChildren<QQuickWindow *>())
            if (w->title() == u"Connect Android phone"_s)
                sheet = w;
        QVERIFY(sheet);
        for (const bool dark : {false, true}) {
            m_platform->forceDark(dark);
            const QImage image = render(sheet);
            QVERIFY(!image.isNull());
        }
        QQuickItem *code = findItem(sheet->contentItem(), u"pairCodeInput"_s);
        QVERIFY(code);
        code->setProperty("text", u"042719"_s);
        QCOMPARE(code->property("text").toString(), u"042719"_s);
        sheet->close();
        QTRY_COMPARE(code->property("text").toString(), QString());
    }

    void shortcutRehearsalNeverStartsRecordingAndVerifiesShortcuts()
    {
        m_controller->setTrayAvailable(false);
        QVERIFY(!m_controller->canHidePill());
        m_controller->startShortcutTest();
        QCOMPARE(m_controller->rehearsalState(), u"armed"_s);

        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok rehearsal toggle"_s);
        QVERIFY(!m_controller->recording());
        QVERIFY(m_controller->rehearsalRecordSeen());

        QCOMPARE(m_controller->handleCommand(u"flag"_s), u"ok rehearsal flag"_s);
        QCOMPARE(m_controller->flags(), 0);
        QVERIFY(m_controller->rehearsalFlagSeen());

        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok rehearsal toggle"_s);
        QVERIFY(!m_controller->recording());
        QVERIFY(m_controller->rehearsalStopSeen());
        QCOMPARE(m_controller->rehearsalState(), u"passed"_s);
        QVERIFY(m_controller->recordShortcutVerified());
        QVERIFY(m_controller->flagShortcutVerified());
        QVERIFY(m_controller->canHidePill());

        m_controller->endShortcutTest();
        QCOMPARE(m_controller->rehearsalState(), u"idle"_s);
    }

    void shortcutRehearsalTimeoutBlocksLateTriggerUntilAcknowledged()
    {
        m_controller->startShortcutTest();
        m_controller->simulateShortcutTimeoutForTests();
        QCOMPARE(m_controller->rehearsalState(), u"timedOut"_s);
        QCOMPARE(m_controller->handleCommand(u"toggle"_s), u"ok rehearsal toggle"_s);
        QVERIFY(!m_controller->recording());
        m_controller->endShortcutTest();
        QCOMPARE(m_controller->rehearsalState(), u"idle"_s);

        // Normal recording works again after acknowledging the ended test.
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        m_controller->toggle();
        QVERIFY(!m_controller->recording());
    }

    void hidePillRequiresVerifiedStopRouteAndRecoversOnLoss()
    {
        m_controller->setTrayAvailable(false);
        Prefs::instance()->setHidePillWhileRecording(true);
        QVERIFY(!m_controller->canHidePill());
        QVERIFY(!m_controller->hidePillActive());

        // Without a verified stop route, the pill must still appear.
        m_controller->toggle();
        QTRY_VERIFY(m_controller->pillWindow()->isVisible());
        m_controller->toggle();
        QVERIFY(!m_controller->recording());

        // Tray existing alone is NOT enough; user confirmation is required.
        m_controller->setTrayAvailable(true);
        QVERIFY(!m_controller->canHidePill());
        m_controller->markTrayConfirmed();
        QVERIFY(m_controller->canHidePill());

        // With verified Record shortcut and no tray, hidden recording keeps the pill hidden.
        m_controller->setTrayAvailable(false);
        Prefs::instance()->setRecordShortcutVerified(true);
        QVERIFY(m_controller->canHidePill());
        QVERIFY(m_controller->hidePillActive());
        m_controller->toggle();
        QTest::qWait(50);
        QVERIFY(m_controller->recording());
        QVERIFY(!m_controller->pillWindow()->isVisible());

        // Losing shortcut verification mid-recording brings the pill right back without stopping the take.
        m_controller->invalidateShortcutVerification();
        QVERIFY(m_controller->recording());
        QTRY_VERIFY(m_controller->pillWindow()->isVisible());

        // Turning off Hide pill while recording mid-take also brings the pill back immediately.
        Prefs::instance()->setRecordShortcutVerified(true);
        m_controller->toggle();
        QVERIFY(!m_controller->recording());
        m_controller->toggle();
        QTest::qWait(50);
        QVERIFY(m_controller->recording());
        QVERIFY(!m_controller->pillWindow()->isVisible());
        Prefs::instance()->setHidePillWhileRecording(false);
        QTRY_VERIFY(m_controller->pillWindow()->isVisible());
        m_controller->toggle();
        QVERIFY(!m_controller->recording());
    }

    void secondLaunchKeepsPanelVisibleAndRecordingIsBlockedDuringRehearsal()
    {
        QQuickWindow *panel = m_controller->panelWindow();
        m_controller->showPanel();
        QVERIFY(panel->isVisible());
        QCOMPARE(m_controller->handleCommand(u"launch"_s), u"ok"_s);
        QTest::qWait(30);
        QVERIFY(panel->isVisible()); // never hides an open panel

        // Rehearsal blocks real recordings started via panel/tray (toggle() / recordClicked()).
        m_controller->startShortcutTest();
        QCOMPARE(m_controller->rehearsalState(), u"armed"_s);
        m_controller->recordClicked();
        QVERIFY(!m_controller->recording());
        QVERIFY(m_controller->notice().contains(u"testing shortcuts"_s));
        m_controller->endShortcutTest();

        // While recording, second launch shows the panel with Stop.
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        m_controller->hidePanel();
        QVERIFY(!panel->isVisible());
        QCOMPARE(m_controller->handleCommand(u"launch"_s), u"ok"_s);
        QTRY_VERIFY(panel->isVisible());
        m_controller->toggle();
        QVERIFY(!m_controller->recording());
    }

    void portalVerifiedShortcutRequiresLivePortalBindingToHidePill()
    {
        m_controller->setTrayAvailable(false);
        Prefs::instance()->setHidePillWhileRecording(true);
        Prefs::instance()->setVerifiedShortcutSource(u"portal"_s);
        Prefs::instance()->setRecordShortcutVerified(true);
        // No live portal attached/ready: must NOT allow hiding the pill.
        QVERIFY(!m_controller->canHidePill());
        QVERIFY(!m_controller->hidePillActive());
    }

    void backToBackVideoRecordingsQueueAndFinishSubtitles()
    {
        useFakeCli(0, /*hold*/ true);
        QFile outcome(m_work->filePath(u"subtitles-outcome"_s));
        QVERIFY(outcome.open(QIODevice::WriteOnly));
        outcome.write("written");
        outcome.close();
        Prefs::instance()->setSaveSubtitles(true);
        m_controller->setMode(2); // Video

        // First recording finishes and starts subtitle job 1 (held).
        m_controller->toggle();
        makeFakeRecording();
        m_controller->toggle();
        QTRY_COMPARE_WITH_TIMEOUT(m_controller->subtitleState(), u"working"_s, 10000);

        // Second recording starts & finishes while job 1 is still cancelling -> job 2 queues and completes cleanly.
        m_controller->toggle();
        QVERIFY(m_controller->recording());
        m_controller->setMode(2);
        makeFakeRecording();
        setCliHold(false);
        m_controller->toggle();
        QTRY_COMPARE_WITH_TIMEOUT(m_controller->subtitleState(), u"done"_s, 10000);
    }
};

int main(int argc, char *argv[])
{
    // The controller runs this very binary as its reelbrief-cli in the brief tests (see fake_cli.h).
    if (fakecli::active())
        return fakecli::run(argc, argv);
    // Same on every machine: software scene graph, offscreen, no scale factor.
    qputenv("QT_QPA_PLATFORM", "offscreen");
    qputenv("QT_QUICK_BACKEND", "software");
    qunsetenv("QT_SCALE_FACTOR");
    qputenv("REELBRIEF_FAKE_RECORDER", "1"); // no capture in tests
    QGuiApplication app(argc, argv);
    loadEmbeddedFonts();
    // The Prefs singleton reads its settings file once: one that lasts the whole run (the controllers of the tests
    // each get a config directory of their own).
    QTemporaryDir prefsDir;
    qputenv("REELBRIEF_CONFIG_DIR", prefsDir.path().toLocal8Bit());
    Prefs::instance();
    g_previousHandler = qInstallMessageHandler(collectWarnings);
    UiTests tests;
    return QTest::qExec(&tests, argc, argv);
}

#include "ui_tests.moc"
