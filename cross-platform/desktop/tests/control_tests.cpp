// Socket round trip against the real binary: `reelbrief-desktop --toggle/--flag/...` talking to a
// running instance, and the one-line stderr contract (`pill-surface: ...`).
#include "fake_cli.h"
#include "process_helpers.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSettings>
#include <QTemporaryDir>

#ifndef Q_OS_WIN
#include <csignal>
#endif

using namespace Qt::StringLiterals;

namespace {
// An app instance that is killed when the test is done with it, whatever the test did.
struct Instance {
    QProcess process;
    QString err;

    explicit Instance(const QProcessEnvironment &env)
    {
        process.setProcessEnvironment(env);
        process.start(binaryPath(), {});
    }
    ~Instance()
    {
        if (process.state() != QProcess::NotRunning) {
            process.kill();
            process.waitForFinished();
        }
    }
    // True once the instance has written `text` to stderr.
    bool saysOnStderr(const QString &text, int timeoutMs = 15000)
    {
        QElapsedTimer waited;
        waited.start();
        while (waited.elapsed() < timeoutMs) {
            err += fromProcessOutput(process.readAllStandardError());
            if (err.contains(text))
                return true;
            QTest::qWait(50);
        }
        return false;
    }
};

// True once `--status` answers `ok idle`.
bool answersIdle(const QProcessEnvironment &env, int timeoutMs = 15000)
{
    QElapsedTimer waited;
    waited.start();
    while (waited.elapsed() < timeoutMs) {
        if (runBinary({u"--status"_s}, env).out.trimmed() == u"ok idle")
            return true;
        QTest::qWait(50);
    }
    return false;
}

// rwxrwxrwx
QFile::Permissions everyoneCanWrite()
{
    return QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner | QFile::ReadGroup | QFile::WriteGroup | QFile::ExeGroup
        | QFile::ReadOther | QFile::WriteOther | QFile::ExeOther;
}

// A third kind of instance for the brief tests: own socket, settings, folders and a fake reelbrief-cli (the test
// binary itself, see fake_cli.h), as if it were a user's machine: Documents and Videos folders, a temp directory
// the fake recorder reports its recording in (the test makes the file), and a directory the fake CLI reports into.
class BriefApp {
public:
    QTemporaryDir root;
    QProcessEnvironment env;
    QProcess process;
    QString cliDir, docs, videos, tmp;

    // `mode`: 0 Brief, 1 Brief + Video, 2 Video. `cli`: what REELBRIEF_CLI points at.
    bool start(int mode, const QString &cli = QCoreApplication::applicationFilePath())
    {
        static int count = 0;
        if (!root.isValid())
            return false;
        cliDir = root.filePath(u"cli"_s);
        docs = root.filePath(u"Documents/ReelBrief"_s);
        videos = root.filePath(u"Videos/ReelBrief"_s);
        tmp = root.filePath(u"tmp"_s);
        const QString config = root.filePath(u"config"_s);
        for (const QString &dir : {cliDir, tmp, config})
            QDir().mkpath(dir);

        // The settings file the app reads at start.
        QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, config);
        {
            QSettings settings(QSettings::IniFormat, QSettings::UserScope, u"ReelBrief"_s, u"ReelBrief"_s);
            settings.setValue(u"mode"_s, mode);
            settings.setValue(u"saveFolder"_s, docs);
            settings.setValue(u"videosFolder"_s, videos);
            settings.sync();
        }
        const QString socket = testSocketName(root.path()) + QString::number(++count);
        env = isolatedEnvironment(socket);
        env.insert(u"REELBRIEF_CONFIG_DIR"_s, config);
        for (const QString &name : {u"TMPDIR"_s, u"TMP"_s, u"TEMP"_s})
            env.insert(name, tmp);
        env.insert(u"REELBRIEF_CLI"_s, cli);
        env.insert(u"REELBRIEF_FAKE_CLI_DIR"_s, cliDir);

        process.setProcessEnvironment(env);
        process.start(binaryPath(), {});
        if (!process.waitForStarted(5000))
            return false;
        QElapsedTimer waited;
        waited.start();
        while (waited.elapsed() < 10000) {
            if (run({u"--status"_s}).exitCode == 0)
                return true;
            QTest::qWait(50);
        }
        return false;
    }

    ~BriefApp()
    {
        if (process.state() == QProcess::NotRunning)
            return;
        run({u"--quit"_s});
        if (!process.waitForFinished(5000)) {
            process.kill();
            process.waitForFinished();
        }
    }

    RunResult run(const QStringList &args) { return runBinary(args, env); }
    QString status() { return run({u"--status"_s}).out.trimmed(); }
    // The file the fake recorder reports as its recording.
    QString recording() const { return QDir(tmp).filePath(u"reelbrief-fake-recording.mp4"_s); }
    void makeRecording() const
    {
        QFile file(recording());
        (void)file.open(QIODevice::WriteOnly);
        file.write("not really an mp4");
    }
    // What the fake CLI does next: its exit code, and whether it waits (until setHold(false)).
    void setCliBehaviour(int exitCode, bool hold) const
    {
        QFile file(QDir(cliDir).filePath(u"exit"_s));
        (void)file.open(QIODevice::WriteOnly | QIODevice::Truncate);
        file.write(QByteArray::number(exitCode));
        file.close();
        setHold(hold);
    }
    void setHold(bool hold) const
    {
        QFile file(QDir(cliDir).filePath(u"hold"_s));
        if (hold)
            (void)file.open(QIODevice::WriteOnly);
        else
            file.remove();
    }
    bool cliRan() const { return QFileInfo::exists(QDir(cliDir).filePath(u"args.txt"_s)); }
    QStringList cliArgs() const
    {
        QFile file(QDir(cliDir).filePath(u"args.txt"_s));
        if (!file.open(QIODevice::ReadOnly))
            return {};
        return fromProcessOutput(file.readAll()).split(u'\n', Qt::SkipEmptyParts);
    }
    QJsonObject cliEvents() const
    {
        QFile file(QDir(cliDir).filePath(u"events.json"_s));
        (void)file.open(QIODevice::ReadOnly);
        return QJsonDocument::fromJson(file.readAll()).object();
    }
};
} // namespace

class ControlTests : public QObject {
    Q_OBJECT

    QTemporaryDir m_dir;
    QString m_socket;
    QProcessEnvironment m_env;
    QProcess m_instance;
    QString m_instanceErr;

    RunResult run(const QStringList &args) { return runBinary(args, m_env); }

    void drainInstance()
    {
        QTest::qWait(150); // let the pipe notifier run
        m_instanceErr += fromProcessOutput(m_instance.readAllStandardError());
    }

private slots:
    void initTestCase()
    {
        QVERIFY(m_dir.isValid());
        m_socket = testSocketName(m_dir.path());
        m_env = isolatedEnvironment(m_socket);
    }

    void commandsWithoutAnInstanceExitWithTwo()
    {
        for (const QString &flag : {u"--toggle"_s, u"--flag"_s, u"--status"_s, u"--last"_s, u"--copy"_s, u"--quit"_s}) {
            const RunResult r = run({flag});
            QCOMPARE(r.exitCode, 2);
            QVERIFY2(r.err.contains(u"not running"), qPrintable(flag + u": "_s + r.err));
        }
    }

    void helpAndVersionNeedNoDisplay()
    {
        QProcessEnvironment bare = m_env;
        bare.remove(u"QT_QPA_PLATFORM"_s);
        bare.remove(u"DISPLAY"_s);
        bare.remove(u"WAYLAND_DISPLAY"_s);
        const RunResult help = runBinary({u"--help"_s}, bare);
        QCOMPARE(help.exitCode, 0);
        QVERIFY(help.out.contains(u"--toggle") && help.out.contains(u"--screenshot"));
        const RunResult version = runBinary({u"--version"_s}, bare);
        QCOMPARE(version.exitCode, 0);
        QVERIFY(version.out.startsWith(u"reelbrief-desktop "));
    }

    void startInstance()
    {
        m_instance.setProcessEnvironment(m_env);
        m_instance.start(binaryPath(), {});
        QVERIFY(m_instance.waitForStarted(5000));
        // Ready when the socket answers.
        QElapsedTimer waited;
        waited.start();
        RunResult r;
        do {
            r = runBinary({u"--status"_s}, m_env);
            if (r.exitCode == 0)
                break;
            QTest::qWait(50);
        } while (waited.elapsed() < 10000);
        QCOMPARE(r.exitCode, 0);
        QCOMPARE(r.out.trimmed(), u"ok idle"_s);
#ifndef Q_OS_WIN
        QVERIFY(QFileInfo::exists(m_socket));
#endif
    }

    void flagWhileIdleIsAnError()
    {
        const RunResult r = run({u"--flag"_s});
        QCOMPARE(r.exitCode, 1);
        QCOMPARE(r.out.trimmed(), u"error: not recording"_s);
    }

    void toggleAndFlagRoundTrip()
    {
        RunResult r = run({u"--toggle"_s});
        QCOMPARE(r.exitCode, 0);
        QCOMPARE(r.out.trimmed(), u"ok recording"_s);

        r = run({u"--flag"_s});
        QCOMPARE(r.exitCode, 0);
        QCOMPARE(r.out.trimmed(), u"ok flags=1"_s);
        r = run({u"--flag"_s});
        QCOMPARE(r.out.trimmed(), u"ok flags=2"_s);

        r = run({u"--status"_s});
        QVERIFY2(QRegularExpression(uR"(^ok recording \d\d:\d\d flags=2$)"_s).match(r.out.trimmed()).hasMatch(), qPrintable(r.out));

        r = run({u"--toggle"_s});
        QCOMPARE(r.out.trimmed(), u"ok stopped"_s);
        r = run({u"--status"_s});
        QCOMPARE(r.out.trimmed(), u"ok idle"_s);
    }

    void lastReportsTheFinishedRecording()
    {
        QCOMPARE(run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        const RunResult r = run({u"--last"_s});
        QCOMPARE(r.exitCode, 0);
        QVERIFY2(r.out.trimmed().startsWith(u"ok ") && r.out.trimmed().endsWith(u".mp4"), qPrintable(r.out));
    }

    void pillSurfaceIsReportedExactlyOnce()
    {
        // A second recording must not print it again.
        QCOMPARE(run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        drainInstance();
        const QStringList lines = m_instanceErr.split(u'\n', Qt::SkipEmptyParts);
        const QStringList surface = lines.filter(u"pill-surface:");
        QCOMPARE(surface.size(), 1);
        // Offscreen has no layer-shell, so the pill is a plain window.
        QCOMPARE(surface.constFirst(), u"pill-surface: window"_s);
        // Nothing else on stderr: no QML warnings, no debug chatter.
        QVERIFY2(lines == QStringList{u"pill-surface: window"_s}, qPrintable(lines.join(u" // "_s)));
    }

    void panelAndCopyAnswer()
    {
        QCOMPARE(run({u"--panel"_s}).out.trimmed(), u"ok"_s);
        // A plain second launch only opens/closes the panel of the running instance and exits 0.
        const RunResult second = run({});
        QCOMPARE(second.exitCode, 0);
        QCOMPARE(run({u"--copy"_s}).out.trimmed(), u"ok"_s);
        QCOMPARE(run({u"--bogus"_s}).exitCode, 0); // unknown flags behave like a plain launch
    }

    void aComputerThatCannotRecordSaysSoPlainly()
    {
        // A second instance on its own socket, as if gpu-screen-recorder were not installed.
        QProcessEnvironment env = m_env;
        env.insert(u"REELBRIEF_SOCKET"_s, m_socket + u"-missing"_s);
        env.insert(u"REELBRIEF_FAKE_RECORDER"_s, u"unavailable"_s);
        QProcess instance;
        instance.setProcessEnvironment(env);
        instance.start(binaryPath(), {});
        QVERIFY(instance.waitForStarted(5000));
        RunResult r;
        QElapsedTimer waited;
        waited.start();
        do {
            r = runBinary({u"--status"_s}, env);
            if (r.exitCode == 0)
                break;
            QTest::qWait(50);
        } while (waited.elapsed() < 10000);
        QCOMPARE(r.out.trimmed(), u"ok idle"_s);
        r = runBinary({u"--toggle"_s}, env);
        QCOMPARE(r.exitCode, 1);
        QCOMPARE(r.out.trimmed(), u"error: Recording needs gpu-screen-recorder on this computer for now."_s);
        QCOMPARE(runBinary({u"--status"_s}, env).out.trimmed(), u"ok idle"_s);
        r = runBinary({u"--last"_s}, env);
        QCOMPARE(r.exitCode, 1);
        QCOMPARE(r.out.trimmed(), u"error: no recording yet"_s);
        QCOMPARE(runBinary({u"--quit"_s}, env).exitCode, 0);
        QVERIFY(instance.waitForFinished(10000));
    }

    void quitStopsTheInstanceAndRemovesTheSocket()
    {
        const RunResult r = run({u"--quit"_s});
        QCOMPARE(r.exitCode, 0);
        QCOMPARE(r.out.trimmed(), u"ok"_s);
        QVERIFY(m_instance.waitForFinished(10000));
        QCOMPARE(m_instance.exitStatus(), QProcess::NormalExit);
        QCOMPARE(m_instance.exitCode(), 0);
        drainInstance();
#ifndef Q_OS_WIN
        QVERIFY(!QFileInfo::exists(m_socket));
#endif
        QCOMPARE(run({u"--status"_s}).exitCode, 2);
    }

    void aFileAtTheSocketPathIsNeverRemoved()
    {
#ifdef Q_OS_WIN
        QSKIP("Unix sockets only");
#endif
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString path = dir.path() + u"/precious.txt"_s;
        QFile file(path);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("precious");
        file.close();

        Instance instance(isolatedEnvironment(path));
        QVERIFY(instance.saysOnStderr(u"not a socket"_s));
        QFile after(path);
        QVERIFY(after.open(QIODevice::ReadOnly));
        QCOMPARE(after.readAll(), QByteArray("precious"));
    }

    void aSocketLeftByACrashIsTakenOver()
    {
#ifdef Q_OS_WIN
        QSKIP("Unix sockets only");
#endif
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString socket = testSocketName(dir.path());
        const QProcessEnvironment env = isolatedEnvironment(socket);
        {
            Instance crashed(env);
            QVERIFY(answersIdle(env));
            crashed.process.kill(); // no chance to clean up
            crashed.process.waitForFinished();
        }
        QVERIFY(QFileInfo::exists(socket)); // the leftover

        Instance instance(env);
        QVERIFY(answersIdle(env));
        QCOMPARE(runBinary({u"--quit"_s}, env).exitCode, 0);
        QVERIFY(instance.process.waitForFinished(10000));
        QVERIFY(!QFileInfo::exists(socket));
    }

    void twoLaunchesAtOnceLeaveOneInstance()
    {
#ifdef Q_OS_WIN
        QSKIP("Unix sockets only");
#endif
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString socket = testSocketName(dir.path());
        const QProcessEnvironment env = isolatedEnvironment(socket);
        // Started back to back, before either could have probed: only one may own the socket, the other
        // hands over to it and exits, and the socket of the survivor stays.
        Instance first(env), second(env);
        Instance *survivor = nullptr;
        QElapsedTimer waited;
        waited.start();
        while (!survivor && waited.elapsed() < 20000) {
            if (first.process.state() == QProcess::NotRunning)
                survivor = &second;
            else if (second.process.state() == QProcess::NotRunning)
                survivor = &first;
            else
                QTest::qWait(50);
        }
        QVERIFY2(survivor, "neither launch handed over to the other");
        Instance *loser = survivor == &first ? &second : &first;
        QCOMPARE(loser->process.exitStatus(), QProcess::NormalExit);
        QCOMPARE(loser->process.exitCode(), 0);
        QVERIFY(QFileInfo::exists(socket));
        QVERIFY(answersIdle(env));
        QCOMPARE(survivor->process.state(), QProcess::Running);
        QCOMPARE(runBinary({u"--quit"_s}, env).exitCode, 0);
        QVERIFY(survivor->process.waitForFinished(10000));
        QVERIFY(!QFileInfo::exists(socket));
    }

    void aFolderOthersCanWriteToIsNotTrusted()
    {
#ifdef Q_OS_WIN
        QSKIP("Unix sockets only");
#endif
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QVERIFY(QFile::setPermissions(dir.path(), everyoneCanWrite()));
        const QString socket = testSocketName(dir.path());
        const QProcessEnvironment env = isolatedEnvironment(socket);

        Instance instance(env);
        QVERIFY(instance.saysOnStderr(u"private folder"_s));
        QVERIFY(!QFileInfo::exists(socket));
        // The client does not talk to anything there either.
        const RunResult r = runBinary({u"--status"_s}, env);
        QCOMPARE(r.exitCode, 1);
        QVERIFY2(r.err.contains(u"private folder"), qPrintable(r.err));
    }

    void withoutARuntimeFolderTheSocketIsInAPrivateFolder_data()
    {
        QTest::addColumn<bool>("sharedRuntimeFolder");
        QTest::newRow("XDG_RUNTIME_DIR unset") << false;
        QTest::newRow("XDG_RUNTIME_DIR writable by others") << true;
    }

    void withoutARuntimeFolderTheSocketIsInAPrivateFolder()
    {
#ifdef Q_OS_WIN
        QSKIP("Unix sockets only");
#endif
        QFETCH(bool, sharedRuntimeFolder);
        QTemporaryDir cache, shared;
        QVERIFY(cache.isValid() && shared.isValid());
        QProcessEnvironment env = isolatedEnvironment(QString());
        env.remove(u"REELBRIEF_SOCKET"_s);
        env.insert(u"XDG_CACHE_HOME"_s, cache.path());
        if (sharedRuntimeFolder) {
            QVERIFY(QFile::setPermissions(shared.path(), everyoneCanWrite()));
            env.insert(u"XDG_RUNTIME_DIR"_s, shared.path());
        } else {
            env.remove(u"XDG_RUNTIME_DIR"_s);
        }

        Instance instance(env);
        QVERIFY(answersIdle(env));
        const QString folder = cache.path() + u"/reelbrief/run"_s;
        QVERIFY(QFileInfo::exists(folder + u"/reelbrief.sock"_s));
        QCOMPARE(QFileInfo(folder).permissions() & (QFile::WriteGroup | QFile::WriteOther), QFile::Permissions());
        QVERIFY(!QFileInfo::exists(shared.path() + u"/reelbrief.sock"_s));
        QCOMPARE(runBinary({u"--quit"_s}, env).exitCode, 0);
        QVERIFY(instance.process.waitForFinished(10000));
    }

    // --- what happens after Stop: the mode decides ---------------------------------------------

    void aBriefIsMadeAndTheRecordingDeleted()
    {
        BriefApp app;
        QVERIFY(app.start(0));
        app.makeRecording();
        app.setCliBehaviour(0, /*hold*/ true);

        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(app.run({u"--flag"_s}).out.trimmed(), u"ok flags=1"_s);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        // The CLI is running (it waits for us): the app says so, and a new recording has to wait.
        QCOMPARE(app.status(), u"ok processing"_s);
        const RunResult busy = app.run({u"--toggle"_s});
        QCOMPARE(busy.exitCode, 1);
        QVERIFY2(busy.out.contains(u"notes"), qPrintable(busy.out));
        QVERIFY(QFileInfo::exists(app.recording())); // nothing is deleted before the brief exists
        QTRY_VERIFY_WITH_TIMEOUT(app.cliRan(), 10000);

        app.setHold(false);
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
        QVERIFY(!QFileInfo::exists(app.recording()));
        QVERIFY(!QFileInfo::exists(app.tmp + u"/reelbrief-fake-recording.events.json"_s));

        const QStringList args = app.cliArgs();
        QCOMPARE(args.value(0), app.recording());
        QCOMPARE(args.value(1), u"--project"_s);
        QCOMPARE(args.value(2), app.docs);
        QCOMPARE(args.value(3), u"--start-epoch"_s);
        QVERIFY(qAbs(args.value(4).toDouble() - QDateTime::currentSecsSinceEpoch()) < 120);
        QCOMPARE(args.value(5), u"--events"_s);
        QVERIFY(!args.contains(u"--keep-video"));

        // The flag the app recorded, in the schema the CLI reads.
        const QJsonObject log = app.cliEvents();
        QCOMPARE(log.value(u"version"_s).toInt(), 1);
        const QJsonArray events = log.value(u"events"_s).toArray();
        QCOMPARE(events.size(), 1);
        QCOMPARE(events.at(0).toObject().value(u"kind"_s).toString(), u"flag"_s);
        QCOMPARE(events.at(0).toObject().value(u"flagSource"_s).toString(), u"hotkey"_s);
        const double at = events.at(0).toObject().value(u"timeSec"_s).toDouble(-1);
        QVERIFY2(at >= 0 && at < 10, qPrintable(QString::number(at)));

        // --last points at the notes.
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(), u"ok "_s + app.docs + u"/feedback/fake/FEEDBACK.md"_s);
    }

    void briefPlusVideoAsksTheCliToKeepTheVideo()
    {
        BriefApp app;
        QVERIFY(app.start(1));
        app.makeRecording();
        app.setCliBehaviour(0, false);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        app.run({u"--toggle"_s});
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
        QVERIFY(app.cliArgs().contains(u"--keep-video"));
        QVERIFY(QFileInfo::exists(app.cliDir + u"/kept.mp4"_s)); // the CLI's copy
        QVERIFY(!QFileInfo::exists(app.recording()));            // the original is not left behind
    }

    void aFailedBriefKeepsTheRecording()
    {
        BriefApp app;
        QVERIFY(app.start(0));
        app.makeRecording();
        app.setCliBehaviour(1, false);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        app.run({u"--toggle"_s});
        QTRY_VERIFY_WITH_TIMEOUT(app.cliRan(), 10000);
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
        QVERIFY(QFileInfo::exists(app.recording()));
        // --last says where the video is.
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(), u"ok "_s + app.recording());
        // The app is usable again.
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
    }

    void aMissingCliKeepsTheRecording()
    {
        BriefApp app;
        QVERIFY(app.start(0, QDir(QDir::tempPath()).filePath(u"reelbrief-no-such-cli"_s)));
        app.makeRecording();
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
        QVERIFY(QFileInfo::exists(app.recording()));
        QVERIFY(!app.cliRan());
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(), u"ok "_s + app.recording());
    }

    void videoModeMovesTheRecordingIntoTheVideosFolder()
    {
        BriefApp app;
        QVERIFY(app.start(2));
        app.makeRecording();
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
        QVERIFY(!app.cliRan()); // no notes in this mode
        QVERIFY(!QFileInfo::exists(app.recording()));
        const QStringList videos = QDir(app.videos).entryList({u"*.mp4"_s}, QDir::Files);
        QCOMPARE(videos.size(), 1);
        QVERIFY2(QRegularExpression(uR"(^ReelBrief_\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.mp4$)"_s).match(videos.constFirst()).hasMatch(),
                 qPrintable(videos.constFirst()));
        QFile moved(QDir(app.videos).filePath(videos.constFirst()));
        QVERIFY(moved.open(QIODevice::ReadOnly));
        QCOMPARE(moved.readAll(), QByteArray("not really an mp4"));
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(), u"ok "_s + moved.fileName());
    }

    void aTerminationSignalWhileRecordingSavesTheRecording()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#else
        if (QStandardPaths::findExecutable(u"ffmpeg"_s).isEmpty() || QStandardPaths::findExecutable(u"sh"_s).isEmpty())
            QSKIP("needs ffmpeg and sh");
        QTemporaryDir dir;
        QVERIFY(dir.isValid() && QDir(dir.path()).mkpath(u"bin"_s));
        // A stand-in gpu-screen-recorder: a real small .mkv, then the first-frame file; ends on SIGINT.
        QFile script(dir.path() + u"/bin/gpu-screen-recorder"_s);
        QVERIFY(script.open(QIODevice::WriteOnly));
        script.write(R"(#!/bin/sh
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "-o" ]; then out="$2"; fi
  shift
done
ffmpeg -y -loglevel error -f lavfi -i testsrc=size=64x48:rate=30 -f lavfi -i sine=frequency=440 -t 0.3 \
  -c:v mpeg4 -c:a aac "$out" </dev/null || exit 1
printf 'monotonic_microsec\trealtime_microsec\n1000\t1796685359045806\n' > "$out.ts"
trap 'exit 0' INT TERM
while :; do sleep 0.05; done
)");
        script.close();
        QVERIFY(QFile::setPermissions(script.fileName(), QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));

        const QString socket = testSocketName(dir.path());
        QProcessEnvironment env = isolatedEnvironment(socket);
        env.remove(u"REELBRIEF_FAKE_RECORDER"_s); // the real Linux recorder, with the stand-in
        env.insert(u"PATH"_s, dir.path() + u"/bin:"_s + env.value(u"PATH"_s));
        env.insert(u"XDG_DATA_HOME"_s, dir.path() + u"/data"_s);
        env.insert(u"XDG_SESSION_TYPE"_s, u"x11"_s);
        env.insert(u"REELBRIEF_CLI"_s, dir.path() + u"/no-such-cli"_s); // no notes: the video just stays

        Instance instance(env);
        QVERIFY(answersIdle(env));
        QCOMPARE(runBinary({u"--toggle"_s}, env).exitCode, 0);
        QElapsedTimer waited;
        waited.start();
        while (!runBinary({u"--status"_s}, env).out.startsWith(u"ok recording") && waited.elapsed() < 15000)
            QTest::qWait(50);
        QVERIFY(runBinary({u"--status"_s}, env).out.startsWith(u"ok recording"));

        // Compositor shutdown / `kill`: the recording is finished and saved first, then the app leaves.
        QCOMPARE(::kill(pid_t(instance.process.processId()), SIGTERM), 0);
        QVERIFY(instance.process.waitForFinished(30000));
        QCOMPARE(instance.process.exitStatus(), QProcess::NormalExit);
        QCOMPARE(instance.process.exitCode(), 0);
        const QStringList files = QDir(dir.path() + u"/data/reelbrief-desktop/recordings"_s).entryList(QDir::Files);
        QVERIFY2(files.size() == 1 && files.constFirst().endsWith(u".mp4"), qPrintable(files.join(u", "_s)));
#endif
    }

    void cleanupTestCase()
    {
        if (m_instance.state() != QProcess::NotRunning) {
            m_instance.kill();
            m_instance.waitForFinished();
        }
    }
};

int main(int argc, char *argv[])
{
    // The app under test runs this very binary as its reelbrief-cli (see fake_cli.h).
    if (fakecli::active())
        return fakecli::run(argc, argv);
    QCoreApplication app(argc, argv);
    QTEST_SET_MAIN_SOURCE_PATH
    ControlTests tests;
    return QTest::qExec(&tests, argc, argv);
}

#include "control_tests.moc"
