#pragma once
#include "recorder.h"

#include <QProcess>
#include <QTimer>

// Linux capture with gpu-screen-recorder, then a stream-copy remux with ffmpeg into the final .mp4.
// What is captured depends on the session (recorder::captureMode): Wayland uses portal capture with a saved
// restore token, so the share picker only shows the first time; X11 captures the screen directly.
//   <data>/recordings/reelbrief-<time>[-N].reserved     claims the name so two instances never share it
//   <data>/recordings/reelbrief-<time>[-N].mkv           written by gpu-screen-recorder (survives a crash, unlike .mp4)
//   <data>/recordings/reelbrief-<time>[-N].partial.mp4   the remux while it runs
//   <data>/recordings/reelbrief-<time>[-N].mp4           the result, audio tracks titled "Microphone" / "Computer sound"
// The .mp4 only appears (renamed from .partial.mp4, never replacing a file) after a remux that succeeded.
// The name stays claimed after the result went out, until releaseRecording(): the notes are made from the
// file under that name, and nobody else may be given it meanwhile.
// While recording, an org.freedesktop.ScreenSaver inhibit keeps the idle screensaver from blanking the screen.
class GsrRecorder : public Recorder {
    Q_OBJECT
public:
    explicit GsrRecorder(QObject *parent = nullptr);
    ~GsrRecorder() override;

    QString unavailableReason() const override;
    void start(const RecordingOptions &options) override;
    void stop() override;
    void releaseRecording() override;

private:
    enum class State { Idle, Launching, Starting, Recording, Stopping, Remuxing };

    void launch();
    void pollFirstFrame();
    std::optional<qint64> readFirstFrame() const;
    void onGsrFinished(int code, QProcess::ExitStatus status);
    void afterStop();
    void remux();
    void finish(const RecordingResult &result);
    void fail(const QString &message);
    void removeTemporaries();
    void releaseStem();
    bool keepsCapture() const;
    QString resolveMonitor(const QString &gsr) const;
    QString startError() const;
    void inhibit();
    void uninhibit();

    State m_state = State::Idle;
    RecordingOptions m_options;
    QString m_stem;               // the reserved name without extension; empty when none is held
    QString m_mkv, m_part, m_mp4;
    recorder::CaptureMode m_mode = recorder::CaptureMode::Portal;
    int m_attempts = 0;
    bool m_startedEmitted = false;
    qint64 m_startEpochMs = 0;
    QProcess m_gsr;
    QProcess m_ffmpeg;
    QByteArray m_gsrErr, m_ffmpegErr;
    QTimer m_poll;
    QTimer m_escalate;
    int m_escalation = 0;
    bool m_wantInhibit = false;
    quint32 m_inhibitCookie = 0;
};
