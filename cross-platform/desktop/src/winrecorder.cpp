#include "winrecorder.h"

#include "tools.h"

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QMetaObject>
#include <QStandardPaths>

using namespace Qt::StringLiterals;

namespace {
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

QString recordingsDir()
{
    return QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation) + u"/recordings"_s;
}
} // namespace

WinRecorder::WinRecorder(QObject *parent) : Recorder(parent)
{
    m_ffmpeg.setStandardOutputFile(QProcess::nullDevice());
    m_ffmpeg.setStandardInputFile(QProcess::nullDevice());
    connect(&m_ffmpeg, &QProcess::readyReadStandardError, this, [this] { appendCapped(m_ffmpegErr, m_ffmpeg.readAllStandardError()); });
    connect(&m_ffmpeg, &QProcess::finished, this, &WinRecorder::onRemuxFinished);
    connect(&m_ffmpeg, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart && m_state == State::Remuxing)
            finish(keptResult(recorder::kNeedsFfmpeg));
    });
}

WinRecorder::~WinRecorder()
{
    // Quitting while recording: the session ends the capture the clean way (the writer finalized, the WAV headers
    // written) and waits for its thread, so the intermediates are complete. No callback can reach this object after that.
    m_session.reset();
    if (m_ffmpeg.state() != QProcess::NotRunning) {
        m_ffmpeg.kill();
        m_ffmpeg.waitForFinished(2000);
        QFile::remove(m_part); // never leave a half-written .mp4 behind
    }
    releaseStem();
}

QString WinRecorder::unavailableReason() const
{
    if (m_cachedFfmpeg.isEmpty() || !QFile::exists(m_cachedFfmpeg))
        m_cachedFfmpeg = tools::find(u"ffmpeg"_s);
    if (m_cachedFfmpeg.isEmpty())
        return recorder::kNeedsFfmpeg;
    return winmedia::screenCaptureProblem();
}

void WinRecorder::start(const RecordingOptions &options)
{
    if (m_state != State::Idle) {
        emit failed(u"Recording is already running."_s);
        return;
    }
    if (const QString reason = unavailableReason(); !reason.isEmpty()) {
        emit failed(reason);
        return;
    }
    if (!options.screen.isEmpty() && !winmedia::screenExists(options.screen)) {
        emit failed(winmedia::kScreenGoneMessage);
        return;
    }
    releaseStem(); // the caller forgot the last recording: its name is free now
    const QString dir = recordingsDir();
    QDir().mkpath(dir);
    // The name is claimed on disk: another instance (or a second start in the same second) gets a different one.
    const QString stem = recorder::reserveRecordingStem(
        dir, u"reelbrief-"_s + QDateTime::currentDateTime().toString(u"yyyyMMdd-HHmmss"_s));
    if (stem.isEmpty()) {
        emit failed(u"Recording couldn't save a file on this computer."_s);
        return;
    }
    m_options = options;
    m_startEpochMs = 0;
    m_width = 0;
    m_height = 0;
    m_rect = {};
    m_ffmpegErr.clear();
    m_stem = stem;
    m_video = stem + u".video.mp4"_s;
    m_mic = stem + u".mic.wav"_s;
    m_sound = stem + u".sound.wav"_s;
    m_part = stem + u".partial.mp4"_s;
    m_mp4 = stem + u".mp4"_s;

    winmedia::SessionConfig config;
    config.videoPath = m_video;
    config.micPath = m_mic;
    config.soundPath = m_sound;
    config.microphone = options.microphone;
    config.computerSound = options.computerSound;
    config.screen = options.screen;
    config.onlyAppPath = options.onlyAppPath;
    // Both callbacks run on the capture thread: hand them to this object's thread.
    winmedia::Session::Callbacks callbacks;
    callbacks.started = [this](const winmedia::SessionStart &first) {
        QMetaObject::invokeMethod(this, [this, first] { onStarted(first); }, Qt::QueuedConnection);
    };
    callbacks.done = [this](const winmedia::SessionOutcome &outcome) {
        QMetaObject::invokeMethod(this, [this, outcome] { onDone(outcome); }, Qt::QueuedConnection);
    };
    m_state = State::Starting;
    m_session = std::make_unique<winmedia::Session>(config, std::move(callbacks));
    // Opening the devices and the encoder takes a moment: it happens on the capture thread, after the caller got its answer.
    m_session->begin();
}

void WinRecorder::stop()
{
    switch (m_state) {
    case State::Starting:
    case State::Recording:
        // Also before the first frame: the session notices between its steps, and the outcome says nothing was captured.
        m_state = State::Stopping;
        m_session->requestStop();
        break;
    default:
        break;
    }
}

void WinRecorder::onStarted(const winmedia::SessionStart &first)
{
    if (m_state != State::Starting)
        return; // stopped meanwhile: the outcome decides what is kept
    m_startEpochMs = first.epochMs;
    m_width = first.width;
    m_height = first.height;
    m_rect = first.rect;
    m_state = State::Recording;
    emit started(m_startEpochMs);
}

void WinRecorder::onDone(const winmedia::SessionOutcome &outcome)
{
    m_session.reset(); // the thread has made its last call: this only joins it
    if (m_state == State::Idle)
        return;
    if (outcome.gotFrame) {
        m_startEpochMs = outcome.start.epochMs;
        m_width = outcome.start.width;
        m_height = outcome.start.height;
        m_rect = outcome.start.rect;
    }
    if (!outcome.error.isEmpty()) {
        qWarning().noquote() << "recording:" << outcome.error;
        if (outcome.gotFrame)
            fail(outcome.error + u" What was recorded so far is kept in %1."_s.arg(QDir::toNativeSeparators(recordingsDir())));
        else {
            removeTemporaries();
            fail(outcome.error);
        }
        return;
    }
    if (!outcome.gotFrame) {
        // Stopped before the first frame: nothing worth keeping.
        removeTemporaries();
        finish({});
        return;
    }
    afterCapture();
}

void WinRecorder::afterCapture()
{
    if (QFileInfo(m_video).size() <= 0) {
        RecordingResult result = baseResult();
        result.error = u"The recording is empty."_s;
        removeTemporaries();
        finish(result);
        return;
    }
    if (!m_options.microphone && !m_options.computerSound) {
        // Nothing to mux: the captured video is the result. The rename never replaces a file that is already there.
        if (!QFile::exists(m_mp4) && QFile::rename(m_video, m_mp4)) {
            RecordingResult result = baseResult();
            result.ok = true;
            result.filePath = m_mp4;
            finish(result);
        } else {
            finish(keptResult(u"The recording was made but could not be finished."_s));
        }
        return;
    }
    remux();
}

void WinRecorder::remux()
{
    const QString ffmpeg = QFile::exists(m_cachedFfmpeg) ? m_cachedFfmpeg : tools::find(u"ffmpeg"_s);
    if (ffmpeg.isEmpty()) {
        finish(keptResult(recorder::kNeedsFfmpeg));
        return;
    }
    m_state = State::Remuxing;
    m_ffmpegErr.clear();
    QFile::remove(m_part);
    m_ffmpeg.start(ffmpeg, recorder::winMuxArguments(m_video, m_mic, m_sound, m_part, m_options));
}

void WinRecorder::onRemuxFinished(int code, QProcess::ExitStatus status)
{
    if (m_state != State::Remuxing)
        return;
    // The .mp4 appears only now, complete. The rename never replaces a file that is already there.
    if (status == QProcess::NormalExit && code == 0 && QFileInfo(m_part).size() > 0 && !QFile::exists(m_mp4)
        && QFile::rename(m_part, m_mp4)) {
        removeTemporaries();
        RecordingResult result = baseResult();
        result.ok = true;
        result.filePath = m_mp4;
        finish(result);
        return;
    }
    qWarning().noquote() << "ffmpeg:" << lastLine(m_ffmpegErr);
    QFile::remove(m_part);
    finish(keptResult(u"The recording was made but could not be finished."_s));
}

RecordingResult WinRecorder::baseResult() const
{
    RecordingResult result;
    result.startEpochMs = m_startEpochMs;
    result.microphone = m_options.microphone;
    result.computerSound = m_options.computerSound;
    result.videoWidth = m_width;
    result.videoHeight = m_height;
    return result;
}

// The result of a recording whose pieces could not be put together: they stay where they are, and the notice says where.
RecordingResult WinRecorder::keptResult(const QString &error) const
{
    RecordingResult result = baseResult();
    result.error = error + u" The raw files are kept in %1."_s.arg(QDir::toNativeSeparators(recordingsDir()));
    result.filePath = m_video;
    return result;
}

void WinRecorder::removeTemporaries()
{
    QFile::remove(m_video);
    QFile::remove(m_mic);
    QFile::remove(m_sound);
    QFile::remove(m_part);
}

void WinRecorder::releaseRecording()
{
    if (m_state == State::Idle)
        releaseStem();
}

void WinRecorder::releaseStem()
{
    if (m_stem.isEmpty())
        return;
    QFile::remove(m_stem + recorder::kReservationSuffix);
    m_stem.clear();
}

void WinRecorder::finish(const RecordingResult &result)
{
    m_state = State::Idle; // the name stays claimed until releaseRecording()
    emit finished(result);
}

void WinRecorder::fail(const QString &message)
{
    m_state = State::Idle; // before anything can call back into the state machine
    // A start that produced nothing leaves no files behind: the callers removed what it had made. A recording that
    // died keeps what it has (its message says where).
    emit failed(message);
}
