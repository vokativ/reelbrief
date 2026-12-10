// The Windows recorder's pure parts: the ffmpeg mux command line for every switch combination, the counter-to-wall-clock
// conversion, how audio packets are put on the video's timeline, the WAV header, the colour conversion and the bitrate,
// and the picture math: which part of an app is visible, black-out of everything else, rotated monitors and pictures of
// another size. And captures of the real screen, which only run on request (REELBRIEF_LIVE_CAPTURE=1): CI runners have
// no desktop.
#include "appwindows.h"
#include "recorder.h"
#include "tools.h"
#include "winmedia.h"
#include "winrecorder.h"

#include <QColor>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QRegion>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtEndian>
#include <QtTest>

#include <cstring>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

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

// The rectangles of a list as one region (they may overlap).
QRegion regionOf(const QList<QRect> &rects)
{
    QRegion region;
    for (const QRect &rect : rects)
        region = region.united(rect);
    return region;
}

qint64 areaOf(const QList<QRect> &rects)
{
    qint64 area = 0;
    for (const QRect &rect : regionOf(rects))
        area += qint64(rect.width()) * rect.height();
    return area;
}

// A w x h BGRA picture whose pixel (x, y) has the blue value `10 * y + x + 1` (so every pixel tells where it came from).
QByteArray labelled(int w, int h)
{
    QByteArray bytes(w * h * 4, 0);
    for (int y = 0; y < h; ++y)
        for (int x = 0; x < w; ++x)
            bytes[(y * w + x) * 4] = char(10 * y + x + 1);
    return bytes;
}

// The blue values of a w x h BGRA picture, row by row.
QList<int> blues(const QByteArray &bgra, int w, int h)
{
    QList<int> values;
    for (int i = 0; i < w * h; ++i)
        values << quint8(bgra.at(i * 4));
    return values;
}

// A plain window of one colour that this test owns, for the capture of "only this app".
class ColourWindow {
public:
    ColourWindow(int x, int y, int w, int h, COLORREF colour)
    {
        // Window coordinates are physical pixels, like the monitor's: the test process is not DPI aware by itself.
        SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        m_brush = CreateSolidBrush(colour);
        WNDCLASSEXW cls{};
        cls.cbSize = sizeof(cls);
        cls.lpfnWndProc = DefWindowProcW;
        cls.hInstance = GetModuleHandleW(nullptr);
        cls.hbrBackground = m_brush;
        cls.lpszClassName = L"ReelBriefTestColourWindow";
        RegisterClassExW(&cls);
        m_window = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, cls.lpszClassName, L"colour", WS_POPUP, x, y, w, h,
                                   nullptr, nullptr, cls.hInstance, nullptr);
        if (m_window)
            ShowWindow(m_window, SW_SHOWNA);
    }
    ~ColourWindow()
    {
        if (m_window)
            DestroyWindow(m_window);
        UnregisterClassW(L"ReelBriefTestColourWindow", GetModuleHandleW(nullptr));
        DeleteObject(m_brush);
    }
    ColourWindow(const ColourWindow &) = delete;
    ColourWindow &operator=(const ColourWindow &) = delete;

    bool valid() const { return m_window != nullptr; }
    // Where it is, in virtual-desktop pixels.
    QRect rect() const
    {
        RECT r{};
        GetWindowRect(m_window, &r);
        return QRect(r.left, r.top, r.right - r.left, r.bottom - r.top);
    }

private:
    HWND m_window = nullptr;
    HBRUSH m_brush = nullptr;
};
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

    // --- Which part of an app can be seen ---

    void appRegionPlainWindow()
    {
        const QRect monitor(0, 0, 1920, 1080);
        const QList<winmedia::ZWindow> windows = {{QRect(100, 100, 400, 300), true}};
        const QList<QRect> visible = winmedia::visibleAppRects(windows, monitor);
        QVERIFY(regionOf(visible) == QRegion(QRect(100, 100, 400, 300)));
        QVERIFY(winmedia::visibleAppRects({}, monitor).isEmpty());
    }

    void appRegionOtherWindowAboveHidesTheApp()
    {
        const QRect monitor(0, 0, 1920, 1080);
        // Top of the z-order first: another program's window covers the right half of the app.
        const QList<winmedia::ZWindow> windows = {{QRect(500, 0, 500, 1080), false}, {QRect(0, 0, 1000, 1000), true}};
        QVERIFY(regionOf(winmedia::visibleAppRects(windows, monitor)) == QRegion(QRect(0, 0, 500, 1000)));
    }

    void appRegionOtherWindowBelowHidesNothing()
    {
        const QRect monitor(0, 0, 1920, 1080);
        const QList<winmedia::ZWindow> windows = {{QRect(0, 0, 1000, 1000), true}, {QRect(500, 0, 500, 1080), false}};
        QVERIFY(regionOf(winmedia::visibleAppRects(windows, monitor)) == QRegion(QRect(0, 0, 1000, 1000)));
    }

    void appRegionFullyCoveredIsEmpty()
    {
        const QRect monitor(0, 0, 1920, 1080);
        const QList<winmedia::ZWindow> windows = {{QRect(0, 0, 3000, 2000), false}, {QRect(100, 100, 400, 300), true}};
        QVERIFY(winmedia::visibleAppRects(windows, monitor).isEmpty());
    }

    void appRegionSeveralWindowsOfTheApp()
    {
        const QRect monitor(0, 0, 1920, 1080);
        // A square of another program on top of two overlapping windows of the app: the app's windows do not hide each
        // other, the foreign square cuts a hole (200 x 200 of it lies over the app).
        const QList<winmedia::ZWindow> windows = {
            {QRect(200, 200, 400, 400), false}, {QRect(0, 0, 400, 400), true}, {QRect(100, 100, 300, 300), true}};
        const QList<QRect> visible = winmedia::visibleAppRects(windows, monitor);
        QCOMPARE(areaOf(visible), qint64(400 * 400 - 200 * 200));
        QVERIFY(regionOf(visible).contains(QPoint(10, 10)));
        QVERIFY(regionOf(visible).contains(QPoint(150, 390)));
        QVERIFY(!regionOf(visible).contains(QPoint(300, 300)));
        // A second app window that sticks out where nothing covers it adds to the picture.
        const QList<winmedia::ZWindow> more = {{QRect(200, 200, 400, 400), false}, {QRect(0, 0, 400, 400), true}, {QRect(380, 0, 100, 100), true}};
        QVERIFY(regionOf(winmedia::visibleAppRects(more, monitor)).contains(QPoint(450, 50)));
    }

    void appRegionOnAnOffsetMonitor()
    {
        // A second monitor left of the primary one: negative desktop coordinates.
        const QRect monitor(-1920, 0, 1920, 1080);
        const QList<winmedia::ZWindow> windows = {
            {QRect(-1700, 200, 100, 100), false},   // another program, over a part of the app
            {QRect(-2100, 100, 600, 400), true},    // the app, sticking out over the left edge of the monitor
            {QRect(100, 100, 500, 500), true},      // the app's window on the other monitor: not here
        };
        const QList<QRect> visible = winmedia::visibleAppRects(windows, monitor);
        QVERIFY(regionOf(visible) == QRegion(QRect(-1920, 100, 420, 400)).subtracted(QRect(-1700, 200, 100, 100)));
        // Nothing of the app on this monitor at all.
        const QList<winmedia::ZWindow> elsewhere = {{QRect(100, 100, 500, 500), true}};
        QVERIFY(winmedia::visibleAppRects(elsewhere, monitor).isEmpty());
    }

    void blackRectsAreEverythingButTheVisibleParts()
    {
        const QRect all(0, 0, 1920, 1080);
        // Odd sizes are widened to even edges (the chroma of NV12 covers 2x2 pixels), never narrowed.
        const QList<QRect> black = winmedia::blackRects({QRect(100, 100, 401, 301)}, all, all, QSize(1920, 1080));
        for (const QRect &rect : black) {
            QVERIFY2(rect.left() % 2 == 0 && rect.top() % 2 == 0 && rect.width() % 2 == 0 && rect.height() % 2 == 0,
                     qPrintable(QString::number(rect.left()) + u","_s + QString::number(rect.top())));
        }
        const QRegion region = regionOf(black);
        QVERIFY(!region.contains(QPoint(100, 100)));
        QVERIFY(!region.contains(QPoint(500, 400)));  // the last visible pixel
        QVERIFY(!region.contains(QPoint(501, 401)));  // widened to even
        QVERIFY(region.contains(QPoint(502, 401)));
        QVERIFY(region.contains(QPoint(99, 100)));
        QVERIFY(region.contains(QPoint(0, 0)));
        QVERIFY(region.contains(QPoint(1919, 1079)));
        QCOMPARE(areaOf(black), qint64(1920) * 1080 - 402 * 302);
        // Nothing visible (the app has no window, or it is covered): the whole video is black.
        QCOMPARE(areaOf(winmedia::blackRects({}, all, all, QSize(1920, 1080))), qint64(1920) * 1080);
    }

    void blackRectsFollowTheMonitorIntoTheVideo()
    {
        // A monitor at an offset, recorded into a video half its size: desktop pixels are halved.
        const QRect monitor(-1920, 0, 1920, 1080);
        const QList<QRect> black = winmedia::blackRects({QRect(-1920 + 100, 100, 200, 200)}, monitor, QRect(0, 0, 960, 540), QSize(960, 540));
        const QRegion region = regionOf(black);
        QVERIFY(!region.contains(QPoint(50, 50)));
        QVERIFY(!region.contains(QPoint(149, 149)));
        QVERIFY(region.contains(QPoint(150, 149)));
        QVERIFY(region.contains(QPoint(49, 50)));
        QCOMPARE(areaOf(black), qint64(960) * 540 - 100 * 100);

        // A picture with bars (the resolution changed to another shape): the bars are black, the monitor's picture is
        // inside `image`.
        const QRect image = winmedia::letterboxRect(QSize(1000, 500), QSize(1000, 1000));
        QCOMPARE(image, QRect(0, 250, 1000, 500));
        const QList<QRect> bars = winmedia::blackRects({QRect(0, 0, 1000, 500)}, QRect(0, 0, 1000, 500), image, QSize(1000, 1000));
        QCOMPARE(areaOf(bars), qint64(1000) * 500);
        QVERIFY(regionOf(bars).contains(QPoint(10, 10)));
        QVERIFY(!regionOf(bars).contains(QPoint(10, 300)));
    }

    void nv12IsBlackedOutInTheGivenRectangles()
    {
        QByteArray nv12(8 * 8 * 3 / 2, 0);
        std::memset(nv12.data(), 200, 8 * 8);        // luma
        std::memset(nv12.data() + 64, 50, 8 * 4);    // chroma
        winmedia::blackOutNv12(reinterpret_cast<quint8 *>(nv12.data()), 8, 8, {QRect(0, 0, 4, 4), QRect(4, 4, 4, 4)});
        const auto y = [&nv12](int x, int row) { return quint8(nv12.at(row * 8 + x)); };
        const auto uv = [&nv12](int byte, int row) { return quint8(nv12.at(64 + row * 8 + byte)); };
        QCOMPARE(y(0, 0), quint8(16));
        QCOMPARE(y(3, 3), quint8(16));
        QCOMPARE(y(4, 0), quint8(200));
        QCOMPARE(y(0, 4), quint8(200));
        QCOMPARE(y(4, 4), quint8(16));
        QCOMPARE(y(7, 7), quint8(16));
        QCOMPARE(uv(0, 0), quint8(128));
        QCOMPARE(uv(3, 1), quint8(128));
        QCOMPARE(uv(4, 0), quint8(50));
        QCOMPARE(uv(4, 2), quint8(128));
        QCOMPARE(uv(7, 3), quint8(128));
        QCOMPARE(uv(0, 2), quint8(50));
    }

    // --- Turned monitors and pictures of another size ---

    void rotationFromTheDriver()
    {
        using winmedia::Rotation;
        QCOMPARE(winmedia::rotationFromDxgi(0), Rotation::None); // unspecified
        QCOMPARE(winmedia::rotationFromDxgi(1), Rotation::None); // identity
        QCOMPARE(winmedia::rotationFromDxgi(2), Rotation::Rotate90);
        QCOMPARE(winmedia::rotationFromDxgi(3), Rotation::Rotate180);
        QCOMPARE(winmedia::rotationFromDxgi(4), Rotation::Rotate270);

        // A portrait monitor (1080 x 1920 on the desktop) whose image lies on its side: turned.
        QCOMPARE(winmedia::imageRotation(Rotation::Rotate90, QSize(1920, 1080), QSize(1080, 1920)), Rotation::Rotate90);
        QCOMPARE(winmedia::imageRotation(Rotation::Rotate270, QSize(1920, 1080), QSize(1080, 1920)), Rotation::Rotate270);
        // The same monitor with an image that already is upright: left alone.
        QCOMPARE(winmedia::imageRotation(Rotation::Rotate90, QSize(1080, 1920), QSize(1080, 1920)), Rotation::None);
        // Half a turn does not change the shape and is always applied.
        QCOMPARE(winmedia::imageRotation(Rotation::Rotate180, QSize(1920, 1080), QSize(1920, 1080)), Rotation::Rotate180);
        QCOMPARE(winmedia::imageRotation(Rotation::None, QSize(1920, 1080), QSize(1920, 1080)), Rotation::None);
        // A square cannot tell: the driver's word counts.
        QCOMPARE(winmedia::imageRotation(Rotation::Rotate90, QSize(1000, 1000), QSize(1000, 1000)), Rotation::Rotate90);
    }

    void uprightSizeSwapsForQuarterTurns()
    {
        using winmedia::Rotation;
        QCOMPARE(winmedia::uprightSize(QSize(1920, 1080), Rotation::None), QSize(1920, 1080));
        QCOMPARE(winmedia::uprightSize(QSize(1920, 1080), Rotation::Rotate90), QSize(1080, 1920));
        QCOMPARE(winmedia::uprightSize(QSize(1920, 1080), Rotation::Rotate180), QSize(1920, 1080));
        QCOMPARE(winmedia::uprightSize(QSize(1920, 1080), Rotation::Rotate270), QSize(1080, 1920));
    }

    void turnedPicturesStandUpright()
    {
        using winmedia::Rotation;
        // The image of the monitor: 3 wide, 2 high.    A B C   with A = 1, B = 2, C = 3, D = 11, E = 12, F = 13
        //                                              D E F
        const QByteArray image = labelled(3, 2);
        const auto draw = [&image](Rotation rotation, int w, int h) {
            QByteArray out(w * h * 4, 0);
            winmedia::drawUpright(reinterpret_cast<const quint8 *>(image.constData()), 3 * 4, QSize(3, 2), rotation,
                                  reinterpret_cast<quint8 *>(out.data()), w * 4, QRect(0, 0, w, h));
            return blues(out, w, h);
        };
        QCOMPARE(draw(Rotation::None, 3, 2), (QList<int>{1, 2, 3, 11, 12, 13}));
        // A quarter turn clockwise: the bottom row becomes the left column.
        QCOMPARE(draw(Rotation::Rotate90, 2, 3), (QList<int>{11, 1, 12, 2, 13, 3}));
        QCOMPARE(draw(Rotation::Rotate180, 3, 2), (QList<int>{13, 12, 11, 3, 2, 1}));
        // A quarter turn counterclockwise: the right column becomes the top row.
        QCOMPARE(draw(Rotation::Rotate270, 2, 3), (QList<int>{3, 13, 2, 12, 1, 11}));
    }

    void drawUprightOnlyTouchesItsRectangle()
    {
        const QByteArray image = labelled(3, 2);
        QByteArray out(4 * 5 * 4, char(0x55));
        winmedia::drawUpright(reinterpret_cast<const quint8 *>(image.constData()), 3 * 4, QSize(3, 2), winmedia::Rotation::Rotate90,
                              reinterpret_cast<quint8 *>(out.data()), 4 * 4, QRect(1, 1, 2, 3));
        const QList<int> got = blues(out, 4, 5);
        const int marker = 0x55;
        const QList<int> expected = {marker, marker, marker, marker,
                                     marker, 11, 1, marker,
                                     marker, 12, 2, marker,
                                     marker, 13, 3, marker,
                                     marker, marker, marker, marker};
        QCOMPARE(got, expected);
    }

    void scaledPicturesKeepTheirColour()
    {
        // 2x2 of one colour into 4x4 of a 6x6 picture: every pixel of the rectangle has the colour, the rest is untouched.
        const QByteArray image = solid(2, 2, 8, 10, 20, 30);
        QByteArray out(6 * 6 * 4, 0);
        winmedia::drawUpright(reinterpret_cast<const quint8 *>(image.constData()), 8, QSize(2, 2), winmedia::Rotation::None,
                              reinterpret_cast<quint8 *>(out.data()), 6 * 4, QRect(1, 1, 4, 4));
        for (int y = 0; y < 6; ++y)
            for (int x = 0; x < 6; ++x) {
                const uchar *p = reinterpret_cast<const uchar *>(out.constData()) + (y * 6 + x) * 4;
                const bool inside = x >= 1 && x < 5 && y >= 1 && y < 5;
                QCOMPARE(int(p[0]), inside ? 10 : 0);
                QCOMPARE(int(p[1]), inside ? 20 : 0);
                QCOMPARE(int(p[2]), inside ? 30 : 0);
            }
        // A turned monitor that is also smaller than the video: the scaled path turns it too (3x2 image -> 2x3 upright).
        const QByteArray labels = labelled(3, 2);
        QByteArray turned(4 * 6 * 4, 0);
        winmedia::drawUpright(reinterpret_cast<const quint8 *>(labels.constData()), 3 * 4, QSize(3, 2), winmedia::Rotation::Rotate90,
                              reinterpret_cast<quint8 *>(turned.data()), 4 * 4, QRect(0, 0, 4, 6));
        const QList<int> values = blues(turned, 4, 6);
        // Left column comes from D (11), A (1) reading downwards in the first two sample columns, so the top left is
        // near D and the top right near A; the bottom row is near F and C.
        QVERIFY(values.at(0) > 5 && values.at(0) <= 11);
        QVERIFY(values.at(3) >= 1 && values.at(3) < 7);
        QVERIFY(values.at(5 * 4) > 8);
        QVERIFY(values.at(5 * 4 + 3) < values.at(5 * 4));
    }

    void letterboxKeepsTheProportions()
    {
        QCOMPARE(winmedia::letterboxRect(QSize(1920, 1080), QSize(1920, 1080)), QRect(0, 0, 1920, 1080));
        // A squarer screen in a wide video: bars left and right.
        QCOMPARE(winmedia::letterboxRect(QSize(1280, 1024), QSize(1920, 1080)), QRect(285, 0, 1350, 1080));
        // A portrait screen in a landscape video.
        QCOMPARE(winmedia::letterboxRect(QSize(1080, 1920), QSize(1920, 1080)), QRect(656, 0, 608, 1080));
        // A smaller screen is scaled up to fit.
        QCOMPARE(winmedia::letterboxRect(QSize(640, 480), QSize(1280, 720)), QRect(160, 0, 960, 720));
        // A wider one gets bars above and below.
        QCOMPARE(winmedia::letterboxRect(QSize(2560, 1080), QSize(1920, 1080)), QRect(0, 135, 1920, 810));
        QVERIFY(winmedia::letterboxRect(QSize(), QSize(1920, 1080)).isEmpty());
        QVERIFY(winmedia::letterboxRect(QSize(1920, 1080), QSize()).isEmpty());
    }

    // --- Choosing the screen ---

    void aScreenThatIsGoneIsNotFound()
    {
        QVERIFY(!winmedia::screenExists(u"\\\\.\\DISPLAY_NOT_THERE"_s));
    }

    void startOnAScreenThatIsGoneFailsAtOnce()
    {
        WinRecorder rec;
        if (const QString reason = rec.unavailableReason(); !reason.isEmpty())
            QSKIP(qPrintable(reason));
        QSignalSpy failed(&rec, &Recorder::failed);
        QSignalSpy started(&rec, &Recorder::started);
        RecordingOptions options;
        options.microphone = false;
        options.computerSound = false;
        options.screen = u"\\\\.\\DISPLAY_NOT_THERE"_s;
        rec.start(options);
        QCOMPARE(failed.size(), 1);
        QCOMPARE(failed.at(0).at(0).toString(), u"That screen isn't connected anymore. Choose another one in the panel."_s);
        QCOMPARE(started.size(), 0);
        QVERIFY(rec.captureRect().isEmpty());
    }

    // Records only this test's own window for two seconds and decodes a frame: everything but the window is black.
    void liveOnlyThisApp()
    {
        if (qEnvironmentVariable("REELBRIEF_LIVE_CAPTURE") != u"1")
            QSKIP("Set REELBRIEF_LIVE_CAPTURE=1 on a desktop session to record the real screen.");
        const QString ffmpeg = tools::find(u"ffmpeg"_s);
        if (ffmpeg.isEmpty())
            QSKIP("ffmpeg is not installed.");
        WinRecorder rec;
        if (const QString reason = rec.unavailableReason(); !reason.isEmpty())
            QSKIP(qPrintable(reason));

        ColourWindow window(100, 100, 480, 320, RGB(255, 0, 0));
        QVERIFY(window.valid());
        QTest::qWait(500); // painted and composed

        // The primary monitor by its device name, which also covers choosing a screen.
        MONITORINFOEXW monitor{};
        monitor.cbSize = sizeof(monitor);
        QVERIFY(GetMonitorInfoW(MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY), &monitor));

        bool started = false;
        bool done = false;
        QString failure;
        RecordingResult result;
        connect(&rec, &Recorder::started, &rec, [&](qint64) { started = true; });
        connect(&rec, &Recorder::finished, &rec, [&](const RecordingResult &r) {
            result = r;
            done = true;
        });
        connect(&rec, &Recorder::failed, &rec, [&](const QString &message) { failure = message; });

        RecordingOptions options;
        options.microphone = false;
        options.computerSound = false;
        options.screen = QString::fromWCharArray(monitor.szDevice);
        options.onlyAppPath = appwindows::imagePath(quint32(GetCurrentProcessId()));
        QVERIFY(!options.onlyAppPath.isEmpty());
        rec.start(options);
        QTRY_VERIFY_WITH_TIMEOUT(started || !failure.isEmpty(), 20000);
        QVERIFY2(failure.isEmpty(), qPrintable(failure));
        QTest::qWait(2000);
        rec.stop();
        QTRY_VERIFY_WITH_TIMEOUT(done || !failure.isEmpty(), 60000);
        QVERIFY2(failure.isEmpty(), qPrintable(failure));
        QVERIFY2(result.ok, qPrintable(result.error));

        const QRect monitorRect = rec.captureRect();
        QCOMPARE(monitorRect.topLeft(), QPoint(monitor.rcMonitor.left, monitor.rcMonitor.top));
        const int w = result.videoWidth;
        const int h = result.videoHeight;
        QVERIFY(w > 0 && h > 0);
        // One frame, as raw RGB.
        QProcess decode;
        decode.start(ffmpeg, {u"-v"_s, u"error"_s, u"-ss"_s, u"1"_s, u"-i"_s, result.filePath, u"-frames:v"_s, u"1"_s, u"-f"_s,
                              u"rawvideo"_s, u"-pix_fmt"_s, u"rgb24"_s, u"-"_s});
        QVERIFY(decode.waitForFinished(30000));
        const QByteArray raw = decode.readAllStandardOutput();
        QCOMPARE(raw.size(), w * h * 3);
        const auto pixel = [&raw, w](int x, int y) {
            const uchar *p = reinterpret_cast<const uchar *>(raw.constData()) + (y * w + x) * 3;
            return QColor(p[0], p[1], p[2]);
        };

        // The window in video pixels (the video is the monitor at its own size).
        QCOMPARE(w, monitorRect.width() & ~1);
        const QRect shown = window.rect().translated(-monitorRect.topLeft());
        // Inside: the window's colour.
        for (const QPoint &p : {shown.topLeft() + QPoint(30, 30), shown.topRight() + QPoint(-30, 30), shown.bottomLeft() + QPoint(30, -30),
                                shown.center()}) {
            const QColor c = pixel(p.x(), p.y());
            QVERIFY2(c.red() > 200 && c.green() < 60 && c.blue() < 60, qPrintable(u"inside %1,%2: %3"_s.arg(p.x()).arg(p.y()).arg(c.name())));
        }
        // Outside, a few pixels away from its edge (video compression blurs the edge): black, all over the screen.
        const QRect margin = shown.adjusted(-16, -16, 16, 16);
        int checked = 0;
        for (int y = 4; y < h; y += 37)
            for (int x = 4; x < w; x += 41) {
                if (margin.contains(x, y))
                    continue;
                const QColor c = pixel(x, y);
                QVERIFY2(c.red() < 40 && c.green() < 40 && c.blue() < 40, qPrintable(u"outside %1,%2: %3"_s.arg(x).arg(y).arg(c.name())));
                ++checked;
            }
        QVERIFY(checked > 100);

        rec.releaseRecording();
        QFile::remove(result.filePath);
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
