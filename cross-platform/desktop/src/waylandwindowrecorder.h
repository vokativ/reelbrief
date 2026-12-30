#pragma once
#include "recorder.h"

#include <QProcess>
#include <QSize>
#include <QStringList>
#include <QTimer>

#include <optional>

#ifdef REELBRIEF_HAVE_DBUS
#include <QDBusUnixFileDescriptor>
#endif

class ScreenCastPortal;

// Pure GStreamer pipeline selection and argument builders for Wayland single-window capture (#15).
// Compiled on all platforms so recorder_tests can verify encoder priority, caps, audio branches,
// and remux/transcode commands without touching PipeWire or a compositor.
struct GstEncoderChoice {
    QString element;
    QString codec; // "h264" or "vp8"
    int fps = 30;
    bool needsVideoTranscode = false;
    QStringList encoderPipeline;
    bool operator==(const GstEncoderChoice &) const = default;
};

std::optional<GstEncoderChoice> selectWaylandEncoder(const QStringList &availableElements);
QString selectWaylandAudioEncoder(const QStringList &availableElements);
QStringList gstWindowPipelineArgs(int pwFd, quint32 nodeId, const QSize &initialSize,
                                  const GstEncoderChoice &encoder,
                                  const RecordingOptions &options,
                                  const QString &micDevice,
                                  const QString &monitorDevice,
                                  const QString &outputMkv,
                                  const QString &audioEncoderElement);
QStringList waylandRemuxArguments(const QString &inputMkv, const QString &outputMp4,
                                  const RecordingOptions &options, bool transcodeVideo);

// Wayland "One window" recorder backed by ScreenCastPortal (source_type == 2 enforced)
// and a separate gst-launch-1.0 process encoding the PipeWire video node + PulseAudio tracks
// to .mkv, then remuxed (or transcoded from VP8 to H.264) into the final titled .mp4.
class WaylandWindowRecorder : public Recorder {
    Q_OBJECT
public:
    explicit WaylandWindowRecorder(QObject *parent = nullptr);
    ~WaylandWindowRecorder() override;

    QString unavailableReason() const override;
    bool windowCaptureReady() const;
    void probeAsync();

    void start(const RecordingOptions &options) override;
    void stop() override;
    void releaseRecording() override;

signals:
    void readinessChanged();

private:
#if defined(Q_OS_LINUX) && defined(REELBRIEF_HAVE_DBUS)
    enum class State { Idle, Picking, Starting, Recording, Stopping, Remuxing };

    void onStreamReady(const QDBusUnixFileDescriptor &pwFd, quint32 nodeId, const QSize &size);
    void onPortalCancelled();
    void onPortalFailed(const QString &message);
    void onPortalSessionClosed();
    void onGstFinished(int code, QProcess::ExitStatus status);
    void onFfmpegFinished(int code, QProcess::ExitStatus status);
    void pollOutput();
    void stopPipeline();
    void remux();
    void finish(const RecordingResult &result);
    void fail(const QString &message);
    void removeTemporaries();
    void releaseStem();
    bool keepsCapture() const;
    void killProcessGroup();
    void closePendingFd();

    ScreenCastPortal *m_portal = nullptr;
    State m_state = State::Idle;
    RecordingOptions m_options;
    QString m_stem;
    QString m_mkv;
    QString m_part;
    QString m_mp4;
    qint64 m_startEpochMs = 0;
    bool m_startedEmitted = false;
    bool m_probed = false;
    bool m_hasFfmpeg = false;
    bool m_hasGstLaunch = false;
    bool m_hasPulseAudio = false;
    std::optional<GstEncoderChoice> m_encoder;
    QString m_audioEncoder;
    QProcess m_gst;
    QProcess m_ffmpeg;
    QByteArray m_gstErr;
    QByteArray m_ffmpegErr;
    QTimer m_poll;
    QTimer m_escalate;
    int m_escalation = 0;
    qint64 m_gstGroup = 0;
    int m_pendingPwFd = -1;
#endif
};
