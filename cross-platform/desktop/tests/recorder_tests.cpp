// The recorder's pure parts: the gpu-screen-recorder and ffmpeg command lines for every switch combination,
// the first-frame file, monitor picking, file naming. And the Linux recorder's lifecycle against a stand-in
// gpu-screen-recorder script and the real ffmpeg. No screen is touched.
#include "recorder.h"
#include "screencastportal.h"
#include "waylandwindowrecorder.h"

#include <QDir>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtTest>

#include <memory>

using namespace Qt::StringLiterals;
using recorder::GsrCapture;

namespace {
// Positions of the audio sources on the command line, in order.
QStringList audioSources(const QStringList &args)
{
    QStringList sources;
    for (int i = 0; i + 1 < args.size(); ++i)
        if (args.at(i) == u"-a")
            sources << args.at(i + 1);
    return sources;
}
} // namespace

class RecorderTests : public QObject {
    Q_OBJECT

    // A stand-in `gpu-screen-recorder` first on PATH: writes a small real .mkv, then the first-frame file, and
    // finishes on SIGINT like the real one. FAKE_GSR_GARBAGE=1 writes sound only (a readable file without picture)
    // and FAKE_GSR_UNREADABLE=1 something no tool can read instead;
    // FAKE_GSR_TS=none / bad writes no first-frame file / a broken one; FAKE_GSR_DIE=1 exits at once with 1;
    // FAKE_GSR_MARK=<file> is created when the capture is written; FAKE_GSR_COUNT=<file> gets a line per run.
    QTemporaryDir m_fake;
    QByteArray m_oldPath;
    QString m_recordings;

    bool setUpFakeGsr()
    {
        if (QStandardPaths::findExecutable(u"ffmpeg"_s).isEmpty() || QStandardPaths::findExecutable(u"sh"_s).isEmpty())
            return false;
        if (!m_fake.isValid() || !QDir(m_fake.path()).mkpath(u"bin"_s))
            return false;
        QFile script(m_fake.path() + u"/bin/gpu-screen-recorder"_s);
        if (!script.open(QIODevice::WriteOnly))
            return false;
        script.write(R"(#!/bin/sh
if [ "$1" = "--list-monitors" ]; then echo "DP-1|64x48"; exit 0; fi
if [ -n "$FAKE_GSR_COUNT" ]; then echo "run $@" >> "$FAKE_GSR_COUNT"; fi
if [ -n "$FAKE_GSR_ARGS" ]; then echo "$@" > "$FAKE_GSR_ARGS"; fi
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "-o" ]; then out="$2"; fi
  shift
done
if [ -n "$FAKE_GSR_UNREADABLE" ]; then
  echo "not a video" > "$out"
elif [ -n "$FAKE_GSR_GARBAGE" ]; then
  ffmpeg -y -loglevel error -f lavfi -i sine=frequency=440 -t 0.3 -c:a aac "$out" </dev/null || exit 1
else
  ffmpeg -y -loglevel error -f lavfi -i testsrc=size=64x48:rate=30 -f lavfi -i sine=frequency=440 -t 0.3 \
    -c:v mpeg4 -c:a aac "$out" </dev/null || exit 1
fi
case "$FAKE_GSR_TS" in
  none) ;;
  bad) printf 'monotonic_microsec\trealtime_microsec\n1000\n' > "$out.ts" ;;
  *) printf 'monotonic_microsec\trealtime_microsec\n1000\t1796685359045806\n' > "$out.ts" ;;
esac
if [ -n "$FAKE_GSR_MARK" ]; then echo done > "$FAKE_GSR_MARK"; fi
if [ -n "$FAKE_GSR_DIE" ]; then exit 1; fi
trap 'exit 0' INT TERM
while :; do sleep 0.05; done
)");
        script.close();
        QFile::setPermissions(script.fileName(), QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);

        m_oldPath = qgetenv("PATH");
        qputenv("PATH", (m_fake.path() + u"/bin:"_s).toLocal8Bit() + m_oldPath);
        qputenv("XDG_DATA_HOME", (m_fake.path() + u"/data"_s).toLocal8Bit());
        qputenv("XDG_SESSION_TYPE", "x11");
        qputenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent");
        qunsetenv("REELBRIEF_FAKE_RECORDER");
        qunsetenv("REELBRIEF_GSR_CAPTURE");
        qunsetenv("FAKE_GSR_GARBAGE");
        qunsetenv("FAKE_GSR_UNREADABLE");
        qunsetenv("FAKE_GSR_COUNT");
        qunsetenv("FAKE_GSR_ARGS");
        qunsetenv("FAKE_GSR_TS");
        qunsetenv("FAKE_GSR_DIE");
        qunsetenv("FAKE_GSR_MARK");
        m_recordings = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation) + u"/recordings"_s;
        QDir(m_recordings).removeRecursively(); // each test starts with an empty folder
        return true;
    }

    // The .mkv.ts files exist once the stand-in has "captured" its first frame.
    bool waitForFirstFrames(int count)
    {
        QElapsedTimer waited;
        waited.start();
        while (waited.elapsed() < 15000) {
            if (QDir(m_recordings).entryList({u"*.mkv.ts"_s}).size() >= count)
                return true;
            QTest::qWait(1);
        }
        return false;
    }

    QStringList filesInRecordings() const { return QDir(m_recordings).entryList(QDir::Files, QDir::Name); }

    // A stand-in `ffprobe` first on PATH that runs `body` (shell); cleanup() restores PATH. Call it after setUpFakeGsr().
    bool putFakeFfprobe(const QString &body)
    {
        if (QStandardPaths::findExecutable(u"sh"_s).isEmpty() || !m_fake.isValid() || !QDir(m_fake.path()).mkpath(u"probe"_s))
            return false;
        QFile script(m_fake.path() + u"/probe/ffprobe"_s);
        if (!script.open(QIODevice::WriteOnly | QIODevice::Truncate))
            return false;
        script.write("#!/bin/sh\n" + body.toUtf8() + "\n");
        script.close();
        if (!QFile::setPermissions(script.fileName(), QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner))
            return false;
        const QByteArray prefix = (m_fake.path() + u"/probe:"_s).toLocal8Bit();
        if (m_oldPath.isNull())
            m_oldPath = qgetenv("PATH");
        if (!qgetenv("PATH").startsWith(prefix))
            qputenv("PATH", prefix + qgetenv("PATH"));
        return true;
    }

private slots:
    void cleanup()
    {
        if (!m_oldPath.isNull())
            qputenv("PATH", m_oldPath);
        qunsetenv("FAKE_GSR_GARBAGE");
        qunsetenv("FAKE_GSR_UNREADABLE");
        qunsetenv("FAKE_GSR_COUNT");
        qunsetenv("FAKE_GSR_ARGS");
        qunsetenv("FAKE_GSR_TS");
        qunsetenv("FAKE_GSR_DIE");
        qunsetenv("FAKE_GSR_MARK");
        qputenv("REELBRIEF_FAKE_RECORDER", "1");
    }
    void portalCommandLine_data()
    {
        QTest::addColumn<bool>("mic");
        QTest::addColumn<bool>("system");
        QTest::addColumn<QStringList>("audio");
        QTest::newRow("both") << true << true << QStringList{u"default_input"_s, u"default_output"_s};
        QTest::newRow("microphone only") << true << false << QStringList{u"default_input"_s};
        QTest::newRow("computer sound only") << false << true << QStringList{u"default_output"_s};
        QTest::newRow("silent") << false << false << QStringList{};
    }

    void portalCommandLine()
    {
        QFETCH(bool, mic);
        QFETCH(bool, system);
        QFETCH(QStringList, audio);
        const QStringList args = recorder::gsrArguments({{mic, system}, u"/state/gsr_restore_token"_s, u"/tmp/r.mkv"_s, {}});
        // Silent restore of the share-picker choice, in ReelBrief's own state directory.
        QCOMPARE(args.mid(0, 6), (QStringList{u"-w"_s, u"portal"_s, u"-restore-portal-session"_s, u"yes"_s,
                                              u"-portal-session-token-filepath"_s, u"/state/gsr_restore_token"_s}));
        QCOMPARE(audioSources(args), audio); // one `-a` per switch, microphone first
        // Everything else is fixed: 30 fps CFR H.264, first-frame timestamp, output last.
        for (const QStringList &pair : {QStringList{u"-f"_s, u"30"_s}, QStringList{u"-k"_s, u"h264"_s},
                                        QStringList{u"-fm"_s, u"cfr"_s}, QStringList{u"-q"_s, u"medium"_s},
                                        QStringList{u"-write-first-frame-ts"_s, u"yes"_s}}) {
            const int i = int(args.indexOf(pair.at(0)));
            QVERIFY2(i >= 0 && args.value(i + 1) == pair.at(1), qPrintable(pair.join(u' ')));
        }
        QCOMPARE(args.mid(args.size() - 2), (QStringList{u"-o"_s, u"/tmp/r.mkv"_s}));
        // Mixing would defeat "notes use the microphone only": a merged source must never appear.
        for (const QString &source : audioSources(args))
            QVERIFY(!source.contains(u'|'));
    }

    void monitorCommandLine()
    {
        const QStringList args = recorder::gsrArguments({{true, true}, u"/state/token"_s, u"/tmp/r.mkv"_s, u"DP-1"_s});
        QCOMPARE(args.mid(0, 2), (QStringList{u"-w"_s, u"DP-1"_s}));
        QVERIFY(!args.contains(u"portal"_s));
        QVERIFY(!args.contains(u"-portal-session-token-filepath"_s)); // nothing to restore for a monitor
        QCOMPARE(audioSources(args), (QStringList{u"default_input"_s, u"default_output"_s}));
        QCOMPARE(args.mid(args.size() - 2), (QStringList{u"-o"_s, u"/tmp/r.mkv"_s}));
    }

    void remuxTitlesTheTracksInFileOrder()
    {
        QStringList args = recorder::remuxArguments(u"in.mkv"_s, u"out.mp4"_s, {true, true});
        QCOMPARE(args.mid(args.indexOf(u"-i"_s), 2), (QStringList{u"-i"_s, u"in.mkv"_s}));
        const auto has = [&](const QString &key, const QString &value) {
            for (int i = 0; i + 1 < args.size(); ++i)
                if (args.at(i) == key && args.at(i + 1) == value)
                    return true;
            return false;
        };
        QVERIFY(has(u"-map"_s, u"0"_s));
        QVERIFY(has(u"-c"_s, u"copy"_s)); // no re-encode
        // Both title and handler name: the MP4 muxer keeps only the handler name.
        QVERIFY(has(u"-metadata:s:a:0"_s, u"title=Microphone"_s));
        QVERIFY(has(u"-metadata:s:a:0"_s, u"handler_name=Microphone"_s));
        QVERIFY(has(u"-metadata:s:a:1"_s, u"title=Computer sound"_s));
        QVERIFY(has(u"-metadata:s:a:1"_s, u"handler_name=Computer sound"_s));
        QVERIFY(has(u"-disposition:a:0"_s, u"default"_s));
        QVERIFY(has(u"-disposition:a:1"_s, u"0"_s));
        QCOMPARE(args.last(), u"out.mp4"_s);

        // Computer sound alone is track 0 and the one players start with.
        args = recorder::remuxArguments(u"in.mkv"_s, u"out.mp4"_s, {false, true});
        QVERIFY(has(u"-metadata:s:a:0"_s, u"title=Computer sound"_s));
        QVERIFY(has(u"-disposition:a:0"_s, u"default"_s));
        QVERIFY(!has(u"-metadata:s:a:1"_s, u"title=Microphone"_s));

        // Microphone alone: one track, no second one.
        args = recorder::remuxArguments(u"in.mkv"_s, u"out.mp4"_s, {true, false});
        QVERIFY(has(u"-metadata:s:a:0"_s, u"title=Microphone"_s));
        QVERIFY(!args.contains(u"-metadata:s:a:1"_s));

        // No sound: nothing to title.
        args = recorder::remuxArguments(u"in.mkv"_s, u"out.mp4"_s, {false, false});
        for (const QString &arg : args)
            QVERIFY2(!arg.startsWith(u"-metadata") && !arg.startsWith(u"-disposition"), qPrintable(arg));
    }

    void trackTitles()
    {
        QCOMPARE(recorder::audioTrackTitles({true, true}), (QStringList{u"Microphone"_s, u"Computer sound"_s}));
        QCOMPARE(recorder::audioTrackTitles({false, true}), (QStringList{u"Computer sound"_s}));
        QCOMPARE(recorder::audioTrackTitles({true, false}), (QStringList{u"Microphone"_s}));
        QVERIFY(recorder::audioTrackTitles({false, false}).isEmpty());
    }

    void firstFrameTimestamp()
    {
        // What gpu-screen-recorder writes: a header, then "<monotonic us> <realtime us>" separated by a tab.
        // The result is the wall clock of the first frame, in ms.
        const QByteArray header = "monotonic_microsec\trealtime_microsec\n";
        QCOMPARE(recorder::parseFirstFrameTs(header + "342080629479\t1796685359045806\n"), std::optional<qint64>(1796685359045));
        QCOMPARE(recorder::parseFirstFrameTs("12345678 1765190000123456\n"), std::optional<qint64>(1765190000123));
        // Header only, or the numbers line still being written, does not count.
        QVERIFY(!recorder::parseFirstFrameTs(header).has_value());
        QVERIFY(!recorder::parseFirstFrameTs(header + "342080629479\t17961").has_value());
        QVERIFY(!recorder::parseFirstFrameTs("12345678\n").has_value());
        QVERIFY(!recorder::parseFirstFrameTs("").has_value());
        QVERIFY(!recorder::parseFirstFrameTs("abc def\n").has_value());
    }

    void monitorPicking()
    {
        const QByteArray json = R"([{"name":"HDMI-A-1","focused":false},{"name":"eDP-1","focused":true}])";
        QCOMPARE(recorder::monitorFromHyprctl(json), u"eDP-1"_s);
        QCOMPARE(recorder::monitorFromHyprctl(R"([{"name":"DP-2","focused":false},{"name":"DP-1","focused":false}])"), u"DP-2"_s);
        QVERIFY(recorder::monitorFromHyprctl("[]").isEmpty());
        QVERIFY(recorder::monitorFromHyprctl("not json").isEmpty());
        QCOMPARE(recorder::firstMonitorFromGsrList(u"DP-1|3840x2160\nHDMI-A-1|1920x1080\n"_s), u"DP-1"_s);
        QVERIFY(recorder::firstMonitorFromGsrList(QString()).isEmpty());
    }

    void captureTargetFollowsTheSession_data()
    {
        QTest::addColumn<QString>("captureOverride");
        QTest::addColumn<QString>("session");
        QTest::addColumn<bool>("waylandDisplay");
        QTest::addColumn<bool>("x11Display");
        QTest::addColumn<int>("mode");
        const int portal = int(recorder::CaptureMode::Portal), screen = int(recorder::CaptureMode::Screen),
                  monitor = int(recorder::CaptureMode::Monitor);
        QTest::newRow("wayland") << QString() << u"wayland"_s << true << false << portal;
        QTest::newRow("wayland with xwayland") << QString() << u"wayland"_s << true << true << portal;
        // gpu-screen-recorder refuses the portal on X11: Record would fail on every X11 session.
        QTest::newRow("x11") << QString() << u"x11"_s << false << true << screen;
        QTest::newRow("x11 session type wins") << QString() << u"X11"_s << true << true << screen;
        QTest::newRow("no session type, only X") << QString() << QString() << false << true << screen;
        QTest::newRow("tty over ssh with X") << QString() << u"tty"_s << false << true << screen;
        QTest::newRow("no session type, wayland display") << QString() << QString() << true << true << portal;
        QTest::newRow("nothing known") << QString() << QString() << false << false << portal;
        QTest::newRow("unattended override, wayland") << u"monitor"_s << u"wayland"_s << true << false << monitor;
        QTest::newRow("unattended override, x11") << u"monitor"_s << u"x11"_s << false << true << monitor;
    }

    void captureTargetFollowsTheSession()
    {
        QFETCH(QString, captureOverride);
        QFETCH(QString, session);
        QFETCH(bool, waylandDisplay);
        QFETCH(bool, x11Display);
        QFETCH(int, mode);
        QCOMPARE(int(recorder::captureMode(captureOverride, session, waylandDisplay, x11Display)), mode);
    }

    void x11CapturesTheScreenNotThePortal()
    {
        const QStringList args = recorder::gsrArguments({{true, true}, u"/state/token"_s, u"/tmp/r.mkv"_s, u"screen"_s});
        QCOMPARE(args.mid(0, 2), (QStringList{u"-w"_s, u"screen"_s}));
        QVERIFY(!args.contains(u"portal"_s));
        QVERIFY(!args.contains(u"-portal-session-token-filepath"_s));
    }

    void remuxNeverOverwrites()
    {
        const QStringList args = recorder::remuxArguments(u"in.mkv"_s, u"out.mp4"_s, {true, true});
        QVERIFY(args.contains(u"-n"_s));
        QVERIFY(!args.contains(u"-y"_s));
    }

    void reservedNamesNeverCollide()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString base = u"reelbrief-20260101-000000"_s;
        // Two recordings starting in the same second (two instances sharing the folder) get different names.
        const QString a = recorder::reserveRecordingStem(dir.path(), base);
        const QString b = recorder::reserveRecordingStem(dir.path(), base);
        QVERIFY(!a.isEmpty() && !b.isEmpty());
        QVERIFY(a != b);
        QVERIFY(QFile::exists(a + recorder::kReservationSuffix));
        QVERIFY(QFile::exists(b + recorder::kReservationSuffix));

        // A finished recording keeps its name after its claim is released: nothing is ever written over it.
        QFile finished(a + u".mp4"_s);
        QVERIFY(finished.open(QIODevice::WriteOnly));
        finished.write("kept");
        finished.close();
        QVERIFY(QFile::remove(a + recorder::kReservationSuffix));
        const QString c = recorder::reserveRecordingStem(dir.path(), base);
        QVERIFY(c != a && c != b);
        QFile again(a + u".mp4"_s);
        QVERIFY(again.open(QIODevice::ReadOnly));
        QCOMPARE(again.readAll(), QByteArray("kept"));

        // A raw file that was kept after a failed remux holds its name as well.
        QVERIFY(QFile::remove(c + recorder::kReservationSuffix));
        QFile raw(c + u".mkv"_s);
        QVERIFY(raw.open(QIODevice::WriteOnly));
        raw.close();
        const QString d = recorder::reserveRecordingStem(dir.path(), base);
        QVERIFY(d != a && d != b && d != c);

        QVERIFY(recorder::reserveRecordingStem(dir.path() + u"/missing/folder"_s, base).isEmpty());
    }

    void stoppingRightAfterTheFirstFrameKeepsTheRecording()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr())
            QSKIP("needs ffmpeg and sh");
        qputenv("FAKE_GSR_ARGS", (m_fake.path() + u"/args.txt"_s).toLocal8Bit());
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false;
        RecordingResult result;
        connect(rec.get(), &Recorder::finished, this, [&](const RecordingResult &r) { result = r; done = true; });
        connect(rec.get(), &Recorder::failed, this, [&](const QString &) { done = true; });
        rec->start({true, false});
        QVERIFY(waitForFirstFrames(1));
        // Stop at once: the 50 ms first-frame poll may not have seen the file yet. The frames still count.
        rec->stop();
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        QVERIFY2(result.ok, qPrintable(result.error));
        QVERIFY(result.filePath.endsWith(u".mp4"));
        QVERIFY(QFileInfo(result.filePath).size() > 0);
        QVERIFY(result.startEpochMs > 0);
        // Only the finished file is left: no raw file, no partial mp4, and no claim once the caller is done.
        rec->releaseRecording();
        QCOMPARE(filesInRecordings(), QStringList{QFileInfo(result.filePath).fileName()});
        // X11: the screen, never the portal (gpu-screen-recorder refuses it there).
        QFile args(m_fake.path() + u"/args.txt"_s);
        QVERIFY(args.open(QIODevice::ReadOnly));
        QVERIFY(args.readAll().startsWith("-w screen "));
    }

    void twoRecordersAtOnceNeverShareAFile()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr())
            QSKIP("needs ffmpeg and sh");
        // Two instances sharing the recordings folder, started in the same second.
        std::unique_ptr<Recorder> a(createRecorder(nullptr)), b(createRecorder(nullptr));
        RecordingResult resultA, resultB;
        bool doneA = false, doneB = false;
        connect(a.get(), &Recorder::finished, this, [&](const RecordingResult &r) { resultA = r; doneA = true; });
        connect(b.get(), &Recorder::finished, this, [&](const RecordingResult &r) { resultB = r; doneB = true; });
        a->start({true, false});
        b->start({true, false});
        QVERIFY(waitForFirstFrames(2)); // two raw files: neither deleted the other's
        a->stop();
        b->stop();
        QTRY_VERIFY_WITH_TIMEOUT(doneA && doneB, 20000);
        QVERIFY2(resultA.ok && resultB.ok, qPrintable(resultA.error + resultB.error));
        QVERIFY(resultA.filePath != resultB.filePath);
        QVERIFY(QFileInfo(resultA.filePath).size() > 0 && QFileInfo(resultB.filePath).size() > 0);
        a->releaseRecording();
        b->releaseRecording();
        QCOMPARE(filesInRecordings().size(), 2);
    }

    void aFailedRemuxPublishesNoMp4()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr())
            QSKIP("needs ffmpeg and sh");
        qputenv("FAKE_GSR_UNREADABLE", "1");
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false;
        RecordingResult result;
        connect(rec.get(), &Recorder::finished, this, [&](const RecordingResult &r) { result = r; done = true; });
        rec->start({true, false});
        QVERIFY(waitForFirstFrames(1));
        QTest::qWait(150); // the poll has seen the first frame: a normal stop
        rec->stop();
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        QVERIFY(!result.ok);
        QVERIFY(!result.error.isEmpty());
        // The raw file is kept and is all that is left: no .mp4 under the final name, no half-written one.
        QVERIFY(result.filePath.endsWith(u".mkv"));
        QVERIFY(QFileInfo::exists(result.filePath));
        for (const QString &name : filesInRecordings())
            QVERIFY2(!name.endsWith(u".mp4"), qPrintable(name));
    }

    void aNameIsLookedForAgainOnceItIsClaimed()
    {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString base = u"reelbrief-20260101-000000"_s;
        // Another recording finishes and releases its claim after our first look but before ours: the file it
        // keeps is seen on the second look and its name is not taken.
        const QString stem = recorder::reserveRecordingStem(dir.path(), base, [&](const QString &candidate) {
            if (candidate.endsWith(base)) {
                QFile kept(candidate + u".mkv"_s);
                QVERIFY(kept.open(QIODevice::WriteOnly));
                kept.write("kept");
            }
        });
        QCOMPARE(stem, dir.path() + u"/"_s + base + u"-2"_s);
        QVERIFY(!QFileInfo::exists(dir.path() + u"/"_s + base + recorder::kReservationSuffix)); // the failed claim is given back
        QVERIFY(QFileInfo::exists(stem + recorder::kReservationSuffix));
    }

    void theNameStaysClaimedUntilTheCallerIsDone()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr())
            QSKIP("needs ffmpeg and sh");
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false;
        RecordingResult result;
        connect(rec.get(), &Recorder::finished, this, [&](const RecordingResult &r) { result = r; done = true; });
        rec->start({true, false});
        QVERIFY(waitForFirstFrames(1));
        QTest::qWait(150);
        rec->stop();
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        QVERIFY2(result.ok, qPrintable(result.error));
        QRegularExpressionMatch name = QRegularExpression(uR"(^(reelbrief-\d{8}-\d{6})(-\d+)?\.mp4$)"_s).match(QFileInfo(result.filePath).fileName());
        QVERIFY(name.hasMatch());
        const QString base = name.captured(1);
        const QString stem = result.filePath.chopped(4);

        // The notes are being made from the recording; the result is handed on and later moved away or deleted
        // (as the brief does). Another instance starting now, in the same second, must not get this name.
        QVERIFY(QFile::remove(result.filePath));
        const QString other = recorder::reserveRecordingStem(m_recordings, base);
        QVERIFY(!other.isEmpty());
        QVERIFY2(other != stem, qPrintable(other));
        QVERIFY(QFile::remove(other + recorder::kReservationSuffix));

        // Once the caller is done with it, the name is free again.
        rec->releaseRecording();
        QCOMPARE(recorder::reserveRecordingStem(m_recordings, base), stem);
    }

    void aMissingOrBrokenFirstFrameFileDoesNotThrowAwayPicture_data()
    {
        QTest::addColumn<QByteArray>("timeFile");
        QTest::newRow("no file") << QByteArray("none");
        QTest::newRow("broken file") << QByteArray("bad");
    }

    void aMissingOrBrokenFirstFrameFileDoesNotThrowAwayPicture()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr() || QStandardPaths::findExecutable(u"ffprobe"_s).isEmpty())
            QSKIP("needs ffmpeg, ffprobe and sh");
        QFETCH(QByteArray, timeFile);
        qputenv("FAKE_GSR_TS", timeFile);
        qputenv("FAKE_GSR_MARK", (m_fake.path() + u"/mark"_s).toLocal8Bit());
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false, started = false;
        RecordingResult result;
        connect(rec.get(), &Recorder::started, this, [&](qint64) { started = true; });
        connect(rec.get(), &Recorder::finished, this, [&](const RecordingResult &r) { result = r; done = true; });
        rec->start({true, false});
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(m_fake.path() + u"/mark"_s), 15000);
        QTest::qWait(150);
        QVERIFY(!started); // without the time file nobody knows the first frame
        rec->stop();
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        // The picture was filmed: it is finished into an .mp4 (just without a start time), not deleted.
        QVERIFY2(result.ok, qPrintable(result.error));
        QVERIFY(result.filePath.endsWith(u".mp4"));
        QVERIFY(QFileInfo(result.filePath).size() > 0);
        QCOMPARE(result.startEpochMs, qint64(0));
        rec->releaseRecording();
        QCOMPARE(filesInRecordings(), QStringList{QFileInfo(result.filePath).fileName()});
    }

    void aStopBeforeAnyPictureLeavesNothingBehind()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr() || QStandardPaths::findExecutable(u"ffprobe"_s).isEmpty())
            QSKIP("needs ffmpeg, ffprobe and sh");
        qputenv("FAKE_GSR_TS", "none");
        qputenv("FAKE_GSR_GARBAGE", "1"); // something that is no video
        qputenv("FAKE_GSR_MARK", (m_fake.path() + u"/mark"_s).toLocal8Bit());
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false;
        RecordingResult result;
        connect(rec.get(), &Recorder::finished, this, [&](const RecordingResult &r) { result = r; done = true; });
        rec->start({true, false});
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(m_fake.path() + u"/mark"_s), 15000);
        rec->stop();
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        QVERIFY(!result.ok && result.filePath.isEmpty() && result.error.isEmpty());
        rec->releaseRecording();
        QCOMPARE(filesInRecordings(), QStringList());
    }

    void aStartThatDiedAfterFilmingKeepsTheFileAndSaysWhere()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr() || QStandardPaths::findExecutable(u"ffprobe"_s).isEmpty())
            QSKIP("needs ffmpeg, ffprobe and sh");
        qputenv("FAKE_GSR_TS", "none");
        qputenv("FAKE_GSR_DIE", "1");
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false;
        QString message;
        connect(rec.get(), &Recorder::failed, this, [&](const QString &m) { message = m; done = true; });
        rec->start({true, false});
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        rec->releaseRecording();
        const QStringList files = filesInRecordings();
        const QStringList mkvs = files.filter(QRegularExpression(uR"(\.mkv$)"_s));
        QCOMPARE(mkvs.size(), 1);
        QVERIFY2(message.contains(m_recordings + u"/"_s + mkvs.constFirst()), qPrintable(message));
        QVERIFY2(message.contains(u"kept"), qPrintable(message));

        // The same death with nothing filmed (not a video): nothing is left, and the plain start message stays.
        QDir(m_recordings).removeRecursively();
        qputenv("FAKE_GSR_GARBAGE", "1");
        done = false;
        rec->start({true, false});
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        rec->releaseRecording();
        QCOMPARE(filesInRecordings(), QStringList());
        QVERIFY2(message.startsWith(u"Recording couldn't start."), qPrintable(message));
    }

    void probeVideoTellsPictureFromNoise()
    {
        if (QStandardPaths::findExecutable(u"ffmpeg"_s).isEmpty() || QStandardPaths::findExecutable(u"ffprobe"_s).isEmpty())
            QSKIP("needs ffmpeg and ffprobe");
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString video = dir.filePath(u"a.mkv"_s);
        QCOMPARE(QProcess::execute(u"ffmpeg"_s, {u"-y"_s, u"-loglevel"_s, u"error"_s, u"-f"_s, u"lavfi"_s, u"-i"_s,
                                                  u"testsrc=size=64x48:rate=30"_s, u"-t"_s, u"0.2"_s, u"-c:v"_s, u"mpeg4"_s, video}), 0);
        QCOMPARE(recorder::probeVideo(video), recorder::VideoProbe::Video);
        const QString noise = dir.filePath(u"b.mkv"_s);
        QFile file(noise);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write("not a video");
        file.close();
        // Something ffprobe cannot read tells nothing about the picture: it is not "no video".
        QCOMPARE(recorder::probeVideo(noise), recorder::VideoProbe::Unknown);
        // Sound only is no picture either.
        const QString sound = dir.filePath(u"c.mkv"_s);
        QCOMPARE(QProcess::execute(u"ffmpeg"_s, {u"-y"_s, u"-loglevel"_s, u"error"_s, u"-f"_s, u"lavfi"_s, u"-i"_s,
                                                  u"sine=frequency=440"_s, u"-t"_s, u"0.2"_s, u"-c:a"_s, u"aac"_s, sound}), 0);
        QCOMPARE(recorder::probeVideo(sound), recorder::VideoProbe::NoVideo);
    }

    void probeVideoOnlySaysNoVideoWhenFfprobeSaidSo_data()
    {
        QTest::addColumn<QString>("script");
        QTest::addColumn<recorder::VideoProbe>("expected");
        using recorder::VideoProbe;
        QTest::newRow("fails") << u"exit 1"_s << VideoProbe::Unknown;
        QTest::newRow("fails after an answer") << u"echo '{\"streams\":[]}'; exit 1"_s << VideoProbe::Unknown;
        QTest::newRow("crashes") << u"kill -9 $$"_s << VideoProbe::Unknown;
        QTest::newRow("says nothing") << u"exit 0"_s << VideoProbe::Unknown;
        QTest::newRow("says something unreadable") << u"echo 'not json'; exit 0"_s << VideoProbe::Unknown;
        QTest::newRow("lists no streams at all") << u"echo '{}'; exit 0"_s << VideoProbe::Unknown;
        QTest::newRow("hangs") << u"exec sleep 30"_s << VideoProbe::Unknown;
        QTest::newRow("sound only") << u"echo '{\"streams\":[{\"codec_type\":\"audio\"}]}'"_s << VideoProbe::NoVideo;
        QTest::newRow("picture and sound") << u"echo '{\"streams\":[{\"codec_type\":\"audio\"},{\"codec_type\":\"video\"}]}'"_s
                                           << VideoProbe::Video;
    }

    void probeVideoOnlySaysNoVideoWhenFfprobeSaidSo()
    {
        QFETCH(QString, script);
        QFETCH(recorder::VideoProbe, expected);
#ifndef Q_OS_UNIX
        QSKIP("the ffprobe stand-in is a shell script");
#endif
        if (!putFakeFfprobe(script))
            QSKIP("needs sh");
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString file = dir.filePath(u"a.mkv"_s);
        QFile f(file);
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("x");
        f.close();
        QCOMPARE(recorder::probeVideo(file), expected);
    }

    // A probe that fails is no proof of "no picture": what was filmed is kept on every path that could delete it.
    void aProbeThatFailsNeverDeletesTheCaptureOnStop()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr() || !putFakeFfprobe(u"exit 1"_s))
            QSKIP("needs ffmpeg and sh");
        qputenv("FAKE_GSR_TS", "none"); // stopped before the first frame was noticed: the probe decides
        QFile::remove(m_fake.path() + u"/mark"_s);
        qputenv("FAKE_GSR_MARK", (m_fake.path() + u"/mark"_s).toLocal8Bit());
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false;
        RecordingResult result;
        connect(rec.get(), &Recorder::finished, this, [&](const RecordingResult &r) { result = r; done = true; });
        rec->start({true, false});
        QTRY_VERIFY_WITH_TIMEOUT(QFileInfo::exists(m_fake.path() + u"/mark"_s), 15000);
        rec->stop();
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        QVERIFY2(result.ok, qPrintable(result.error));
        QVERIFY(!result.filePath.isEmpty() && QFileInfo(result.filePath).size() > 0);
        rec->releaseRecording();
        QCOMPARE(filesInRecordings(), QStringList{QFileInfo(result.filePath).fileName()});
    }

    void aProbeThatFailsNeverDeletesTheCaptureOfAFailedStart_data()
    {
        QTest::addColumn<bool>("monitor");
        QTest::newRow("portal or screen") << false;
        QTest::newRow("monitor, which retries") << true;
    }

    void aProbeThatFailsNeverDeletesTheCaptureOfAFailedStart()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        QFETCH(bool, monitor);
        if (!setUpFakeGsr() || !putFakeFfprobe(u"exit 1"_s))
            QSKIP("needs ffmpeg and sh");
        qputenv("FAKE_GSR_TS", "none");
        qputenv("FAKE_GSR_DIE", "1");
        QFile::remove(m_fake.path() + u"/runs"_s);
        qputenv("FAKE_GSR_COUNT", (m_fake.path() + u"/runs"_s).toLocal8Bit());
        if (monitor)
            qputenv("REELBRIEF_GSR_CAPTURE", "monitor");
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false;
        QString message;
        connect(rec.get(), &Recorder::failed, this, [&](const QString &m) { message = m; done = true; });
        rec->start({true, false});
        QTRY_VERIFY_WITH_TIMEOUT(done, 20000);
        rec->releaseRecording();
        const QStringList mkvs = filesInRecordings().filter(QRegularExpression(uR"(\.mkv$)"_s));
        QCOMPARE(mkvs.size(), 1);
        QVERIFY2(message.contains(m_recordings + u"/"_s + mkvs.constFirst()), qPrintable(message));
        // Nothing was retried over the file: it might hold the whole capture.
        QFile runs(m_fake.path() + u"/runs"_s);
        QVERIFY(runs.open(QIODevice::ReadOnly));
        const QByteArray ran = runs.readAll();
        QVERIFY2(ran.count('\n') == 1, ran.constData());
    }

    void aCaptureWithoutPictureIsStillRemovedAndRetried()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr() || QStandardPaths::findExecutable(u"ffprobe"_s).isEmpty())
            QSKIP("needs ffmpeg, ffprobe and sh");
        qputenv("FAKE_GSR_TS", "none");
        qputenv("FAKE_GSR_DIE", "1");
        qputenv("FAKE_GSR_GARBAGE", "1"); // sound only: ffprobe says so itself
        QFile::remove(m_fake.path() + u"/runs"_s);
        qputenv("FAKE_GSR_COUNT", (m_fake.path() + u"/runs"_s).toLocal8Bit());
        qputenv("REELBRIEF_GSR_CAPTURE", "monitor");
        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool done = false;
        QString message;
        connect(rec.get(), &Recorder::failed, this, [&](const QString &m) { message = m; done = true; });
        rec->start({true, false});
        QTRY_VERIFY_WITH_TIMEOUT(done, 30000);
        rec->releaseRecording();
        QCOMPARE(filesInRecordings(), QStringList());
        QVERIFY2(message.startsWith(u"Recording couldn't start."), qPrintable(message));
        QFile runs(m_fake.path() + u"/runs"_s);
        QVERIFY(runs.open(QIODevice::ReadOnly));
        const QByteArray ran = runs.readAll();
        QVERIFY2(ran.count('\n') == 3, ran.constData());
    }

    void fakeRecorderIsOnlyUsedWhenAsked()
    {
        qunsetenv("REELBRIEF_FAKE_RECORDER");
        // The real one for this platform answers "unavailable" with a plain sentence or is ready; never empty text with a reason.
        std::unique_ptr<Recorder> real(createRecorder(nullptr));
        const QString reason = real->unavailableReason();
        QVERIFY(reason.isEmpty() || reason.endsWith(u'.'));

        qputenv("REELBRIEF_FAKE_RECORDER", "unavailable");
        std::unique_ptr<Recorder> missing(createRecorder(nullptr));
        QCOMPARE(missing->unavailableReason(), u"Recording needs gpu-screen-recorder on this computer for now."_s);

        qputenv("REELBRIEF_FAKE_RECORDER", "1");
        std::unique_ptr<Recorder> fake(createRecorder(nullptr));
        QVERIFY(fake->unavailableReason().isEmpty());
        qint64 startedAt = 0;
        RecordingResult result;
        connect(fake.get(), &Recorder::started, this, [&](qint64 ms) { startedAt = ms; });
        connect(fake.get(), &Recorder::finished, this, [&](const RecordingResult &r) { result = r; });
        fake->start({true, false});
        QVERIFY(startedAt > 0);
        fake->stop();
        QVERIFY(result.ok);
        QVERIFY(result.microphone && !result.computerSound);
        QVERIFY(result.filePath.endsWith(u".mp4"));
    }

    void screenCastValidatesWindowSourceTypeStrictly()
    {
        QVERIFY(!validateWindowSelection({}).ok);
        QVERIFY(!validateWindowSelection({{1, 2, {100, 100}, {}}, {2, 2, {100, 100}, {}}}).ok);
        QVERIFY(!validateWindowSelection({{42, 0, {1280, 720}, {}}}).ok);
        const auto mon = validateWindowSelection({{42, 1, {1920, 1080}, {}}});
        QVERIFY(!mon.ok);
        QVERIFY(mon.error.contains(u"screen, not a window"_s));
        QVERIFY(!validateWindowSelection({{42, 4, {1280, 720}, {}}}).ok);
        QVERIFY(!validateWindowSelection({{0, 2, {1280, 720}, {}}}).ok);
        const auto ok = validateWindowSelection({{42, 2, {1280, 720}, u"win"_s}});
        QVERIFY(ok.ok);
        QCOMPARE(ok.nodeId, 42u);
        QCOMPARE(ok.size, QSize(1280, 720));
    }

    void waylandEncoderSelectionAndPipelineArgs()
    {
        QVERIFY(!selectWaylandEncoder({u"pipewiresrc"_s, u"vp8enc"_s}).has_value());
        const QStringList base{u"pipewiresrc"_s, u"videoconvert"_s, u"videorate"_s, u"videoscale"_s, u"matroskamux"_s};
        QVERIFY(!selectWaylandEncoder(base).has_value());

        QStringList withVp8 = base;
        withVp8 << u"vp8enc"_s;
        const auto vp8 = selectWaylandEncoder(withVp8);
        QVERIFY(vp8.has_value());
        QCOMPARE(vp8->element, u"vp8enc"_s);
        QCOMPARE(vp8->fps, 15);
        QVERIFY(vp8->needsVideoTranscode);

        QStringList withX264 = withVp8;
        withX264 << u"x264enc"_s << u"h264parse"_s;
        const auto x264 = selectWaylandEncoder(withX264);
        QVERIFY(x264.has_value());
        QCOMPARE(x264->element, u"x264enc"_s);
        QCOMPARE(x264->fps, 15);
        QVERIFY(!x264->needsVideoTranscode);
        QVERIFY(x264->encoderPipeline.contains(u"h264parse"_s));

        QStringList withVa = withX264;
        withVa << u"vah264enc"_s;
        const auto va = selectWaylandEncoder(withVa);
        QVERIFY(va.has_value());
        QCOMPARE(va->element, u"vah264enc"_s);
        QCOMPARE(va->fps, 30);
        QVERIFY(!va->needsVideoTranscode);

        const QStringList args = gstWindowPipelineArgs(
            3, 42, QSize(1281, 721), *va, {true, true}, u"mic_dev"_s, u"sink.monitor"_s, u"/tmp/w.mkv"_s, u"opusenc"_s);
        QVERIFY(args.contains(u"fd=3"_s));
        QVERIFY(args.contains(u"path=42"_s));
        QVERIFY(args.contains(u"keepalive-time=1000"_s));
        QVERIFY(args.contains(u"video/x-raw,width=1280,height=720,framerate=30/1"_s));
        QVERIFY(args.contains(u"device=mic_dev"_s));
        QVERIFY(args.contains(u"device=sink.monitor"_s));
        QVERIFY(args.contains(u"location=/tmp/w.mkv"_s));

        const QStringList remuxCopy = waylandRemuxArguments(u"in.mkv"_s, u"out.mp4"_s, {true, true}, false);
        QVERIFY(remuxCopy.contains(u"-n"_s));
        QVERIFY(remuxCopy.contains(u"copy"_s));
        QVERIFY(remuxCopy.contains(u"title=Microphone"_s));
        QVERIFY(remuxCopy.contains(u"title=Computer sound"_s));
        QVERIFY(remuxCopy.contains(u"+faststart"_s));

        const QStringList remuxTrans = waylandRemuxArguments(u"in.mkv"_s, u"out.mp4"_s, {false, true}, true);
        QVERIFY(remuxTrans.contains(u"libx264"_s));
        QVERIFY(remuxTrans.contains(u"title=Computer sound"_s));
        QVERIFY(!remuxTrans.contains(u"title=Microphone"_s));
    }

    void gsrExit60IsCleanCancelAndUsesSeparateScreenToken()
    {
#ifndef Q_OS_LINUX
        QSKIP("Linux recorder");
#endif
        if (!setUpFakeGsr())
            QSKIP("needs ffmpeg and sh");
        QFile cancelScript(m_fake.path() + u"/bin/gpu-screen-recorder"_s);
        QVERIFY(cancelScript.open(QIODevice::WriteOnly | QIODevice::Truncate));
        cancelScript.write("#!/bin/sh\necho \"$@\" > \"$FAKE_GSR_ARGS\"\nexit 60\n");
        cancelScript.close();
        QFile::setPermissions(cancelScript.fileName(), QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        qputenv("XDG_SESSION_TYPE", "wayland");
        qputenv("WAYLAND_DISPLAY", "wayland-0");
        qputenv("FAKE_GSR_ARGS", (m_fake.path() + u"/args60.txt"_s).toLocal8Bit());

        // Legacy shared token must be removed once when starting Whole screen portal capture.
        const QString dataDir = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
        QVERIFY(QDir().mkpath(dataDir));
        QFile legacy(dataDir + u"/gsr_restore_token"_s);
        QVERIFY(legacy.open(QIODevice::WriteOnly));
        legacy.write("old-window-token");
        legacy.close();

        std::unique_ptr<Recorder> rec(createRecorder(nullptr));
        bool finishedCalled = false;
        bool failedCalled = false;
        RecordingResult res;
        connect(rec.get(), &Recorder::finished, this, [&](const RecordingResult &r) { res = r; finishedCalled = true; });
        connect(rec.get(), &Recorder::failed, this, [&](const QString &) { failedCalled = true; });
        rec->start({true, false});
        QTRY_VERIFY_WITH_TIMEOUT(finishedCalled || failedCalled, 10000);
        QVERIFY(!failedCalled);
        QVERIFY(!res.ok && res.error.isEmpty() && res.filePath.isEmpty());
        QVERIFY(!QFileInfo::exists(dataDir + u"/gsr_restore_token"_s));
        QFile argsFile(m_fake.path() + u"/args60.txt"_s);
        QVERIFY(argsFile.open(QIODevice::ReadOnly));
        const QByteArray args = argsFile.readAll();
        QVERIFY(args.contains("gsr_screen_restore_token"));
        QVERIFY(!args.contains("gsr_restore_token"));
    }
};

QTEST_GUILESS_MAIN(RecorderTests)
#include "recorder_tests.moc"
