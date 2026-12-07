#pragma once
#include <QByteArray>
#include <QObject>
#include <QString>
#include <QStringList>

#include <optional>

// What to capture. The same two switches as the Mac app (captureMic / captureSystemAudio). They end up as
// separate audio tracks, microphone first, never mixed.
struct RecordingOptions {
    bool microphone = true;
    bool computerSound = true;
    bool operator==(const RecordingOptions &) const = default;
};

// What a stopped recording left behind.
struct RecordingResult {
    bool ok = false;
    // Plain sentence for the user. Empty when nothing went wrong, also for a recording that was cancelled
    // before the first frame (ok == false, error empty, filePath empty).
    QString error;
    // The finished .mp4. After a failed remux: the .mkv that was kept instead. Empty when nothing exists.
    QString filePath;
    // Wall clock (ms since the Unix epoch) of the first video frame. 0 when unknown.
    qint64 startEpochMs = 0;
    // Which audio tracks the file has, in file order: microphone (title "Microphone") first, then computer
    // sound (title "Computer sound").
    bool microphone = false;
    bool computerSound = false;
};

// Screen + sound capture of one platform. Everything is asynchronous: start() and stop() return at once and
// the outcome arrives as a signal, so the control socket is never blocked by a recorder.
class Recorder : public QObject {
    Q_OBJECT
public:
    using QObject::QObject;

    // Empty when this computer can record; otherwise the plain sentence to show ("Recording needs ...").
    virtual QString unavailableReason() const = 0;
    // Begin capturing. Emits started() once the first frame exists, or failed().
    virtual void start(const RecordingOptions &options) = 0;
    // End the recording (also one that is still starting). Emits finished() when the file is final.
    virtual void stop() = 0;

signals:
    void started(qint64 startEpochMs);
    // The file is final (or there is none): see RecordingResult.
    void finished(const RecordingResult &result);
    // Could not start, or died while recording.
    void failed(const QString &message);
};

// The recorder of this platform, or the fake when REELBRIEF_FAKE_RECORDER is set (tests):
//   REELBRIEF_FAKE_RECORDER=1            starts and stops at once, writes nothing
//   REELBRIEF_FAKE_RECORDER=unavailable  behaves like a computer without gpu-screen-recorder
Recorder *createRecorder(QObject *parent);

namespace recorder {

inline const QString kMicrophoneTitle = QStringLiteral("Microphone");
inline const QString kComputerSoundTitle = QStringLiteral("Computer sound");
inline const QString kNeedsGsr = QStringLiteral("Recording needs gpu-screen-recorder on this computer for now.");
inline const QString kNeedsFfmpeg = QStringLiteral("Recording needs ffmpeg on this computer for now.");
inline const QString kNotOnWindows = QStringLiteral("Recording isn't available on Windows yet.");

// Titles of the audio tracks that are recorded, in file order. Empty when no sound is recorded.
QStringList audioTrackTitles(const RecordingOptions &options);

struct GsrCapture {
    RecordingOptions options;
    QString tokenFile;   // portal restore token (portal capture only)
    QString output;      // the .mkv
    QString monitor;     // empty: portal capture (the picker shows once, then the token is reused); else `-w <monitor>`
};
// The gpu-screen-recorder command line (without the program name).
QStringList gsrArguments(const GsrCapture &capture);
// ffmpeg command line that turns gpu-screen-recorder's .mkv into the .mp4 with titled audio tracks.
QStringList remuxArguments(const QString &input, const QString &output, const RecordingOptions &options);

// The `<output>.ts` file written by `-write-first-frame-ts yes`: a header line, then "<monotonic us>\t<realtime us>".
// Returns the realtime part as epoch milliseconds, nothing while the numbers line is missing or incomplete.
std::optional<qint64> parseFirstFrameTs(const QByteArray &contents);
// `hyprctl monitors -j`: the focused monitor, else the first; empty when there is none.
QString monitorFromHyprctl(const QByteArray &json);
// `gpu-screen-recorder --list-monitors` ("DP-1|3840x2160" per line): the first monitor; empty when there is none.
QString firstMonitorFromGsrList(const QString &text);

} // namespace recorder
