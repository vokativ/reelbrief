// Socket round trip against the real binary: `reelbrief-desktop --toggle/--flag/...` talking to a
// running instance, and the one-line stderr contract (`pill-surface: ...`).
#include "process_helpers.h"

#include <QFileInfo>
#include <QRegularExpression>
#include <QTemporaryDir>

using namespace Qt::StringLiterals;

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

    void cleanupTestCase()
    {
        if (m_instance.state() != QProcess::NotRunning) {
            m_instance.kill();
            m_instance.waitForFinished();
        }
    }
};

QTEST_GUILESS_MAIN(ControlTests)
#include "control_tests.moc"
