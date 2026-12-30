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

// A stand-in gpu-screen-recorder in `binDir`: a real small .mkv, then the first-frame file; ends on SIGINT.
bool writeStandInGsr(const QString &binDir)
{
    if (!QDir().mkpath(binDir))
        return false;
    QFile script(binDir + u"/gpu-screen-recorder"_s);
    if (!script.open(QIODevice::WriteOnly))
        return false;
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
    return QFile::setPermissions(script.fileName(), QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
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
    // Set before start(): use the real Linux recorder with a stand-in gpu-screen-recorder instead of the fake one.
    bool standInRecorder = false;
    // Set before start(): the app parks its receipt check (REELBRIEF_VERIFY_HOLD) while verifyHold() exists, and
    // writes verifyHold() + ".reached" once it waits there.
    bool holdVerification = false;
    QString verifyHold() const { return QDir(cliDir).filePath(u"verify-hold"_s); }
    QString recordings() const { return root.filePath(u"data/reelbrief-desktop/recordings"_s); }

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
            settings.setValue(u"reviewAfterRecording"_s, false); // no review window after a brief
            settings.setValue(u"soundsEnabled"_s, false);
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
        if (holdVerification) {
            QFile hold(verifyHold());
            if (!hold.open(QIODevice::WriteOnly))
                return false;
            env.insert(u"REELBRIEF_VERIFY_HOLD"_s, verifyHold());
        }
        if (standInRecorder) {
            if (!writeStandInGsr(root.filePath(u"bin"_s)))
                return false;
            env.remove(u"REELBRIEF_FAKE_RECORDER"_s);
            env.insert(u"PATH"_s, root.filePath(u"bin"_s) + u":"_s + env.value(u"PATH"_s));
            env.insert(u"XDG_DATA_HOME"_s, root.filePath(u"data"_s));
            env.insert(u"XDG_SESSION_TYPE"_s, u"x11"_s);
        }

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
    // What an exit code 0 of the fake CLI means (see fake_cli.h), and a file the mode needs.
    void setCliMode(const QString &mode, const QString &staleReport = {}) const
    {
        QFile file(QDir(cliDir).filePath(u"mode"_s));
        (void)file.open(QIODevice::WriteOnly | QIODevice::Truncate);
        file.write(mode.toUtf8());
        file.close();
        QFile stale(QDir(cliDir).filePath(u"stale-report"_s));
        (void)stale.open(QIODevice::WriteOnly | QIODevice::Truncate);
        stale.write(staleReport.toUtf8());
    }
    QString events() const { return tmp + u"/reelbrief-fake-recording.events.json"_s; }
    // Starts a recording and stops it again, then waits for the app to be idle.
    void recordAndWaitUntilIdle()
    {
        QCOMPARE(run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        QTRY_VERIFY_WITH_TIMEOUT(cliRan(), 10000);
        QTRY_COMPARE_WITH_TIMEOUT(status(), u"ok idle"_s, 10000);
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

    // A second instance on a socket of its own with the fake microphone at `fake`; true once it answers.
    bool startMicInstance(QProcess &instance, QProcessEnvironment &env, const QString &socketSuffix, const QString &fake)
    {
        env = m_env;
        env.insert(u"REELBRIEF_SOCKET"_s, m_socket + socketSuffix);
        env.insert(u"REELBRIEF_FAKE_MICROPHONE"_s, fake);
        instance.setProcessEnvironment(env);
        instance.start(binaryPath(), {});
        if (!instance.waitForStarted(5000))
            return false;
        QElapsedTimer waited;
        waited.start();
        while (waited.elapsed() < 10000) {
            if (runBinary({u"--status"_s}, env).out.trimmed() == u"ok idle")
                return true;
            QTest::qWait(50);
        }
        return false;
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
        QVERIFY2(r.exitCode == 0, qPrintable(u"exit %1: %2 %3"_s.arg(r.exitCode).arg(r.out, r.err)));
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
        // A plain second launch brings the panel of the running instance forward (a popup panel opens/closes) and exits 0.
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

    // The microphone is off for this app in Windows: Record does not start and --toggle says why (exit 1).
    void aBlockedMicrophoneIsAnErrorWithTheSentence()
    {
        QProcessEnvironment env = m_env;
        env.insert(u"REELBRIEF_SOCKET"_s, m_socket + u"-nomic"_s);
        env.insert(u"REELBRIEF_FAKE_MICROPHONE"_s, u"app"_s);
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
        QCOMPARE(r.out.trimmed(), u"error: Microphone access is off for ReelBrief. Turn it on in Windows Settings."_s);
        QCOMPARE(runBinary({u"--status"_s}, env).out.trimmed(), u"ok idle"_s);
        QCOMPARE(runBinary({u"--quit"_s}, env).exitCode, 0);
        QVERIFY(instance.waitForFinished(10000));
        // A failed Record says so in the panel or the tray, never on stderr.
        const QStringList lines = QString::fromLocal8Bit(instance.readAllStandardError()).split(u'\n', Qt::SkipEmptyParts);
        for (const QString &line : lines)
            QVERIFY2(line.trimmed() == u"pill-surface: window", qPrintable(lines.join(u" // "_s)));
    }

    // Windows has not been asked yet: the shortcut and --toggle never ask (there is no window to show the question
    // in): no recording, one error line with what to do, exit 1. The debugging commands show the state, and
    // --mic-request asks the way a click would.
    void aMicrophoneNotAskedYetIsAnErrorAndTheSocketNeverAsks()
    {
        QProcess instance;
        QProcessEnvironment env;
        QVERIFY(startMicInstance(instance, env, u"-promptmic"_s, u"prompt"_s));
        RunResult r = runBinary({u"--toggle"_s}, env);
        QCOMPARE(r.exitCode, 1);
        QCOMPARE(r.out.trimmed(),
                 u"error: ReelBrief needs your permission to use the microphone. Open ReelBrief and press Allow microphone."_s);
        QCOMPARE(runBinary({u"--status"_s}, env).out.trimmed(), u"ok idle"_s);
        QCOMPARE(runBinary({u"--mic-status"_s}, env).out.trimmed(), u"ok prompt rungs=0,0 settings=0 told=0"_s); // nothing was asked

        // Nothing can be asked in this fake, so the ladder ends in Windows Settings.
        r = runBinary({u"--mic-request"_s}, env);
        QCOMPARE(r.exitCode, 0);
        QVERIFY2(r.out.trimmed().startsWith(u"ok asking"), qPrintable(r.out));
        QElapsedTimer waited;
        waited.start();
        QString status;
        while (waited.elapsed() < 10000) {
            status = runBinary({u"--mic-status"_s}, env).out.trimmed();
            if (status == u"ok prompt rungs=1,1 settings=1 told=0")
                break;
            QTest::qWait(50);
        }
        QCOMPARE(status, u"ok prompt rungs=1,1 settings=1 told=0"_s);
        QCOMPARE(runBinary({u"--quit"_s}, env).exitCode, 0);
        QVERIFY(instance.waitForFinished(10000));
        const QStringList lines = QString::fromLocal8Bit(instance.readAllStandardError()).split(u'\n', Qt::SkipEmptyParts);
        for (const QString &line : lines)
            QVERIFY2(line.trimmed() == u"pill-surface: window", qPrintable(lines.join(u" // "_s)));
    }

    // The question gets a yes: the state follows without anyone looking at the panel.
    void aMicrophoneQuestionAnsweredYesMakesItAllowed()
    {
        QProcess instance;
        QProcessEnvironment env;
        QVERIFY(startMicInstance(instance, env, u"-yesmic"_s, u"prompt:allow"_s));
        QVERIFY(runBinary({u"--mic-request"_s}, env).out.trimmed().startsWith(u"ok asking"));
        QElapsedTimer waited;
        waited.start();
        QString status;
        while (waited.elapsed() < 10000) {
            status = runBinary({u"--mic-status"_s}, env).out.trimmed();
            if (status.startsWith(u"ok allowed"))
                break;
            QTest::qWait(50);
        }
        QVERIFY2(status.startsWith(u"ok allowed rungs=1,0 settings=0 "), qPrintable(status));
        QCOMPARE(runBinary({u"--quit"_s}, env).exitCode, 0);
        QVERIFY(instance.waitForFinished(10000));
    }

    // `--mic-probe` needs no running instance and prints one line of JSON.
    void theMicrophoneProbePrintsOneJsonLine()
    {
        const RunResult r = runBinary({u"--mic-probe"_s}, m_env);
        QCOMPARE(r.exitCode, 0);
        QCOMPARE(r.out.trimmed().count(u'\n'), 0);
        const QJsonDocument doc = QJsonDocument::fromJson(r.out.trimmed().toUtf8());
        QVERIFY2(doc.isObject(), qPrintable(r.out));
        QVERIFY(doc.object().contains(u"supported"_s));
#ifdef Q_OS_WIN
        for (const char *key : {"packaged", "appCapability", "deviceAccessInformation", "consentStore", "wasapi"})
            QVERIFY2(doc.object().contains(QLatin1StringView(key)), key);
#endif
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
        // The answer goes into a private folder of the app's own, fresh for this run, and gone with it.
        QCOMPARE(args.value(7), u"--receipt"_s);
        const QString receipt = args.value(8);
        // A fresh id of its own for this run, which the CLI stamps its session folder with.
        QCOMPARE(args.value(9), u"--job"_s);
        const QString jobId = args.value(10);
        QVERIFY2(QRegularExpression(u"^[A-Za-z0-9-]{1,64}$"_s).match(jobId).hasMatch(), qPrintable(jobId));
        QFile stamp(app.docs + u"/feedback/fake/.reelbrief-job"_s);
        QVERIFY(stamp.open(QIODevice::ReadOnly));
        QCOMPARE(stamp.readAll(), jobId.toUtf8());
        QVERIFY2(QFileInfo(receipt).absolutePath().startsWith(app.tmp + u"/"_s), qPrintable(receipt));
        QVERIFY(!QFileInfo::exists(app.cliDir + u"/receipt-existed"_s));
        QVERIFY(!QFileInfo::exists(QFileInfo(receipt).absolutePath()));
#ifndef Q_OS_WIN
        QFile perms(app.cliDir + u"/receipt-dir-perms"_s);
        QVERIFY(perms.open(QIODevice::ReadOnly));
        QCOMPARE(perms.readAll().trimmed().toUInt(nullptr, 8) & 077, 0u); // nobody else can enter it
#endif
        QVERIFY(!args.contains(u"--keep-video"));
        QVERIFY(!args.contains(u"--keep-copy"));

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

    void briefPlusVideoKeepsAVerifiedCopyWithTheNotesAndOnlyThenDeletesTheRecording()
    {
        BriefApp app;
        QVERIFY(app.start(1));
        app.makeRecording();
        app.setCliBehaviour(0, false);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        app.run({u"--toggle"_s});
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
        const QStringList args = app.cliArgs();
        QVERIFY(args.contains(u"--keep-video"));
        QVERIFY(args.contains(u"--keep-copy")); // the CLI copies; the app deletes
        // The copy is in the notes folder of this run and holds the recording's bytes ...
        QFile kept(app.docs + u"/feedback/fake/reelbrief-fake-recording.mp4"_s);
        QVERIFY(kept.open(QIODevice::ReadOnly));
        QCOMPARE(kept.readAll(), QByteArray("not really an mp4"));
        // ... so the original is not left behind, nor its flags.
        QVERIFY(!QFileInfo::exists(app.recording()));
        QVERIFY(!QFileInfo::exists(app.events()));
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(), u"ok "_s + app.docs + u"/feedback/fake/FEEDBACK.md"_s);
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

    void aReceiptThatDoesNotCheckOutKeepsTheRecording_data()
    {
        QTest::addColumn<int>("appMode");
        QTest::addColumn<QString>("cliMode");
        QTest::addColumn<bool>("notesAreTrusted");
        // Nothing about the notes can be trusted ...
        QTest::newRow("exit 0 and no receipt") << 0 << u"noreceipt"_s << false;
        QTest::newRow("exit 0 and no receipt, with video") << 1 << u"noreceipt"_s << false;
        QTest::newRow("a receipt that is not JSON") << 0 << u"badjson"_s << false;
        QTest::newRow("an old receipt (version 1, no job)") << 0 << u"version1"_s << false;
        QTest::newRow("an old receipt (version 1, no job), with video") << 1 << u"version1"_s << false;
        QTest::newRow("a receipt for another job") << 0 << u"wrongjob"_s << false;
        QTest::newRow("a session without its job file") << 0 << u"nojobfile"_s << false;
        QTest::newRow("a session without its job file, with video") << 1 << u"nojobfile"_s << false;
        QTest::newRow("another run's session, with this run's job and recording echoed") << 0 << u"otherjob"_s << false;
        QTest::newRow("another run's session, with this run's job and recording echoed, with video") << 1 << u"otherjob"_s << false;
        QTest::newRow("an empty FEEDBACK.md") << 0 << u"emptyreport"_s << false;
        QTest::newRow("a receipt for another recording") << 0 << u"otherinput"_s << false;
        QTest::newRow("a receipt for another recording, with video") << 1 << u"otherinput"_s << false;
        // ... or only the kept video cannot.
        QTest::newRow("a kept video of the same length but other bytes") << 1 << u"keptshort"_s << true;
        QTest::newRow("a kept video outside the session folder") << 1 << u"keptoutside"_s << true;
        QTest::newRow("an empty kept video") << 1 << u"keptempty"_s << true;
        QTest::newRow("the recording itself as the kept video") << 1 << u"keptsame"_s << true;
    }

    void aReceiptThatDoesNotCheckOutKeepsTheRecording()
    {
        QFETCH(int, appMode);
        QFETCH(QString, cliMode);
        QFETCH(bool, notesAreTrusted);
        BriefApp app;
        QVERIFY(app.start(appMode));
        app.makeRecording();
        app.setCliBehaviour(0, false);
        app.setCliMode(cliMode);
        app.recordAndWaitUntilIdle();
        // The CLI said all is well, but the recording and its flags stay, untouched ...
        QVERIFY(QFileInfo::exists(app.recording()));
        QVERIFY(QFileInfo::exists(app.events()));
        QFile recording(app.recording());
        QVERIFY(recording.open(QIODevice::ReadOnly));
        QCOMPARE(recording.readAll(), QByteArray("not really an mp4"));
        // ... and --last says where the thing the user should open is.
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(),
                 u"ok "_s + (notesAreTrusted ? app.docs + u"/feedback/fake/FEEDBACK.md"_s : app.recording()));
    }

    void anOldReportIsNotTakenForTheNewOne_data()
    {
        QTest::addColumn<bool>("viaLatest");
        QTest::newRow("an earlier session") << false;
#ifndef Q_OS_WIN
        QTest::newRow("the latest link") << true;
#endif
    }

    void anOldReportIsNotTakenForTheNewOne()
    {
        QFETCH(bool, viaLatest);
        BriefApp app;
        QVERIFY(app.start(0));
        app.makeRecording();
        app.setCliBehaviour(0, false);
        // A brief from an earlier day, which the CLI (wrongly) reports again.
        const QString old = app.docs + u"/feedback/old/FEEDBACK.md"_s;
        QVERIFY(QDir().mkpath(QFileInfo(old).absolutePath()));
        QFile oldReport(old);
        QVERIFY(oldReport.open(QIODevice::WriteOnly));
        oldReport.write("# old brief\n");
        QVERIFY(oldReport.setFileTime(QDateTime::currentDateTime().addDays(-3), QFileDevice::FileModificationTime));
        oldReport.close();
        QString reported = old;
        if (viaLatest) {
            QVERIFY(QFile::link(app.docs + u"/feedback/old"_s, app.docs + u"/feedback/latest"_s));
            reported = app.docs + u"/feedback/latest/FEEDBACK.md"_s;
        }
        app.setCliMode(u"stale"_s, reported);
        app.recordAndWaitUntilIdle();
        QVERIFY(QFileInfo::exists(app.recording()));
        QVERIFY(QFileInfo::exists(app.events()));
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(), u"ok "_s + app.recording()); // not the old brief
    }

    void quitWhileTheNotesAreBeingMadeStopsTheNotesTool()
    {
#ifdef Q_OS_WIN
        QSKIP("process groups are Unix");
#else
        BriefApp app;
        QVERIFY(app.start(0));
        app.makeRecording();
        app.setCliBehaviour(0, false);
        app.setCliMode(u"hang"_s); // ignores SIGTERM, and so does the child it starts
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        const auto pidOf = [&](const QString &name) {
            QFile file(QDir(app.cliDir).filePath(name));
            return file.open(QIODevice::ReadOnly) ? file.readAll().trimmed().toLongLong() : 0;
        };
        QTRY_VERIFY_WITH_TIMEOUT(pidOf(u"cli.pid"_s) > 1 && pidOf(u"child.pid"_s) > 1, 10000);
        const qint64 cli = pidOf(u"cli.pid"_s), child = pidOf(u"child.pid"_s);
        QCOMPARE(app.status(), u"ok processing"_s);
        QVERIFY(!processIsGone(cli) && !processIsGone(child));

        QElapsedTimer timer;
        timer.start();
        QCOMPARE(app.run({u"--quit"_s}).out.trimmed(), u"ok"_s);
        // The app does not wait for the wedged CLI: it is stopped (SIGTERM, then SIGKILL) and the app leaves.
        QVERIFY(app.process.waitForFinished(20000));
        QVERIFY2(timer.elapsed() < 15000, qPrintable(QString::number(timer.elapsed())));
        QCOMPARE(app.process.exitStatus(), QProcess::NormalExit);
        QCOMPARE(app.process.exitCode(), 0);
        QTRY_VERIFY_WITH_TIMEOUT(processIsGone(cli), 5000);
        QTRY_VERIFY_WITH_TIMEOUT(processIsGone(child), 5000);
        // Nothing was made, so nothing is lost.
        QVERIFY(QFileInfo::exists(app.recording()));
        QVERIFY(QFileInfo::exists(app.events()));
#endif
    }

    // Brief and Brief + Video: the CLI is done and the receipt check is parked. Quit must not wait for it, and
    // nothing may be deleted on the way out.
    void quitWhileTheReceiptIsBeingCheckedLeavesTheRecordingAndDoesNotWait_data()
    {
        QTest::addColumn<int>("appMode");
        QTest::newRow("brief") << 0;
        QTest::newRow("brief + video") << 1;
    }

    void quitWhileTheReceiptIsBeingCheckedLeavesTheRecordingAndDoesNotWait()
    {
        QFETCH(int, appMode);
        BriefApp app;
        app.holdVerification = true;
        QVERIFY(app.start(appMode));
        app.makeRecording();
        app.setCliBehaviour(0, false);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(app.verifyHold() + u".reached"_s), 10000);
        QCOMPARE(app.status(), u"ok processing"_s);

        QElapsedTimer timer;
        timer.start();
        QCOMPARE(app.run({u"--quit"_s}).out.trimmed(), u"ok"_s);
        QVERIFY(app.process.waitForFinished(8000));
        QVERIFY2(timer.elapsed() < 6000, qPrintable(QString::number(timer.elapsed())));
        QCOMPARE(app.process.exitStatus(), QProcess::NormalExit);
        QCOMPARE(app.process.exitCode(), 0);
        // The recording and its flags are exactly as they were, though the notes themselves were made.
        QFile recording(app.recording());
        QVERIFY(recording.open(QIODevice::ReadOnly));
        QCOMPARE(recording.readAll(), QByteArray("not really an mp4"));
        QVERIFY(QFileInfo::exists(app.events()));
        QVERIFY(QFileInfo::exists(app.docs + u"/feedback/fake/FEEDBACK.md"_s));
    }

    void aReceiptThatNamesAnotherRunsSessionKeepsTheArtifactsOfBothRuns()
    {
        BriefApp app;
        QVERIFY(app.start(1));
        app.makeRecording();
        app.setCliBehaviour(0, false);
        app.setCliMode(u"otherjob"_s);
        app.recordAndWaitUntilIdle();
        const QString jobId = app.cliArgs().value(10);
        QVERIFY(!jobId.isEmpty());
        // Our recording and flags stay ...
        QFile recording(app.recording());
        QVERIFY(recording.open(QIODevice::ReadOnly));
        QCOMPARE(recording.readAll(), QByteArray("not really an mp4"));
        QVERIFY(QFileInfo::exists(app.events()));
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(), u"ok "_s + app.recording());
        // ... and so do both sessions with everything in them: ours, and the other run's.
        for (const QString &name : {u"fake"_s, u"fake-2"_s}) {
            const QString session = app.docs + u"/feedback/"_s + name;
            QVERIFY2(QFileInfo(session + u"/FEEDBACK.md"_s).size() > 0, qPrintable(name));
            QVERIFY2(QFileInfo(session + u"/reelbrief-fake-recording.mp4"_s).size() > 0, qPrintable(name));
            QFile stamp(session + u"/.reelbrief-job"_s);
            QVERIFY(stamp.open(QIODevice::ReadOnly));
            QCOMPARE(stamp.readAll(), name == u"fake"_s ? jobId.toUtf8() : QByteArray("another-job-id"));
        }
    }

    void everyRunGetsItsOwnJobId()
    {
        BriefApp app;
        QVERIFY(app.start(0));
        app.makeRecording();
        app.setCliBehaviour(0, false);
        app.recordAndWaitUntilIdle();
        const QString first = app.cliArgs().value(10);
        QVERIFY(!first.isEmpty());
        app.makeRecording();
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        QTRY_VERIFY_WITH_TIMEOUT(!app.cliArgs().value(10).isEmpty() && app.cliArgs().value(10) != first, 10000);
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
    }

    void theRecordingNameStaysClaimedWhileTheNotesAreMade()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#else
        if (QStandardPaths::findExecutable(u"ffmpeg"_s).isEmpty() || QStandardPaths::findExecutable(u"sh"_s).isEmpty())
            QSKIP("needs ffmpeg and sh");
        BriefApp app;
        app.standInRecorder = true;
        QVERIFY(app.start(0));
        app.setCliBehaviour(0, /*hold*/ true);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok starting"_s);
        QTRY_VERIFY_WITH_TIMEOUT(app.status().startsWith(u"ok recording"), 15000);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok processing"_s, 20000);
        // The notes are being made from the .mp4; its name is still the recording's own, so a second instance
        // starting in the same second gets another one and the first cannot delete the second's file.
        const QStringList meanwhile = QDir(app.recordings()).entryList(QDir::Files, QDir::Name);
        QVERIFY2(meanwhile.size() == 3, qPrintable(meanwhile.join(u", "_s))); // plus its events.json
        QVERIFY(meanwhile.filter(QRegularExpression(uR"(\.reserved$)"_s)).size() == 1);
        QVERIFY(meanwhile.filter(QRegularExpression(uR"(\.mp4$)"_s)).size() == 1);

        app.setHold(false);
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
        // Done: the recording is deleted and its name given back.
        QCOMPARE(QDir(app.recordings()).entryList(QDir::Files), QStringList());
#endif
    }

    void aSymlinkFollowedByDotDotIsCheckedWhereItReallyLeads()
    {
#ifdef Q_OS_WIN
        QSKIP("Unix sockets only");
#endif
        // dir/link -> dir/shared/pub, so `dir/link/..` is dir/shared (everybody can write there) although the
        // text `dir/link/..` looks like dir itself (private).
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QVERIFY(QDir(dir.path()).mkpath(u"shared/pub"_s));
        QVERIFY(QFile::setPermissions(dir.path() + u"/shared"_s, everyoneCanWrite()));
        QVERIFY(QFile::setPermissions(dir.path() + u"/shared/pub"_s, everyoneCanWrite()));
        QVERIFY(QFile::link(dir.path() + u"/shared/pub"_s, dir.path() + u"/link"_s));
        const QProcessEnvironment env = isolatedEnvironment(dir.path() + u"/link/../reelbrief.sock"_s);

        Instance instance(env);
        QVERIFY(instance.saysOnStderr(u"private folder"_s));
        QVERIFY(!QFileInfo::exists(dir.path() + u"/shared/reelbrief.sock"_s));
        QVERIFY(!QFileInfo::exists(dir.path() + u"/reelbrief.sock"_s));
        const RunResult r = runBinary({u"--status"_s}, env);
        QCOMPARE(r.exitCode, 1);
        QVERIFY2(r.err.contains(u"private folder"), qPrintable(r.err));
    }

    void videoModeMovesTheRecordingIntoTheVideosFolder()
    {
        BriefApp app;
        QVERIFY(app.start(2));
        app.makeRecording();
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok recording"_s);
        QCOMPARE(app.run({u"--toggle"_s}).out.trimmed(), u"ok stopped"_s);
        QTRY_COMPARE_WITH_TIMEOUT(app.status(), u"ok idle"_s, 10000);
        QVERIFY(!QFileInfo::exists(app.recording()));
        const QStringList videos = QDir(app.videos).entryList({u"*.mp4"_s}, QDir::Files);
        QCOMPARE(videos.size(), 1);
        QVERIFY2(QRegularExpression(uR"(^ReelBrief_\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.mp4$)"_s).match(videos.constFirst()).hasMatch(),
                 qPrintable(videos.constFirst()));
        QFile moved(QDir(app.videos).filePath(videos.constFirst()));
        QVERIFY(moved.open(QIODevice::ReadOnly));
        QCOMPARE(moved.readAll(), QByteArray("not really an mp4"));
        QCOMPARE(app.run({u"--last"_s}).out.trimmed(), u"ok "_s + moved.fileName());
        // Video mode with subtitles enabled runs `reelbrief-cli subtitles` (no brief/feedback folder).
        QTRY_VERIFY_WITH_TIMEOUT(app.cliRan(), 10000);
        QCOMPARE(app.cliArgs().value(0), u"subtitles"_s);
        QVERIFY(!QFileInfo::exists(QDir(app.docs).filePath(u"feedback"_s)));
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(QDir(app.videos).filePath(QFileInfo(moved).completeBaseName() + u".srt"_s)), 10000);
    }

    void aTerminationSignalWhileRecordingSavesTheRecording()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#else
        if (QStandardPaths::findExecutable(u"ffmpeg"_s).isEmpty() || QStandardPaths::findExecutable(u"sh"_s).isEmpty())
            QSKIP("needs ffmpeg and sh");
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QVERIFY(writeStandInGsr(dir.path() + u"/bin"_s));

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
