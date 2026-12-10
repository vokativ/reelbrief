#pragma once
#include "recorder.h"
#include "winmedia.h"

#include <QProcess>

#include <memory>

// Windows capture, native: Desktop Duplication of the chosen monitor (RecordingOptions::screen, the primary one when
// empty; pointer drawn in, a turned monitor stood upright, a resolution change scaled into the first size) encoded to
// H.264 with Media Foundation, the microphone and the computer's sound through WASAPI (loopback), then one ffmpeg run
// that copies the video and encodes the two sounds to AAC into the final .mp4. See winmedia.h for the capture itself.
// With RecordingOptions::onlyAppPath only that program's visible windows are in the picture and the rest is black
// (see winmedia::visibleAppRects); an app without a visible window gives a black picture, not a stop.
//   <data>/recordings/reelbrief-<time>[-N].reserved     claims the name so two instances never share it
//   <data>/recordings/reelbrief-<time>[-N].video.mp4    the picture, as captured (30 fps, no sound)
//   <data>/recordings/reelbrief-<time>[-N].mic.wav      the microphone in the device's format, only when that switch is on
//   <data>/recordings/reelbrief-<time>[-N].sound.wav    the computer's sound, only when that switch is on
//   <data>/recordings/reelbrief-<time>[-N].partial.mp4  the mux while ffmpeg runs
//   <data>/recordings/reelbrief-<time>[-N].mp4          the result, audio tracks titled "Microphone" / "Computer sound"
// Both sounds are lined up with the first video frame and are as long as the video: a stream that starts late or
// stands still (loopback delivers nothing while nothing plays) is padded with silence.
// The .mp4 only appears (renamed from .partial.mp4, never replacing a file) after a mux that succeeded, and the
// intermediates are removed only then. With both switches off the video-only intermediate is simply renamed.
//
// When something fails the pieces are kept, never deleted, and the message says where:
//  - the mux fails (ffmpeg missing, crashed, or refused the files): result.error says the recording could not be
//    finished; result.filePath is the .video.mp4 and the .wav files sit next to it. The .partial.mp4 is removed.
//  - the capture dies while recording (the screen could not be read any more, the disk is full): failed() says
//    where the intermediates are; no finished() follows.
//  - the capture cannot start (no ffmpeg, no screen, no microphone, microphone access off in Windows): failed()
//    with a plain sentence, nothing left behind. stop() before the first frame is a cancel: finished({}) with
//    nothing left behind.
// The name stays claimed after the result went out, until releaseRecording(): the notes are made from the file under
// that name, and nobody else may be given it meanwhile.
// While recording the computer and its display are kept awake (SetThreadExecutionState on the capture thread).
// Quitting while recording ends the capture and finalizes the intermediates but does not mux them.
class WinRecorder : public Recorder {
    Q_OBJECT
public:
    explicit WinRecorder(QObject *parent = nullptr);
    ~WinRecorder() override;

    // ffmpeg is on this computer and Desktop Duplication works on the primary monitor. Cheap: both answers are cached.
    // start() also fails with a plain sentence when the chosen screen is not connected anymore.
    QString unavailableReason() const override;
    void start(const RecordingOptions &options) override;
    void stop() override;
    void releaseRecording() override;
    // The chosen monitor in physical virtual-desktop pixels; empty before the first frame.
    QRect captureRect() const override { return m_rect; }

private:
    enum class State { Idle, Starting, Recording, Stopping, Remuxing };

    void onStarted(const winmedia::SessionStart &start);
    void onDone(const winmedia::SessionOutcome &outcome);
    void afterCapture();
    void remux();
    void onRemuxFinished(int code, QProcess::ExitStatus status);
    RecordingResult baseResult() const;
    RecordingResult keptResult(const QString &error) const;
    void finish(const RecordingResult &result);
    void fail(const QString &message);
    void removeTemporaries();
    void releaseStem();

    State m_state = State::Idle;
    RecordingOptions m_options;
    QString m_stem;               // the reserved name without extension; empty when none is held
    QString m_video, m_mic, m_sound, m_part, m_mp4;
    qint64 m_startEpochMs = 0;
    int m_width = 0;
    int m_height = 0;
    QRect m_rect;
    std::unique_ptr<winmedia::Session> m_session;
    QProcess m_ffmpeg;
    QByteArray m_ffmpegErr;
    mutable QString m_cachedFfmpeg;
};
