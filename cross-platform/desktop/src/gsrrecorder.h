#pragma once
#include "recorder.h"

#include <QProcess>
#include <QTimer>

// Linux capture with gpu-screen-recorder (portal capture with a saved restore token, so the share picker
// only shows the first time), then a stream-copy remux with ffmpeg into the final .mp4:
//   <data>/recordings/reelbrief-<time>.mkv   written by gpu-screen-recorder (survives a crash, unlike .mp4)
//   <data>/recordings/reelbrief-<time>.mp4   the result, audio tracks titled "Microphone" / "Computer sound"
// While recording, an org.freedesktop.ScreenSaver inhibit keeps the idle screensaver from blanking the screen.
class GsrRecorder : public Recorder {
    Q_OBJECT
public:
    explicit GsrRecorder(QObject *parent = nullptr);
    ~GsrRecorder() override;

    QString unavailableReason() const override;
    void start(const RecordingOptions &options) override;
    void stop() override;

private:
    enum class State { Idle, Launching, Starting, Recording, Stopping, Remuxing };

    void launch();
    void pollFirstFrame();
    void onGsrFinished();
    void afterStop();
    void remux();
    void finish(const RecordingResult &result);
    void fail(const QString &message);
    void removeTemporaries();
    QString resolveMonitor(const QString &gsr) const;
    QString startError() const;
    void inhibit();
    void uninhibit();

    State m_state = State::Idle;
    RecordingOptions m_options;
    QString m_mkv, m_mp4;
    bool m_monitorMode = false;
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
