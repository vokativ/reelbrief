#include "waylandwindowrecorder.h"
#include "screencastportal.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QStandardPaths>

using namespace Qt::StringLiterals;

std::optional<GstEncoderChoice> selectWaylandEncoder(const QStringList &availableElements)
{
    const auto has = [&](const QString &el) { return availableElements.contains(el); };
    if (!has(u"pipewiresrc"_s) || !has(u"videoconvert"_s) || !has(u"videorate"_s)
        || !has(u"videoscale"_s) || !has(u"matroskamux"_s)) {
        return std::nullopt;
    }
    const bool hasH264Parse = has(u"h264parse"_s);
    const auto withH264Parse = [&](QStringList pipe) {
        if (hasH264Parse)
            pipe << u"!"_s << u"h264parse"_s;
        return pipe;
    };
    if (has(u"vah264enc"_s))
        return GstEncoderChoice{u"vah264enc"_s, u"h264"_s, 30, false, withH264Parse({u"vah264enc"_s})};
    if (has(u"vaapih264enc"_s))
        return GstEncoderChoice{u"vaapih264enc"_s, u"h264"_s, 30, false, withH264Parse({u"vaapih264enc"_s})};
    if (has(u"nvh264enc"_s))
        return GstEncoderChoice{u"nvh264enc"_s, u"h264"_s, 30, false, withH264Parse({u"nvh264enc"_s})};
    if (has(u"x264enc"_s)) {
        return GstEncoderChoice{
            u"x264enc"_s, u"h264"_s, 15, false,
            withH264Parse({u"x264enc"_s, u"tune=zerolatency"_s, u"speed-preset=veryfast"_s, u"key-int-max=30"_s})};
    }
    if (has(u"openh264enc"_s))
        return GstEncoderChoice{u"openh264enc"_s, u"h264"_s, 15, false, withH264Parse({u"openh264enc"_s})};
    if (has(u"vp8enc"_s)) {
        return GstEncoderChoice{
            u"vp8enc"_s, u"vp8"_s, 15, true,
            {u"vp8enc"_s, u"deadline=1"_s, u"cpu-used=8"_s, u"keyframe-max-dist=30"_s}};
    }
    return std::nullopt;
}

QString selectWaylandAudioEncoder(const QStringList &availableElements)
{
    if (!availableElements.contains(u"pulsesrc"_s) || !availableElements.contains(u"audioconvert"_s)
        || !availableElements.contains(u"audioresample"_s)) {
        return {};
    }
    if (availableElements.contains(u"opusenc"_s))
        return u"opusenc"_s;
    if (availableElements.contains(u"flacenc"_s))
        return u"flacenc"_s;
    if (availableElements.contains(u"vorbisenc"_s))
        return u"vorbisenc"_s;
    return {};
}

QStringList gstWindowPipelineArgs(int pwFd, quint32 nodeId, const QSize &initialSize,
                                  const GstEncoderChoice &encoder,
                                  const RecordingOptions &options,
                                  const QString &micDevice,
                                  const QString &monitorDevice,
                                  const QString &outputMkv,
                                  const QString &audioEncoderElement)
{
    QStringList args;
    args << u"-e"_s
         << u"matroskamux"_s << u"name=mux"_s
         << u"!"_s << u"filesink"_s << u"location=%1"_s.arg(outputMkv)
         << u"pipewiresrc"_s;
    if (pwFd >= 0)
        args << u"fd=%1"_s.arg(pwFd);
    args << u"path=%1"_s.arg(nodeId)
         << u"do-timestamp=true"_s
         << u"keepalive-time=1000"_s
         << u"!"_s << u"video/x-raw"_s
         << u"!"_s << u"videoconvert"_s
         << u"!"_s << u"videorate"_s
         << u"!"_s << u"videoscale"_s << u"add-borders=true"_s;

    QString outCaps = u"video/x-raw"_s;
    if (initialSize.width() > 0 && initialSize.height() > 0) {
        const int evenW = qMax(2, initialSize.width() & ~1);
        const int evenH = qMax(2, initialSize.height() & ~1);
        outCaps += u",width=%1,height=%2"_s.arg(evenW).arg(evenH);
    }
    outCaps += u",framerate=%1/1"_s.arg(encoder.fps > 0 ? encoder.fps : 30);
    args << u"!"_s << outCaps
         << u"!"_s;
    args.append(encoder.encoderPipeline);
    args << u"!"_s << u"queue"_s << u"!"_s << u"mux.video_0"_s;

    int audioPad = 0;
    const auto addAudioBranch = [&](const QString &device) {
        args << u"pulsesrc"_s << u"device=%1"_s.arg(device) << u"do-timestamp=true"_s
             << u"!"_s << u"audioconvert"_s
             << u"!"_s << u"audioresample"_s
             << u"!"_s << audioEncoderElement
             << u"!"_s << u"queue"_s << u"!"_s << u"mux.audio_%1"_s.arg(audioPad++);
    };
    if (!audioEncoderElement.isEmpty()) {
        if (options.microphone && !micDevice.isEmpty())
            addAudioBranch(micDevice);
        if (options.computerSound && !monitorDevice.isEmpty())
            addAudioBranch(monitorDevice);
    }
    return args;
}

QStringList waylandRemuxArguments(const QString &inputMkv, const QString &outputMp4,
                                  const RecordingOptions &options, bool transcodeVideo)
{
    QStringList args = {u"-n"_s, u"-hide_banner"_s, u"-loglevel"_s, u"error"_s, u"-i"_s, inputMkv,
                        u"-map"_s, u"0:v:0"_s};
    const QStringList titles = recorder::audioTrackTitles(options);
    for (int i = 0; i < titles.size(); ++i)
        args << u"-map"_s << u"0:a:%1?"_s.arg(i);
    if (transcodeVideo) {
        args << u"-c:v"_s << u"libx264"_s << u"-preset"_s << u"veryfast"_s
             << u"-crf"_s << u"22"_s << u"-pix_fmt"_s << u"yuv420p"_s;
    } else {
        args << u"-c:v"_s << u"copy"_s;
    }
    if (!titles.isEmpty())
        args << u"-c:a"_s << u"aac"_s << u"-b:a"_s << u"160k"_s << u"-ar"_s << u"48000"_s << u"-ac"_s << u"2"_s;
    for (int i = 0; i < titles.size(); ++i) {
        const QString track = u"a:%1"_s.arg(i);
        args << u"-metadata:s:%1"_s.arg(track) << u"title=%1"_s.arg(titles.at(i))
             << u"-metadata:s:%1"_s.arg(track) << u"handler_name=%1"_s.arg(titles.at(i))
             << u"-disposition:%1"_s.arg(track) << (i == 0 ? u"default"_s : u"0"_s);
    }
    args << u"-movflags"_s << u"+faststart"_s << outputMp4;
    return args;
}

#if defined(Q_OS_LINUX) && defined(REELBRIEF_HAVE_DBUS)

#include <QDBusUnixFileDescriptor>
#include <QGuiApplication>

#include <csignal>
#include <fcntl.h>
#include <sys/types.h>
#include <unistd.h>

namespace {
constexpr int kMaxErrBytes = 4096;
constexpr qint64 kMinMkvBytesForStarted = 4096;

void appendCapped(QByteArray &buffer, const QByteArray &more)
{
    buffer += more;
    if (buffer.size() > kMaxErrBytes)
        buffer.remove(0, buffer.size() - kMaxErrBytes);
}

QString lastLine(const QByteArray &text)
{
    const QStringList lines = QString::fromLocal8Bit(text).split(u'\n', Qt::SkipEmptyParts);
    return lines.isEmpty() ? QString() : lines.last().trimmed();
}

QString dataDir()
{
    return QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
}

QString runShortQuery(const QString &program, const QStringList &args)
{
    if (QStandardPaths::findExecutable(program).isEmpty())
        return {};
    QProcess p;
    p.setStandardInputFile(QProcess::nullDevice());
    p.start(program, args);
    if (!p.waitForFinished(2000) || p.exitStatus() != QProcess::NormalExit || p.exitCode() != 0) {
        if (p.state() != QProcess::NotRunning) {
            p.kill();
            p.waitForFinished(500);
        }
        return {};
    }
    return QString::fromLocal8Bit(p.readAllStandardOutput()).trimmed();
}

QStringList probeGstElements()
{
    const QString inspect = QStandardPaths::findExecutable(u"gst-inspect-1.0"_s);
    if (inspect.isEmpty())
        return {};
    static const QStringList kCandidates = {
        u"pipewiresrc"_s, u"videoconvert"_s, u"videorate"_s, u"videoscale"_s, u"matroskamux"_s,
        u"h264parse"_s, u"vah264enc"_s, u"vaapih264enc"_s, u"nvh264enc"_s, u"x264enc"_s,
        u"openh264enc"_s, u"vp8enc"_s, u"pulsesrc"_s, u"audioconvert"_s, u"audioresample"_s,
        u"opusenc"_s, u"flacenc"_s, u"vorbisenc"_s,
    };
    QStringList found;
    for (const QString &el : kCandidates) {
        QProcess p;
        p.setStandardOutputFile(QProcess::nullDevice());
        p.setStandardErrorFile(QProcess::nullDevice());
        p.start(inspect, {el});
        if (p.waitForFinished(1500) && p.exitStatus() == QProcess::NormalExit && p.exitCode() == 0)
            found << el;
    }
    return found;
}
} // namespace

WaylandWindowRecorder::WaylandWindowRecorder(QObject *parent) : Recorder(parent)
{
    m_portal = new ScreenCastPortal(this);
    connect(m_portal, &ScreenCastPortal::availabilityChanged, this, &WaylandWindowRecorder::readinessChanged);
    connect(m_portal, &ScreenCastPortal::streamReady, this, &WaylandWindowRecorder::onStreamReady);
    connect(m_portal, &ScreenCastPortal::cancelled, this, &WaylandWindowRecorder::onPortalCancelled);
    connect(m_portal, &ScreenCastPortal::failed, this, &WaylandWindowRecorder::onPortalFailed);
    connect(m_portal, &ScreenCastPortal::sessionClosed, this, &WaylandWindowRecorder::onPortalSessionClosed);

    m_gst.setStandardOutputFile(QProcess::nullDevice());
    connect(&m_gst, &QProcess::readyReadStandardError, this, [this] { appendCapped(m_gstErr, m_gst.readAllStandardError()); });
    connect(&m_gst, &QProcess::started, this, [this] {
        m_gstGroup = m_gst.processId();
        closePendingFd();
    });
    connect(&m_gst, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart && (m_state == State::Starting || m_state == State::Stopping)) {
            closePendingFd();
            fail(u"Window capture needs GStreamer (gst-launch-1.0)."_s);
        }
    });
    connect(&m_gst, &QProcess::finished, this, &WaylandWindowRecorder::onGstFinished);

    m_ffmpeg.setStandardOutputFile(QProcess::nullDevice());
    connect(&m_ffmpeg, &QProcess::readyReadStandardError, this, [this] { appendCapped(m_ffmpegErr, m_ffmpeg.readAllStandardError()); });
    connect(&m_ffmpeg, &QProcess::finished, this, &WaylandWindowRecorder::onFfmpegFinished);
    connect(&m_ffmpeg, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart && m_state == State::Remuxing) {
            RecordingResult result;
            result.error = recorder::kNeedsFfmpeg;
            result.filePath = m_mkv;
            result.startEpochMs = m_startEpochMs;
            finish(result);
        }
    });

    m_poll.setInterval(80);
    connect(&m_poll, &QTimer::timeout, this, &WaylandWindowRecorder::pollOutput);

    m_escalate.setSingleShot(true);
    connect(&m_escalate, &QTimer::timeout, this, [this] {
        if (m_gst.state() == QProcess::NotRunning)
            return;
        if (m_escalation++ == 0) {
            if (m_gstGroup > 0)
                ::kill(-pid_t(m_gstGroup), SIGTERM);
            else
                m_gst.terminate();
            m_escalate.start(4000);
        } else {
            killProcessGroup();
        }
    });
}

WaylandWindowRecorder::~WaylandWindowRecorder()
{
    closePendingFd();
    if (m_gst.state() != QProcess::NotRunning) {
        if (m_gstGroup > 0)
            ::kill(-pid_t(m_gstGroup), SIGINT);
        else
            ::kill(pid_t(m_gst.processId()), SIGINT);
        if (!m_gst.waitForFinished(5000)) {
            killProcessGroup();
            m_gst.waitForFinished(2000);
        }
    }
    if (m_ffmpeg.state() != QProcess::NotRunning) {
        m_ffmpeg.kill();
        m_ffmpeg.waitForFinished(2000);
        QFile::remove(m_part);
    }
    if (m_portal)
        m_portal->closeSession();
    releaseStem();
}

void WaylandWindowRecorder::probeAsync()
{
    if (QGuiApplication::platformName() == u"offscreen" || !QGuiApplication::platformName().startsWith(u"wayland"))
        return;
    m_portal->probeAvailability();
    QTimer::singleShot(0, this, [this] {
        m_hasGstLaunch = !QStandardPaths::findExecutable(u"gst-launch-1.0"_s).isEmpty();
        m_hasFfmpeg = !QStandardPaths::findExecutable(u"ffmpeg"_s).isEmpty();
        m_hasPulseAudio = !QStandardPaths::findExecutable(u"pactl"_s).isEmpty();
        const QStringList elements = probeGstElements();
        m_encoder = selectWaylandEncoder(elements);
        m_audioEncoder = selectWaylandAudioEncoder(elements);
        m_probed = true;
        emit readinessChanged();
    });
}

QString WaylandWindowRecorder::unavailableReason() const
{
    if (!QGuiApplication::platformName().startsWith(u"wayland"))
        return u"Single-window capture needs a Wayland session."_s;
    if (!m_hasGstLaunch || !m_encoder)
        return u"Single-window capture needs GStreamer with PipeWire and a video encoder."_s;
    if (!m_hasFfmpeg)
        return recorder::kNeedsFfmpeg;
    if (!m_portal || !m_portal->windowCaptureSupported())
        return u"This desktop doesn't offer single-window sharing."_s;
    return {};
}

bool WaylandWindowRecorder::windowCaptureReady() const
{
    return m_probed && unavailableReason().isEmpty();
}

void WaylandWindowRecorder::start(const RecordingOptions &options)
{
    if (m_state != State::Idle) {
        emit failed(u"Recording is already running."_s);
        return;
    }
    if (const QString reason = unavailableReason(); !reason.isEmpty()) {
        emit failed(reason);
        return;
    }
    releaseStem();
    const QString dir = dataDir() + u"/recordings"_s;
    QDir().mkpath(dir);
    const QString stem = recorder::reserveRecordingStem(
        dir, u"reelbrief-"_s + QDateTime::currentDateTime().toString(u"yyyyMMdd-HHmmss"_s));
    if (stem.isEmpty()) {
        emit failed(u"Recording couldn't save a file on this computer."_s);
        return;
    }
    m_options = options;
    m_stem = stem;
    m_mkv = stem + u".mkv"_s;
    m_part = stem + u".partial.mp4"_s;
    m_mp4 = stem + u".mp4"_s;
    m_startEpochMs = 0;
    m_startedEmitted = false;
    m_gstErr.clear();
    m_ffmpegErr.clear();
    m_gstGroup = 0;
    m_state = State::Picking;
    m_portal->requestWindowStream();
}

void WaylandWindowRecorder::onStreamReady(const QDBusUnixFileDescriptor &pwFd, quint32 nodeId, const QSize &size)
{
    if (m_state != State::Picking) {
        m_portal->closeSession();
        return;
    }
    const QString gstBin = QStandardPaths::findExecutable(u"gst-launch-1.0"_s);
    if (gstBin.isEmpty() || !m_encoder) {
        m_portal->closeSession();
        fail(u"Window capture needs GStreamer with PipeWire and a video encoder."_s);
        return;
    }
    closePendingFd();
    m_pendingPwFd = ::dup(pwFd.fileDescriptor());
    if (m_pendingPwFd < 0) {
        m_portal->closeSession();
        fail(u"Couldn't duplicate the window video stream descriptor."_s);
        return;
    }

    QString micDevice;
    QString monitorDevice;
    if (m_hasPulseAudio && !m_audioEncoder.isEmpty()) {
        if (m_options.microphone)
            micDevice = runShortQuery(u"pactl"_s, {u"get-default-source"_s});
        if (m_options.computerSound) {
            const QString sink = runShortQuery(u"pactl"_s, {u"get-default-sink"_s});
            if (!sink.isEmpty())
                monitorDevice = sink + u".monitor"_s;
        }
    }
    // Reflect only the tracks we actually attach to the GStreamer pipeline.
    m_options.microphone = !micDevice.isEmpty() && !m_audioEncoder.isEmpty();
    m_options.computerSound = !monitorDevice.isEmpty() && !m_audioEncoder.isEmpty();

    const int childFd = 3;
    const int parentFd = m_pendingPwFd;
    m_gst.setChildProcessModifier([parentFd, childFd] {
        ::setpgid(0, 0);
        if (parentFd != childFd) {
            ::dup2(parentFd, childFd);
            ::close(parentFd);
        }
        ::fcntl(childFd, F_SETFD, 0);
    });

    const QStringList args = gstWindowPipelineArgs(
        childFd, nodeId, size, *m_encoder, m_options, micDevice, monitorDevice, m_mkv, m_audioEncoder);
    m_state = State::Starting;
    m_startEpochMs = QDateTime::currentMSecsSinceEpoch();
    m_gst.start(gstBin, args);
    closePendingFd();
    m_poll.start();
}

void WaylandWindowRecorder::onPortalCancelled()
{
    if (m_state != State::Picking)
        return;
    m_state = State::Idle;
    releaseStem();
    emit finished({});
}

void WaylandWindowRecorder::onPortalFailed(const QString &message)
{
    if (m_state != State::Picking && m_state != State::Starting)
        return;
    fail(message);
}

void WaylandWindowRecorder::onPortalSessionClosed()
{
    if (m_state == State::Picking) {
        m_state = State::Idle;
        releaseStem();
        emit finished({});
        return;
    }
    if (m_state == State::Starting || m_state == State::Recording)
        stopPipeline();
}

void WaylandWindowRecorder::pollOutput()
{
    if (m_state != State::Starting)
        return;
    if (QFileInfo(m_mkv).size() < kMinMkvBytesForStarted)
        return;
    m_poll.stop();
    m_startedEmitted = true;
    m_state = State::Recording;
    emit started(m_startEpochMs);
}

void WaylandWindowRecorder::stop()
{
    if (m_state == State::Picking) {
        m_portal->closeSession();
        m_state = State::Idle;
        releaseStem();
        emit finished({});
        return;
    }
    if (m_state == State::Starting || m_state == State::Recording)
        stopPipeline();
}

void WaylandWindowRecorder::stopPipeline()
{
    if (m_gst.state() == QProcess::NotRunning)
        return;
    m_state = State::Stopping;
    m_poll.stop();
    m_escalation = 0;
    m_escalate.start(8000);
    if (m_gstGroup > 0)
        ::kill(-pid_t(m_gstGroup), SIGINT);
    else
        ::kill(pid_t(m_gst.processId()), SIGINT);
}

void WaylandWindowRecorder::onGstFinished(int code, QProcess::ExitStatus status)
{
    m_poll.stop();
    m_escalate.stop();
    closePendingFd();
    const bool abnormal = (status != QProcess::NormalExit);
    if (abnormal)
        killProcessGroup();
    m_gstGroup = 0;
    if (m_portal)
        m_portal->closeSession();

    if (m_state == State::Stopping) {
        if (!m_startedEmitted && !keepsCapture()) {
            removeTemporaries();
            finish({});
            return;
        }
        if (QFileInfo(m_mkv).size() <= 0) {
            RecordingResult r;
            r.error = u"The recording is empty."_s;
            removeTemporaries();
            finish(r);
            return;
        }
        remux();
        return;
    }
    if (m_state == State::Starting || m_state == State::Recording) {
        qWarning().noquote() << "gst-launch-1.0 (exit" << code << "):" << lastLine(m_gstErr);
        fail(m_state == State::Starting
                 ? u"Recording couldn't start for that window."_s
                 : u"The window recording stopped unexpectedly. What was recorded so far is kept."_s);
    }
}

void WaylandWindowRecorder::remux()
{
    const QString ffmpeg = QStandardPaths::findExecutable(u"ffmpeg"_s);
    if (ffmpeg.isEmpty()) {
        RecordingResult r;
        r.error = recorder::kNeedsFfmpeg;
        r.filePath = m_mkv;
        r.startEpochMs = m_startEpochMs;
        finish(r);
        return;
    }
    m_state = State::Remuxing;
    m_ffmpegErr.clear();
    QFile::remove(m_part);
    m_ffmpeg.start(ffmpeg, waylandRemuxArguments(m_mkv, m_part, m_options, m_encoder && m_encoder->needsVideoTranscode));
}

void WaylandWindowRecorder::onFfmpegFinished(int code, QProcess::ExitStatus status)
{
    if (m_state != State::Remuxing)
        return;
    RecordingResult result;
    result.startEpochMs = m_startEpochMs;
    result.microphone = m_options.microphone;
    result.computerSound = m_options.computerSound;
    if (status == QProcess::NormalExit && code == 0 && QFileInfo(m_part).size() > 0 && QFile::rename(m_part, m_mp4)) {
        removeTemporaries();
        result.ok = true;
        result.filePath = m_mp4;
    } else {
        qWarning().noquote() << "ffmpeg (window remux):" << lastLine(m_ffmpegErr);
        QFile::remove(m_part);
        result.error = u"The recording was made but could not be finished. The raw file is kept."_s;
        result.filePath = m_mkv;
    }
    finish(result);
}

void WaylandWindowRecorder::releaseRecording()
{
    if (m_state == State::Idle)
        releaseStem();
}

void WaylandWindowRecorder::releaseStem()
{
    if (m_stem.isEmpty())
        return;
    QFile::remove(m_stem + recorder::kReservationSuffix);
    m_stem.clear();
}

bool WaylandWindowRecorder::keepsCapture() const
{
    return QFileInfo(m_mkv).size() > 0 && recorder::probeVideo(m_mkv) != recorder::VideoProbe::NoVideo;
}

void WaylandWindowRecorder::removeTemporaries()
{
    QFile::remove(m_mkv);
    QFile::remove(m_part);
}

void WaylandWindowRecorder::killProcessGroup()
{
    if (m_gstGroup > 0)
        ::kill(-pid_t(m_gstGroup), SIGKILL);
    else if (m_gst.state() != QProcess::NotRunning)
        m_gst.kill();
}

void WaylandWindowRecorder::closePendingFd()
{
    if (m_pendingPwFd >= 0) {
        ::close(m_pendingPwFd);
        m_pendingPwFd = -1;
    }
}

void WaylandWindowRecorder::finish(const RecordingResult &result)
{
    m_state = State::Idle;
    emit finished(result);
}

void WaylandWindowRecorder::fail(const QString &message)
{
    m_poll.stop();
    m_escalate.stop();
    closePendingFd();
    killProcessGroup();
    m_gstGroup = 0;
    if (m_portal)
        m_portal->closeSession();
    m_state = State::Idle;
    QString text = message;
    if (QFileInfo(m_mkv).size() > 0 && (m_startedEmitted || keepsCapture())) {
        if (!m_startedEmitted)
            text = u"The recording stopped unexpectedly. What was recorded so far is kept."_s;
        text += u" It is at %1."_s.arg(QDir::toNativeSeparators(m_mkv));
    } else if (!m_startedEmitted) {
        removeTemporaries();
    }
    emit failed(text);
}

#else

WaylandWindowRecorder::WaylandWindowRecorder(QObject *parent) : Recorder(parent) {}
WaylandWindowRecorder::~WaylandWindowRecorder() = default;
QString WaylandWindowRecorder::unavailableReason() const { return u"Single-window capture isn't available on this system."_s; }
bool WaylandWindowRecorder::windowCaptureReady() const { return false; }
void WaylandWindowRecorder::probeAsync() {}
void WaylandWindowRecorder::start(const RecordingOptions &) { emit failed(unavailableReason()); }
void WaylandWindowRecorder::stop() { emit finished({}); }
void WaylandWindowRecorder::releaseRecording() {}

#endif
