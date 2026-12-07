#include "gsrrecorder.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QStandardPaths>

#ifdef REELBRIEF_HAVE_DBUS
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#endif

#include <csignal>
#include <sys/types.h>

using namespace Qt::StringLiterals;

namespace {
const QString kGsr = u"gpu-screen-recorder"_s;
constexpr int kMaxAttempts = 3;      // monitor names are sometimes not listed yet (idle machine): retry
constexpr int kMaxErrBytes = 4096;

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
} // namespace

GsrRecorder::GsrRecorder(QObject *parent) : Recorder(parent)
{
    // Nobody reads gpu-screen-recorder's stdout; an unread pipe would just fill up.
    m_gsr.setStandardOutputFile(QProcess::nullDevice());
    connect(&m_gsr, &QProcess::readyReadStandardError, this, [this] { appendCapped(m_gsrErr, m_gsr.readAllStandardError()); });
    connect(&m_gsr, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart && (m_state == State::Starting || m_state == State::Stopping))
            fail(recorder::kNeedsGsr);
    });
    connect(&m_gsr, &QProcess::finished, this, [this] { onGsrFinished(); });

    m_ffmpeg.setStandardOutputFile(QProcess::nullDevice());
    connect(&m_ffmpeg, &QProcess::readyReadStandardError, this, [this] { appendCapped(m_ffmpegErr, m_ffmpeg.readAllStandardError()); });
    connect(&m_ffmpeg, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        if (m_state != State::Remuxing)
            return;
        RecordingResult result;
        result.startEpochMs = m_startEpochMs;
        result.microphone = m_options.microphone;
        result.computerSound = m_options.computerSound;
        if (status == QProcess::NormalExit && code == 0 && QFileInfo(m_mp4).size() > 0) {
            removeTemporaries();
            result.ok = true;
            result.filePath = m_mp4;
        } else {
            qWarning().noquote() << "ffmpeg:" << lastLine(m_ffmpegErr);
            QFile::remove(m_mp4);
            result.error = u"The recording was made but could not be finished. The raw file is kept."_s;
            result.filePath = m_mkv;
        }
        finish(result);
    });
    connect(&m_ffmpeg, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart && m_state == State::Remuxing) {
            RecordingResult result;
            result.error = recorder::kNeedsFfmpeg;
            result.filePath = m_mkv;
            result.startEpochMs = m_startEpochMs;
            finish(result);
        }
    });

    m_poll.setInterval(50);
    connect(&m_poll, &QTimer::timeout, this, &GsrRecorder::pollFirstFrame);

    // A gpu-screen-recorder that ignores SIGINT is asked once more, then killed.
    m_escalate.setSingleShot(true);
    connect(&m_escalate, &QTimer::timeout, this, [this] {
        if (m_gsr.state() == QProcess::NotRunning)
            return;
        if (m_escalation++ == 0) {
            m_gsr.terminate();
            m_escalate.start(4000);
        } else {
            m_gsr.kill();
        }
    });
}

GsrRecorder::~GsrRecorder()
{
    if (m_gsr.state() != QProcess::NotRunning) {
        // Quitting while recording: end the capture the clean way so the .mkv is complete.
        ::kill(pid_t(m_gsr.processId()), SIGINT);
        if (!m_gsr.waitForFinished(5000)) {
            m_gsr.kill();
            m_gsr.waitForFinished(2000);
        }
    }
    if (m_ffmpeg.state() != QProcess::NotRunning) {
        m_ffmpeg.kill();
        m_ffmpeg.waitForFinished(2000);
    }
    uninhibit();
}

QString GsrRecorder::unavailableReason() const
{
    if (QStandardPaths::findExecutable(kGsr).isEmpty())
        return recorder::kNeedsGsr;
    if (QStandardPaths::findExecutable(u"ffmpeg"_s).isEmpty())
        return recorder::kNeedsFfmpeg;
    return {};
}

void GsrRecorder::start(const RecordingOptions &options)
{
    if (m_state != State::Idle) {
        emit failed(u"Recording is already running."_s);
        return;
    }
    m_options = options;
    m_monitorMode = qEnvironmentVariable("REELBRIEF_GSR_CAPTURE") == u"monitor";
    m_attempts = 0;
    m_startedEmitted = false;
    m_startEpochMs = 0;
    m_gsrErr.clear();
    m_ffmpegErr.clear();

    const QString dir = dataDir() + u"/recordings"_s;
    QDir().mkpath(dir);
    const QString stem = dir + u"/reelbrief-"_s + QDateTime::currentDateTime().toString(u"yyyyMMdd-HHmmss"_s);
    m_mkv = stem + u".mkv"_s;
    m_mp4 = stem + u".mp4"_s;

    m_state = State::Launching;
    inhibit();
    // The caller (the control socket) answers first; looking for the monitor and spawning happen after it.
    QTimer::singleShot(0, this, [this] {
        if (m_state == State::Launching)
            launch();
    });
}

void GsrRecorder::launch()
{
    const QString gsr = QStandardPaths::findExecutable(kGsr);
    if (gsr.isEmpty()) {
        fail(recorder::kNeedsGsr);
        return;
    }
    recorder::GsrCapture capture;
    capture.options = m_options;
    capture.output = m_mkv;
    if (m_monitorMode) {
        capture.monitor = resolveMonitor(gsr);
        if (capture.monitor.isEmpty()) {
            fail(u"Recording couldn't find a screen."_s);
            return;
        }
    } else {
        QDir().mkpath(dataDir());
        capture.tokenFile = dataDir() + u"/gsr_restore_token"_s;
    }
    QFile::remove(m_mkv);
    QFile::remove(m_mkv + u".ts"_s);
    m_gsrErr.clear();
    ++m_attempts;
    m_state = State::Starting;
    m_gsr.start(gsr, recorder::gsrArguments(capture));
    m_poll.start();
}

QString GsrRecorder::resolveMonitor(const QString &gsr) const
{
    QString name;
    {
        QProcess hyprctl;
        hyprctl.start(u"hyprctl"_s, {u"monitors"_s, u"-j"_s});
        if (hyprctl.waitForFinished(2000) && hyprctl.exitCode() == 0)
            name = recorder::monitorFromHyprctl(hyprctl.readAllStandardOutput());
    }
    if (name.isEmpty()) {
        QProcess list;
        list.start(gsr, {u"--list-monitors"_s});
        if (list.waitForFinished(5000))
            name = recorder::firstMonitorFromGsrList(QString::fromLocal8Bit(list.readAllStandardOutput()));
    }
    return name;
}

void GsrRecorder::pollFirstFrame()
{
    if (m_state != State::Starting)
        return;
    QFile file(m_mkv + u".ts"_s);
    if (!file.open(QIODevice::ReadOnly))
        return;
    const std::optional<qint64> epochMs = recorder::parseFirstFrameTs(file.readAll());
    if (!epochMs)
        return;
    m_poll.stop();
    m_startEpochMs = *epochMs;
    m_startedEmitted = true;
    m_state = State::Recording;
    emit started(m_startEpochMs);
}

void GsrRecorder::stop()
{
    switch (m_state) {
    case State::Launching:
        // Nothing runs yet (or a retry is pending).
        m_state = State::Idle;
        uninhibit();
        emit finished({});
        break;
    case State::Starting:
    case State::Recording:
        m_state = State::Stopping;
        m_poll.stop();
        m_escalation = 0;
        m_escalate.start(8000);
        // SIGINT is gpu-screen-recorder's "finish the file": it exits in about 0.15 s.
        ::kill(pid_t(m_gsr.processId()), SIGINT);
        break;
    default:
        break;
    }
}

void GsrRecorder::onGsrFinished()
{
    m_poll.stop();
    m_escalate.stop();
    switch (m_state) {
    case State::Starting:
        if (m_monitorMode && m_attempts < kMaxAttempts) {
            m_state = State::Launching;
            QTimer::singleShot(1000, this, [this] {
                if (m_state == State::Launching)
                    launch();
            });
        } else {
            fail(startError());
        }
        break;
    case State::Recording:
        qWarning().noquote() << "gpu-screen-recorder:" << lastLine(m_gsrErr);
        fail(u"The recording stopped unexpectedly. What was recorded so far is kept."_s);
        break;
    case State::Stopping:
        afterStop();
        break;
    default:
        break;
    }
}

QString GsrRecorder::startError() const
{
    qWarning().noquote() << "gpu-screen-recorder:" << lastLine(m_gsrErr);
    QString message = u"Recording couldn't start."_s;
    if (!m_monitorMode)
        message += u" If a window asked which screen to share, pick your screen and try again."_s;
    return message;
}

void GsrRecorder::afterStop()
{
    if (!m_startedEmitted) {
        // Stopped before the first frame: nothing worth keeping.
        removeTemporaries();
        finish({});
        return;
    }
    if (QFileInfo(m_mkv).size() <= 0) {
        RecordingResult result;
        result.error = u"The recording is empty."_s;
        finish(result);
        return;
    }
    remux();
}

void GsrRecorder::remux()
{
    const QString ffmpeg = QStandardPaths::findExecutable(u"ffmpeg"_s);
    if (ffmpeg.isEmpty()) {
        RecordingResult result;
        result.error = recorder::kNeedsFfmpeg;
        result.filePath = m_mkv;
        result.startEpochMs = m_startEpochMs;
        finish(result);
        return;
    }
    m_state = State::Remuxing;
    m_ffmpegErr.clear();
    m_ffmpeg.start(ffmpeg, recorder::remuxArguments(m_mkv, m_mp4, m_options));
}

void GsrRecorder::removeTemporaries()
{
    QFile::remove(m_mkv);
    QFile::remove(m_mkv + u".ts"_s);
}

void GsrRecorder::finish(const RecordingResult &result)
{
    m_state = State::Idle;
    uninhibit();
    emit finished(result);
}

void GsrRecorder::fail(const QString &message)
{
    m_poll.stop();
    m_escalate.stop();
    if (m_gsr.state() != QProcess::NotRunning)
        m_gsr.kill();
    // A start that produced nothing leaves no files behind; a recording that died keeps its .mkv.
    if (!m_startedEmitted)
        removeTemporaries();
    m_state = State::Idle;
    uninhibit();
    emit failed(message);
}

void GsrRecorder::inhibit()
{
#ifdef REELBRIEF_HAVE_DBUS
    m_wantInhibit = true;
    QDBusMessage message = QDBusMessage::createMethodCall(u"org.freedesktop.ScreenSaver"_s, u"/org/freedesktop/ScreenSaver"_s,
                                                          u"org.freedesktop.ScreenSaver"_s, u"Inhibit"_s);
    message << u"ReelBrief"_s << u"Recording the screen"_s;
    auto *watcher = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(message, 2000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher *call) {
        call->deleteLater();
        const QDBusPendingReply<quint32> reply = *call;
        if (reply.isError())
            return; // no screensaver service on this desktop: nothing to hold
        if (m_wantInhibit && m_inhibitCookie == 0) {
            m_inhibitCookie = reply.value();
            return;
        }
        // Recording already ended (or a newer inhibit is held): release this one.
        QDBusMessage release = QDBusMessage::createMethodCall(u"org.freedesktop.ScreenSaver"_s, u"/org/freedesktop/ScreenSaver"_s,
                                                              u"org.freedesktop.ScreenSaver"_s, u"UnInhibit"_s);
        release << reply.value();
        QDBusConnection::sessionBus().asyncCall(release, 2000);
    });
#endif
}

void GsrRecorder::uninhibit()
{
#ifdef REELBRIEF_HAVE_DBUS
    m_wantInhibit = false;
    if (m_inhibitCookie == 0)
        return;
    QDBusMessage release = QDBusMessage::createMethodCall(u"org.freedesktop.ScreenSaver"_s, u"/org/freedesktop/ScreenSaver"_s,
                                                          u"org.freedesktop.ScreenSaver"_s, u"UnInhibit"_s);
    release << m_inhibitCookie;
    QDBusConnection::sessionBus().asyncCall(release, 2000);
    m_inhibitCookie = 0;
#endif
}
