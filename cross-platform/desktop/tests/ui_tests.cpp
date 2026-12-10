// Loads the real QML windows against the real Theme/Controller (offscreen, software scene graph),
// fails on any warning, and checks that nothing in the pill or the panel changes size or position
// while the numbers change.
#include "controller.h"
#include "fake_cli.h"
#include "fonts.h"
#include "platform.h"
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
        QCOMPARE(note->property("text").toString(), u"Creating your notes & screenshots…"_s);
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

        // The phone is unplugged: back to the main screen, like the Mac.
        m_controller->previewSources({});
        QCOMPARE(m_controller->selectedSource(), mainScreen());
        QVERIFY(!m_controller->phoneSelected());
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
        // ... and once it is over the main screen is chosen again.
        m_controller->preview(false, 0, 0, false);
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
