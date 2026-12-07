// The recorder's pure parts: the gpu-screen-recorder and ffmpeg command lines for every switch combination,
// the first-frame file, monitor picking. No process is started and no screen is touched.
#include "recorder.h"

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

private slots:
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
};

QTEST_GUILESS_MAIN(RecorderTests)
#include "recorder_tests.moc"
