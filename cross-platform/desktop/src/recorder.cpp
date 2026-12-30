#include "recorder.h"

#include "tools.h"

#if defined(REELBRIEF_HAVE_GSR)
#include "gsrrecorder.h"
#elif defined(REELBRIEF_HAVE_WIN_RECORDER)
#include "winrecorder.h"
#endif

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QStandardPaths>

using namespace Qt::StringLiterals;

namespace recorder {

QStringList audioTrackTitles(const RecordingOptions &options)
{
    QStringList titles;
    if (options.microphone)
        titles << kMicrophoneTitle;
    if (options.computerSound)
        titles << kComputerSoundTitle;
    return titles;
}

QStringList gsrArguments(const GsrCapture &capture)
{
    QStringList args;
    if (capture.monitor.isEmpty())
        args << u"-w"_s << u"portal"_s << u"-restore-portal-session"_s << u"yes"_s
             << u"-portal-session-token-filepath"_s << capture.tokenFile;
    else
        args << u"-w"_s << capture.monitor;
    args << u"-f"_s << u"30"_s << u"-k"_s << u"h264"_s << u"-fm"_s << u"cfr"_s << u"-q"_s << u"medium"_s
         // The final file is an .mp4: AAC plays everywhere, Opus (gpu-screen-recorder's default) does not.
         << u"-ac"_s << u"aac"_s << u"-write-first-frame-ts"_s << u"yes"_s;
    // One `-a` per switch, microphone first: that is the track order of the file.
    if (capture.options.microphone)
        args << u"-a"_s << u"default_input"_s;
    if (capture.options.computerSound)
        args << u"-a"_s << u"default_output"_s;
    args << u"-o"_s << capture.output;
    return args;
}

QStringList remuxArguments(const QString &input, const QString &output, const RecordingOptions &options)
{
    // `-n`: never overwrite. The output is a name this run owns, so a file there is a bug, not something to replace.
    QStringList args = {u"-n"_s, u"-hide_banner"_s, u"-loglevel"_s, u"error"_s, u"-i"_s, input,
                        u"-map"_s, u"0"_s, u"-c"_s, u"copy"_s};
    const QStringList titles = audioTrackTitles(options);
    for (int i = 0; i < titles.size(); ++i) {
        const QString track = u"a:%1"_s.arg(i);
        // `title` names the track in Matroska; the MP4 muxer drops it, so the same text goes into the
        // handler name, which MP4 keeps. Readers look at title first, then handler_name.
        args << u"-metadata:s:%1"_s.arg(track) << u"title=%1"_s.arg(titles.at(i))
             << u"-metadata:s:%1"_s.arg(track) << u"handler_name=%1"_s.arg(titles.at(i))
             // The first track (the microphone when there is one) is the one players start with.
             << u"-disposition:%1"_s.arg(track) << (i == 0 ? u"default"_s : u"0"_s);
    }
    args << output;
    return args;
}

QStringList winMuxArguments(const QString &video, const QString &micWav, const QString &soundWav, const QString &output,
                            const RecordingOptions &options)
{
    // Same conventions as remuxArguments: `-n` (the output is a name this run owns), titles in both `title` and
    // `handler_name`, the first audio track is the default one.
    QStringList args = {u"-n"_s, u"-hide_banner"_s, u"-loglevel"_s, u"error"_s, u"-i"_s, video};
    // Input 0 is the video; the WAVs follow in track order.
    if (options.microphone)
        args << u"-i"_s << micWav;
    if (options.computerSound)
        args << u"-i"_s << soundWav;
    args << u"-map"_s << u"0:v:0"_s;
    const int inputs = int(options.microphone) + int(options.computerSound);
    for (int i = 1; i <= inputs; ++i)
        args << u"-map"_s << u"%1:a:0"_s.arg(i);
    // The video is already H.264. The WAVs are in whatever format the device mixes (float, up to 7.1, 44.1 to 192
    // kHz): AAC at 48 kHz stereo plays everywhere, and `aac` is in every ffmpeg build, LGPL ones included.
    args << u"-c:v"_s << u"copy"_s;
    const QStringList titles = audioTrackTitles(options);
    if (!titles.isEmpty())
        args << u"-c:a"_s << u"aac"_s << u"-b:a"_s << u"160k"_s << u"-ar"_s << u"48000"_s << u"-ac"_s << u"2"_s;
    for (int i = 0; i < titles.size(); ++i) {
        const QString track = u"a:%1"_s.arg(i);
        args << u"-metadata:s:%1"_s.arg(track) << u"title=%1"_s.arg(titles.at(i))
             << u"-metadata:s:%1"_s.arg(track) << u"handler_name=%1"_s.arg(titles.at(i))
             << u"-disposition:%1"_s.arg(track) << (i == 0 ? u"default"_s : u"0"_s);
    }
    // The intermediate video has its index at the end; the final file is played from disk and by browsers.
    args << u"-movflags"_s << u"+faststart"_s << output;
    return args;
}

std::optional<qint64> parseFirstFrameTs(const QByteArray &contents)
{
    // A header line ("monotonic_microsec<TAB>realtime_microsec") and then one line of two numbers. Only
    // complete lines count: the file may be seen while it is being written.
    const int lastNewline = int(contents.lastIndexOf('\n'));
    if (lastNewline < 0)
        return std::nullopt;
    for (const QByteArray &line : contents.left(lastNewline).split('\n')) {
        const QList<QByteArray> parts = line.simplified().split(' ');
        if (parts.size() != 2)
            continue;
        bool okMono = false, okReal = false;
        parts.at(0).toLongLong(&okMono);
        const qint64 realtimeUs = parts.at(1).toLongLong(&okReal);
        if (okMono && okReal && realtimeUs > 0)
            return realtimeUs / 1000;
    }
    return std::nullopt;
}

QString monitorFromHyprctl(const QByteArray &json)
{
    const QJsonArray monitors = QJsonDocument::fromJson(json).array();
    QString first;
    for (const QJsonValue &value : monitors) {
        const QJsonObject monitor = value.toObject();
        const QString name = monitor.value(u"name"_s).toString();
        if (name.isEmpty())
            continue;
        if (monitor.value(u"focused"_s).toBool())
            return name;
        if (first.isEmpty())
            first = name;
    }
    return first;
}

QString firstMonitorFromGsrList(const QString &text)
{
    for (const QString &line : text.split(u'\n', Qt::SkipEmptyParts)) {
        const QString name = line.section(u'|', 0, 0).trimmed();
        if (!name.isEmpty())
            return name;
    }
    return {};
}

CaptureMode captureMode(const QString &captureOverride, const QString &sessionType, bool waylandDisplay, bool x11Display)
{
    if (captureOverride == u"monitor")
        return CaptureMode::Monitor;
    const QString type = sessionType.toLower();
    // The session type is authoritative; without it (a bare tty, ssh, a minimal launcher) a display decides.
    const bool x11 = type == u"x11" || (type != u"wayland" && !waylandDisplay && x11Display);
    return x11 ? CaptureMode::Screen : CaptureMode::Portal;
}

QString reserveRecordingStem(const QString &dir, const QString &baseName, const std::function<void(const QString &)> &beforeClaim)
{
    // Every file a recording can leave behind counts as taken: a kept .mkv or a finished .mp4 keeps its name.
    static const QStringList kTaken = {u".mkv"_s,       u".mkv.ts"_s,    u".partial.mp4"_s, u".mp4"_s,
                                       u".video.mp4"_s, u".mic.wav"_s,   u".sound.wav"_s};
    const auto taken = [](const QString &stem) {
        for (const QString &suffix : kTaken)
            if (QFile::exists(stem + suffix))
                return true;
        return false;
    };
    for (int n = 1; n <= 1000; ++n) {
        const QString stem = dir + u'/' + baseName + (n == 1 ? QString() : u"-%1"_s.arg(n));
        if (taken(stem))
            continue;
        if (beforeClaim)
            beforeClaim(stem);
        // NewOnly: creating the claim fails when anyone else already holds this name, so two instances
        // starting in the same second cannot both pass.
        QFile claim(stem + kReservationSuffix);
        if (!claim.open(QIODevice::WriteOnly | QIODevice::NewOnly))
            continue;
        // A recording that finished and released its claim between the look above and ours leaves files behind
        // that we did not see: look again now that nobody else can take the name.
        if (!taken(stem))
            return stem;
        claim.close();
        QFile::remove(stem + kReservationSuffix);
    }
    return {};
}

VideoProbe probeVideo(const QString &file)
{
    const QString ffprobe = tools::find(u"ffprobe"_s);
    if (ffprobe.isEmpty())
        return VideoProbe::Unknown;
    QProcess process;
    process.setStandardInputFile(QProcess::nullDevice());
    process.start(ffprobe, {u"-v"_s, u"error"_s, u"-show_entries"_s, u"stream=codec_type"_s, u"-of"_s, u"json"_s, file});
    if (!process.waitForFinished(3000)) {
        process.kill();
        process.waitForFinished(1000);
        return VideoProbe::Unknown;
    }
    // NoVideo needs ffprobe's own word for it: it ran and exited 0, and its answer lists the file's streams, none
    // of them video. A crash, a failure exit (also what an unreadable or half-written file gives) or an answer
    // that cannot be read tells nothing about the picture.
    if (process.exitStatus() != QProcess::NormalExit || process.exitCode() != 0)
        return VideoProbe::Unknown;
    const QJsonDocument answer = QJsonDocument::fromJson(process.readAllStandardOutput());
    if (!answer.isObject() || !answer.object().value(u"streams"_s).isArray())
        return VideoProbe::Unknown;
    for (const QJsonValue &stream : answer.object().value(u"streams"_s).toArray())
        if (stream.toObject().value(u"codec_type"_s).toString() == u"video")
            return VideoProbe::Video;
    return VideoProbe::NoVideo;
}

} // namespace recorder

namespace {

// Tests: no capture at all. Starts and stops immediately (synchronously, so a test can follow the state
// without waiting) and writes nothing.
class FakeRecorder : public Recorder {
public:
    FakeRecorder(bool available, QObject *parent) : Recorder(parent), m_available(available) {}

    QString unavailableReason() const override { return m_available ? QString() : recorder::kNeedsGsr; }

    void start(const RecordingOptions &options) override
    {
        m_options = options;
        m_startEpochMs = QDateTime::currentMSecsSinceEpoch();
        emit started(m_startEpochMs);
    }

    void stop() override
    {
        RecordingResult result;
        result.ok = true;
        result.filePath = QDir::temp().filePath(u"reelbrief-fake-recording.mp4"_s);
        result.startEpochMs = m_startEpochMs;
        result.microphone = m_options.microphone;
        result.computerSound = m_options.computerSound;
        result.error = qEnvironmentVariable("REELBRIEF_FAKE_RESULT_ERROR");
        emit finished(result);
    }

private:
    bool m_available;
    RecordingOptions m_options;
    qint64 m_startEpochMs = 0;
};

#if !defined(REELBRIEF_HAVE_GSR) && !defined(REELBRIEF_HAVE_WIN_RECORDER)
// No capture backend on this platform yet.
class UnavailableRecorder : public Recorder {
public:
    using Recorder::Recorder;
    QString unavailableReason() const override { return u"Recording isn't available on this system yet."_s; }
    void start(const RecordingOptions &) override { emit failed(unavailableReason()); }
    void stop() override { emit finished({}); }
};
#endif

} // namespace

Recorder *createRecorder(QObject *parent)
{
    if (const QString fake = qEnvironmentVariable("REELBRIEF_FAKE_RECORDER"); !fake.isEmpty() && fake != u"0")
        return new FakeRecorder(fake != u"unavailable", parent);
#if defined(REELBRIEF_HAVE_GSR)
    return new GsrRecorder(parent);
#elif defined(REELBRIEF_HAVE_WIN_RECORDER)
    return new WinRecorder(parent);
#else
    return new UnavailableRecorder(parent);
#endif
}
