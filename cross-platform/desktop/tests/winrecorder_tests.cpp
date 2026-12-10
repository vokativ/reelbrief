// The Windows recorder's pure parts: the ffmpeg mux command line for every switch combination, the counter-to-wall-clock
// conversion, how audio packets are put on the video's timeline, the WAV header, the colour conversion and the bitrate.
// And one capture of the real screen, which only runs on request (REELBRIEF_LIVE_CAPTURE=1): CI runners have no desktop.
#include "recorder.h"
#include "tools.h"
#include "winmedia.h"
#include "winrecorder.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtEndian>
#include <QtTest>

using namespace Qt::StringLiterals;
using winmedia::AudioTimeline;

namespace {
// The values of every `-i`, in order.
QStringList inputsOf(const QStringList &args)
{
    QStringList inputs;
    for (int i = 0; i + 1 < args.size(); ++i)
        if (args.at(i) == u"-i")
            inputs << args.at(i + 1);
    return inputs;
}

QStringList mapsOf(const QStringList &args)
{
    QStringList maps;
    for (int i = 0; i + 1 < args.size(); ++i)
        if (args.at(i) == u"-map")
            maps << args.at(i + 1);
    return maps;
}

// Everything that follows `key` once per occurrence (`-metadata:s:a:0` appears twice for one track).
QStringList valuesOf(const QStringList &args, const QString &key)
{
    QStringList values;
    for (int i = 0; i + 1 < args.size(); ++i)
        if (args.at(i) == key)
            values << args.at(i + 1);
    return values;
}

quint32 le32(const QByteArray &bytes, int at) { return qFromLittleEndian<quint32>(bytes.constData() + at); }
quint16 le16(const QByteArray &bytes, int at) { return qFromLittleEndian<quint16>(bytes.constData() + at); }

// A w x h BGRA picture of one colour with `stride` bytes per row (the padding is filled with a marker value).
QByteArray solid(int w, int h, int stride, quint8 b, quint8 g, quint8 r)
{
    QByteArray bytes(stride * h, char(0x7F));
    for (int y = 0; y < h; ++y)
        for (int x = 0; x < w; ++x) {
            uchar *p = reinterpret_cast<uchar *>(bytes.data()) + y * stride + x * 4;
            p[0] = b;
            p[1] = g;
            p[2] = r;
            p[3] = 255;
        }
    return bytes;
}
} // namespace

class WinRecorderTests : public QObject {
    Q_OBJECT

private slots:
    void initTestCase()
    {
        // Recordings of the live test go to Qt's test location, not the user's data.
        QStandardPaths::setTestModeEnabled(true);
        QCoreApplication::setOrganizationName(u"ReelBrief"_s);
        QCoreApplication::setApplicationName(u"ReelBrief-wintests"_s);
    }

    void muxArgumentsBothTracks()
    {
        const QStringList args = recorder::winMuxArguments(u"C:/My Videos/a.video.mp4"_s, u"C:/My Videos/a.mic.wav"_s,
                                                           u"C:/My Videos/a.sound.wav"_s, u"C:/My Videos/a.partial.mp4"_s, {true, true});
        QCOMPARE(args.first(), u"-n"_s); // never overwrite
        QCOMPARE(args.last(), u"C:/My Videos/a.partial.mp4"_s);
        // The microphone is input 1 and the first audio track, the computer sound input 2 and the second.
        QCOMPARE(inputsOf(args), (QStringList{u"C:/My Videos/a.video.mp4"_s, u"C:/My Videos/a.mic.wav"_s, u"C:/My Videos/a.sound.wav"_s}));
        QCOMPARE(mapsOf(args), (QStringList{u"0:v:0"_s, u"1:a:0"_s, u"2:a:0"_s}));
        QCOMPARE(valuesOf(args, u"-c:v"_s), (QStringList{u"copy"_s}));
        QCOMPARE(valuesOf(args, u"-c:a"_s), (QStringList{u"aac"_s}));
        QCOMPARE(valuesOf(args, u"-metadata:s:a:0"_s), (QStringList{u"title=Microphone"_s, u"handler_name=Microphone"_s}));
        QCOMPARE(valuesOf(args, u"-metadata:s:a:1"_s), (QStringList{u"title=Computer sound"_s, u"handler_name=Computer sound"_s}));
        QCOMPARE(valuesOf(args, u"-disposition:a:0"_s), (QStringList{u"default"_s}));
        QCOMPARE(valuesOf(args, u"-disposition:a:1"_s), (QStringList{u"0"_s}));
    }

    void muxArgumentsMicrophoneOnly()
    {
        const QStringList args = recorder::winMuxArguments(u"v.mp4"_s, u"m.wav"_s, u"s.wav"_s, u"o.mp4"_s, {true, false});
        QCOMPARE(inputsOf(args), (QStringList{u"v.mp4"_s, u"m.wav"_s})); // the sound file is not an input
        QCOMPARE(mapsOf(args), (QStringList{u"0:v:0"_s, u"1:a:0"_s}));
        QCOMPARE(valuesOf(args, u"-metadata:s:a:0"_s), (QStringList{u"title=Microphone"_s, u"handler_name=Microphone"_s}));
        QVERIFY(valuesOf(args, u"-metadata:s:a:1"_s).isEmpty());
        QCOMPARE(valuesOf(args, u"-disposition:a:0"_s), (QStringList{u"default"_s}));
    }

    void muxArgumentsSoundOnly()
    {
        // With the microphone off the computer sound is the only, so the first and default, audio track.
        const QStringList args = recorder::winMuxArguments(u"v.mp4"_s, u"m.wav"_s, u"s.wav"_s, u"o.mp4"_s, {false, true});
        QCOMPARE(inputsOf(args), (QStringList{u"v.mp4"_s, u"s.wav"_s}));
        QCOMPARE(mapsOf(args), (QStringList{u"0:v:0"_s, u"1:a:0"_s}));
        QCOMPARE(valuesOf(args, u"-metadata:s:a:0"_s), (QStringList{u"title=Computer sound"_s, u"handler_name=Computer sound"_s}));
        QCOMPARE(valuesOf(args, u"-disposition:a:0"_s), (QStringList{u"default"_s}));
    }

    void muxArgumentsNoAudio()
    {
        const QStringList args = recorder::winMuxArguments(u"v.mp4"_s, u"m.wav"_s, u"s.wav"_s, u"o.mp4"_s, {false, false});
        QCOMPARE(inputsOf(args), (QStringList{u"v.mp4"_s}));
        QCOMPARE(mapsOf(args), (QStringList{u"0:v:0"_s}));
        QVERIFY(!args.contains(u"-c:a"_s));
        QVERIFY(valuesOf(args, u"-metadata:s:a:0"_s).isEmpty());
        QCOMPARE(args.last(), u"o.mp4"_s);
    }

    void counterToWallClock()
    {
        // 10 MHz counter: 2.5 s after the anchor.
        constexpr qint64 anchorUs = 1'700'000'000'000'000;
        QCOMPARE(winmedia::qpcToEpochMs(5'025'000'000, 5'000'000'000, anchorUs, 10'000'000), qint64(1'700'000'002'500));
        // A counter that does not divide a second evenly (3.579545 MHz): exactly one hour of ticks is one hour.
        QCOMPARE(winmedia::qpcToEpochMs(100 + 3'579'545LL * 3600, 100, anchorUs, 3'579'545), qint64(1'700'000'000'000 + 3'600'000));
        // Before the anchor (the first frame can be older than the reading that paired the clocks).
        QCOMPARE(winmedia::qpcToEpochMs(4'990'000'000, 5'000'000'000, anchorUs, 10'000'000), qint64(1'699'999'999'000));
        // Rounded to the nearest millisecond, not truncated.
        QCOMPARE(winmedia::qpcToEpochMs(7, 7, anchorUs + 400, 10'000'000), qint64(1'700'000'000'000));
        QCOMPARE(winmedia::qpcToEpochMs(7, 7, anchorUs + 600, 10'000'000), qint64(1'700'000'000'001));
        // Weeks of uptime do not overflow.
        QCOMPARE(winmedia::qpcToEpochMs(10'000'000LL * 86400 * 30, 0, anchorUs, 10'000'000), qint64(1'700'000'000'000 + 86400LL * 30 * 1000));
    }

    void fileTimeToUnixEpoch()
    {
        QCOMPARE(winmedia::fileTimeToEpochUs(116'444'736'000'000'000ull), qint64(0));
        QCOMPARE(winmedia::fileTimeToEpochUs(132'539'328'000'000'000ull), qint64(1'609'459'200'000'000)); // 2021-01-01T00:00:00Z
    }

    void ticksConversion()
    {
        QCOMPARE(winmedia::ticksTo100ns(3'579'545, 3'579'545), qint64(10'000'000));
        QCOMPARE(winmedia::ticksTo100ns(0, 10'000'000), qint64(0));
        QCOMPARE(winmedia::ticksTo100ns(25, 10'000'000), qint64(25));
    }

    // --- Audio on the video's timeline (48 kHz: 48 frames per millisecond, 100 ns units: 10'000 per millisecond) ---

    void audioBeforeFirstFrameIsDropped()
    {
        constexpr qint64 origin = 1'000'000'000;
        AudioTimeline timeline(48000, origin);
        // 20 ms packet that starts 10 ms before the first video frame: its first half is not part of the video.
        AudioTimeline::Placement p = timeline.place(origin - 100'000, 960, false);
        QCOMPARE(p.skipFrames, qint64(480));
        QCOMPARE(p.silenceFrames, qint64(0));
        QCOMPARE(timeline.writtenFrames(), qint64(480));

        // A packet that ends before the first frame is dropped whole and the stream has still not started.
        AudioTimeline early(48000, origin);
        p = early.place(origin - 1'000'000, 480, false);
        QCOMPARE(p.skipFrames, qint64(480));
        QCOMPARE(early.writtenFrames(), qint64(0));
        // The first packet that counts is placed exactly even though it is within the usual slack of the start.
        p = early.place(origin + 100'000, 480, false);
        QCOMPARE(p.silenceFrames, qint64(480)); // 10 ms of silence
        QCOMPARE(p.skipFrames, qint64(0));
    }

    void audioThatStartsLateIsPaddedWithSilence()
    {
        constexpr qint64 origin = 1'000'000'000;
        AudioTimeline timeline(48000, origin);
        // The microphone delivers its first packet 100 ms after the first video frame.
        const AudioTimeline::Placement p = timeline.place(origin + 1'000'000, 480, false);
        QCOMPARE(p.silenceFrames, qint64(4800));
        QCOMPARE(p.skipFrames, qint64(0));
        QCOMPARE(timeline.writtenFrames(), qint64(5280));
    }

    void audioJitterIsNotCorrectedButGapsAre()
    {
        constexpr qint64 origin = 1'000'000'000;
        AudioTimeline timeline(48000, origin);
        timeline.place(origin, 480, false); // first packet, on time
        // Next packet 5 ms later than it should be: device clock jitter, appended as it is.
        AudioTimeline::Placement p = timeline.place(timeline.nextStart100ns() + 50'000, 480, false);
        QCOMPARE(p.silenceFrames, qint64(0));
        QCOMPARE(p.skipFrames, qint64(0));
        QCOMPARE(timeline.writtenFrames(), qint64(960));
        // Loopback was silent for 200 ms (no packets at all): the gap is filled.
        p = timeline.place(timeline.nextStart100ns() + 2'000'000, 480, false);
        QCOMPARE(p.silenceFrames, qint64(9600));
        QCOMPARE(p.skipFrames, qint64(0));
        QCOMPARE(timeline.writtenFrames(), qint64(960 + 9600 + 480));
        // A packet that overlaps what is written by 200 ms loses its overlapping start.
        p = timeline.place(timeline.nextStart100ns() - 2'000'000, 14400, false);
        QCOMPARE(p.skipFrames, qint64(9600));
        QCOMPARE(p.silenceFrames, qint64(0));
    }

    void audioDiscontinuityIsPlacedExactly()
    {
        constexpr qint64 origin = 1'000'000'000;
        AudioTimeline timeline(48000, origin);
        timeline.place(origin, 480, false);
        // 5 ms is inside the slack for a normal packet...
        QCOMPARE(AudioTimeline(timeline).place(timeline.nextStart100ns() + 50'000, 480, false).silenceFrames, qint64(0));
        // ...but a packet flagged as a discontinuity says where the samples really are.
        QCOMPARE(timeline.place(timeline.nextStart100ns() + 50'000, 480, true).silenceFrames, qint64(240));
    }

    void audioTailPadsToTheEndOfTheVideo()
    {
        constexpr qint64 origin = 1'000'000'000;
        AudioTimeline timeline(48000, origin);
        timeline.place(origin, 4800, false); // 100 ms
        QCOMPARE(timeline.tailFrames(origin + 10'000'000), qint64(48000 - 4800)); // video lasted 1 s
        QCOMPARE(timeline.tailFrames(origin + 500'000), qint64(0));                // audio already longer
        QCOMPARE(AudioTimeline::duration100ns(4800, 48000), qint64(1'000'000));
        QCOMPARE(timeline.nextStart100ns(), origin + 1'000'000);
    }

    void wavHeaderFloatExtensible()
    {
        winmedia::WavFormat format; // float32 stereo 48 kHz
        format.channelMask = 3;
        const QByteArray header = winmedia::wavHeader(format, 1000);
        QCOMPARE(header.size(), winmedia::kWavHeaderBytes);
        QCOMPARE(header.mid(0, 4), QByteArray("RIFF"));
        QCOMPARE(le32(header, 4), quint32(1000 + 60));
        QCOMPARE(header.mid(8, 4), QByteArray("WAVE"));
        QCOMPARE(header.mid(12, 4), QByteArray("fmt "));
        QCOMPARE(le32(header, 16), quint32(40));
        QCOMPARE(le16(header, 20), quint16(0xFFFE));
        QCOMPARE(le16(header, 22), quint16(2));
        QCOMPARE(le32(header, 24), quint32(48000));
        QCOMPARE(le32(header, 28), quint32(48000 * 8)); // bytes per second
        QCOMPARE(le16(header, 32), quint16(8));         // block align
        QCOMPARE(le16(header, 34), quint16(32));
        QCOMPARE(le16(header, 36), quint16(22));        // size of the extension
        QCOMPARE(le16(header, 38), quint16(32));
        QCOMPARE(le32(header, 40), quint32(3));         // front left | front right
        const unsigned char floatGuid[16] = {0x03, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71};
        QCOMPARE(header.mid(44, 16), QByteArray(reinterpret_cast<const char *>(floatGuid), 16));
        QCOMPARE(header.mid(60, 4), QByteArray("data"));
        QCOMPARE(le32(header, 64), quint32(1000));
    }

    void wavHeaderIntegerAndUnknownLength()
    {
        winmedia::WavFormat format;
        format.floatingPoint = false;
        format.channels = 1;
        format.sampleRate = 44100;
        format.bitsPerSample = 16;
        format.validBits = 16;
        format.channelMask = 4;
        const QByteArray header = winmedia::wavHeader(format, 0xFFFFFFFFull);
        QCOMPARE(header.size(), winmedia::kWavHeaderBytes);
        QCOMPARE(le32(header, 4), quint32(0xFFFFFFFF)); // not closed yet / too long for 32 bits: "to the end of the file"
        QCOMPARE(le32(header, 64), quint32(0xFFFFFFFF));
        QCOMPARE(le16(header, 32), quint16(2));
        QCOMPARE(le32(header, 28), quint32(44100 * 2));
        QCOMPARE(quint8(header.at(44)), quint8(1)); // PCM, not float
        // Too long for a 32-bit size is also "unknown", never a wrapped number.
        QCOMPARE(le32(winmedia::wavHeader(format, 5'000'000'000ull), 64), quint32(0xFFFFFFFF));
    }

    void colourConversionKnownColours()
    {
        const auto convert = [](const QByteArray &bgra, int stride, int w, int h) {
            QByteArray nv12(w * h * 3 / 2, 0);
            winmedia::bgraToNv12(reinterpret_cast<const quint8 *>(bgra.constData()), stride, w, h,
                                 reinterpret_cast<quint8 *>(nv12.data()));
            return nv12;
        };
        // White: limited range white, neutral chroma. The row padding is not read.
        QByteArray out = convert(solid(2, 2, 16, 255, 255, 255), 16, 2, 2);
        QCOMPARE(QByteArray(out.left(4)), QByteArray(4, char(235)));
        QCOMPARE(quint8(out.at(4)), quint8(128));
        QCOMPARE(quint8(out.at(5)), quint8(128));
        // Black.
        out = convert(solid(2, 2, 8, 0, 0, 0), 8, 2, 2);
        QCOMPARE(QByteArray(out.left(4)), QByteArray(4, char(16)));
        QCOMPARE(quint8(out.at(4)), quint8(128));
        QCOMPARE(quint8(out.at(5)), quint8(128));
        // Red (BT.709): Y 63, U 102, V 240.
        out = convert(solid(2, 2, 8, 0, 0, 255), 8, 2, 2);
        QCOMPARE(quint8(out.at(0)), quint8(63));
        QCOMPARE(quint8(out.at(4)), quint8(102));
        QCOMPARE(quint8(out.at(5)), quint8(240));
    }

    void colourConversionLayoutAndChromaAveraging()
    {
        // 4x2: a red 2x2 block next to a blue one. Y rows are 4 bytes each, then one UV row of 2 pairs.
        QByteArray bgra(4 * 4 * 2, 0);
        for (int y = 0; y < 2; ++y)
            for (int x = 0; x < 4; ++x) {
                uchar *p = reinterpret_cast<uchar *>(bgra.data()) + y * 16 + x * 4;
                p[x < 2 ? 2 : 0] = 255; // red on the left, blue on the right
            }
        QByteArray nv12(4 * 2 * 3 / 2, 0);
        winmedia::bgraToNv12(reinterpret_cast<const quint8 *>(bgra.constData()), 16, 4, 2, reinterpret_cast<quint8 *>(nv12.data()));
        const QByteArray expectedY = QByteArray::fromHex("3f3f2020" "3f3f2020");
        QCOMPARE(nv12.left(8), expectedY);
        QCOMPARE(nv12.mid(8), QByteArray::fromHex("66f0" "f076")); // (U,V) red = 102,240; blue = 240,118

        // A black and white checkerboard has two different Y values and, averaged, neutral chroma.
        QByteArray checker(2 * 4 * 2, 0);
        const auto set = [&checker](int x, int y, quint8 v) {
            for (int c = 0; c < 3; ++c)
                checker[y * 8 + x * 4 + c] = char(v);
        };
        set(0, 0, 255);
        set(1, 1, 255);
        QByteArray out(2 * 2 * 3 / 2, 0);
        winmedia::bgraToNv12(reinterpret_cast<const quint8 *>(checker.constData()), 8, 2, 2, reinterpret_cast<quint8 *>(out.data()));
        QCOMPARE(quint8(out.at(0)), quint8(235));
        QCOMPARE(quint8(out.at(1)), quint8(16));
        QCOMPARE(quint8(out.at(2)), quint8(16));
        QCOMPARE(quint8(out.at(3)), quint8(235));
        QCOMPARE(quint8(out.at(4)), quint8(128));
        QCOMPARE(quint8(out.at(5)), quint8(128));
    }

    void bitrateScalesWithPixels()
    {
        const int hd = winmedia::videoBitrate(1920, 1080);
        QVERIFY2(hd >= 8'000'000 && hd <= 12'000'000, qPrintable(QString::number(hd)));
        QVERIFY(winmedia::videoBitrate(1280, 720) < hd);
        QVERIFY(winmedia::videoBitrate(3840, 2160) > hd);
        QVERIFY(winmedia::videoBitrate(3840, 2160) <= 40'000'000);
        QCOMPARE(winmedia::videoBitrate(64, 48), 4'000'000);        // never starved
        QCOMPARE(winmedia::videoBitrate(15360, 8640), 40'000'000);  // never absurd
    }

    void reservedNameCoversTheIntermediates()
    {
        // A recording whose mux failed keeps its pieces: none of them may be given to the next recording.
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        for (const QString &suffix : {u".video.mp4"_s, u".mic.wav"_s, u".sound.wav"_s}) {
            QFile piece(dir.filePath(u"reelbrief-20260101-000000"_s + suffix));
            QVERIFY(piece.open(QIODevice::WriteOnly));
        }
        const QString stem = recorder::reserveRecordingStem(dir.path(), u"reelbrief-20260101-000000"_s);
        QCOMPARE(stem, dir.path() + u"/reelbrief-20260101-000000-2"_s);
        QFile::remove(stem + recorder::kReservationSuffix);
    }

    // Records the real screen for about three seconds and looks at the file with ffprobe.
    void liveCapture()
    {
        if (qEnvironmentVariable("REELBRIEF_LIVE_CAPTURE") != u"1")
            QSKIP("Set REELBRIEF_LIVE_CAPTURE=1 on a desktop session to record the real screen.");
        const QString ffprobe = tools::find(u"ffprobe"_s);
        if (ffprobe.isEmpty())
            QSKIP("ffprobe is not installed.");

        WinRecorder rec;
        const QString unavailable = rec.unavailableReason();
        if (!unavailable.isEmpty())
            QSKIP(qPrintable(unavailable));

        bool started = false;
        bool done = false;
        QString failure;
        RecordingResult result;
        qint64 startEpochMs = 0;
        connect(&rec, &Recorder::started, &rec, [&](qint64 epochMs) {
            started = true;
            startEpochMs = epochMs;
        });
        connect(&rec, &Recorder::finished, &rec, [&](const RecordingResult &r) {
            result = r;
            done = true;
        });
        connect(&rec, &Recorder::failed, &rec, [&](const QString &message) { failure = message; });

        const qint64 before = QDateTime::currentMSecsSinceEpoch();
        rec.start({true, true});
        QTRY_VERIFY_WITH_TIMEOUT(started || !failure.isEmpty(), 20000);
        if (!failure.isEmpty() && failure.contains(u"microphone", Qt::CaseInsensitive))
            QSKIP(qPrintable(u"No usable microphone here: "_s + failure));
        QVERIFY2(failure.isEmpty(), qPrintable(failure));
        QVERIFY(started);
        // The first frame happened after start() was called and not long after.
        QVERIFY2(startEpochMs >= before - 50 && startEpochMs <= QDateTime::currentMSecsSinceEpoch() + 50, qPrintable(QString::number(startEpochMs - before)));
        QVERIFY(!rec.captureRect().isEmpty());

        QTest::qWait(3000);
        rec.stop();
        QTRY_VERIFY_WITH_TIMEOUT(done || !failure.isEmpty(), 60000);
        QVERIFY2(failure.isEmpty(), qPrintable(failure));
        QVERIFY2(result.ok, qPrintable(result.error));
        QVERIFY(result.filePath.endsWith(u".mp4"));
        QVERIFY(QFileInfo(result.filePath).size() > 0);
        QVERIFY(result.microphone && result.computerSound);
        QCOMPARE(result.videoWidth, rec.captureRect().width() & ~1);
        QCOMPARE(result.videoHeight, rec.captureRect().height() & ~1);

        QProcess probe;
        probe.start(ffprobe, {u"-v"_s, u"error"_s, u"-show_streams"_s, u"-show_format"_s, u"-of"_s, u"json"_s, result.filePath});
        QVERIFY(probe.waitForFinished(20000));
        QCOMPARE(probe.exitCode(), 0);
        const QJsonObject json = QJsonDocument::fromJson(probe.readAllStandardOutput()).object();
        QJsonArray video, audio;
        for (const QJsonValue &stream : json.value(u"streams"_s).toArray())
            (stream.toObject().value(u"codec_type"_s).toString() == u"video" ? video : audio).append(stream);
        QCOMPARE(video.size(), 1);
        QCOMPARE(video.at(0).toObject().value(u"codec_name"_s).toString(), u"h264"_s);
        QCOMPARE(video.at(0).toObject().value(u"width"_s).toInt(), result.videoWidth);
        QCOMPARE(audio.size(), 2);
        const auto handler = [&audio](int i) {
            return audio.at(i).toObject().value(u"tags"_s).toObject().value(u"handler_name"_s).toString();
        };
        QCOMPARE(handler(0), u"Microphone"_s);
        QCOMPARE(handler(1), u"Computer sound"_s);
        QCOMPARE(audio.at(0).toObject().value(u"disposition"_s).toObject().value(u"default"_s).toInt(), 1);
        const double seconds = json.value(u"format"_s).toObject().value(u"duration"_s).toString().toDouble();
        QVERIFY2(seconds > 2.0 && seconds < 6.0, qPrintable(QString::number(seconds)));
        // Both sounds last as long as the picture.
        for (const QJsonValue &stream : audio) {
            const double length = stream.toObject().value(u"duration"_s).toString().toDouble();
            QVERIFY2(qAbs(length - seconds) < 0.5, qPrintable(QString::number(length)));
        }

        // The pieces are gone after a good mux; the name stays claimed until it is released.
        const QString stem = result.filePath.chopped(4);
        QVERIFY(!QFile::exists(stem + u".video.mp4"_s));
        QVERIFY(!QFile::exists(stem + u".mic.wav"_s));
        QVERIFY(!QFile::exists(stem + u".sound.wav"_s));
        QVERIFY(QFile::exists(stem + recorder::kReservationSuffix));
        rec.releaseRecording();
        QVERIFY(!QFile::exists(stem + recorder::kReservationSuffix));
        QFile::remove(result.filePath);
    }
};

QTEST_GUILESS_MAIN(WinRecorderTests)
#include "winrecorder_tests.moc"
