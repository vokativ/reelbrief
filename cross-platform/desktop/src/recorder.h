#pragma once
#include <QByteArray>
#include <QObject>
#include <QString>
#include <QStringList>

#include <functional>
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
    // The caller is done with the last result: the notes are made, or it gave up. Until then the recording's
    // name stays claimed, so no other recording can be given a name the last one still uses.
    virtual void releaseRecording() {}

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

// What the capture is pointed at.
enum class CaptureMode {
    Portal,  // Wayland: the desktop portal (a share picker the first time, then a saved token)
    Monitor, // a named monitor (REELBRIEF_GSR_CAPTURE=monitor: unattended, no picker)
    Screen,  // X11: the whole screen; gpu-screen-recorder refuses the portal there
};
// `captureOverride` is REELBRIEF_GSR_CAPTURE, `sessionType` XDG_SESSION_TYPE; the booleans say whether WAYLAND_DISPLAY / DISPLAY are set.
CaptureMode captureMode(const QString &captureOverride, const QString &sessionType, bool waylandDisplay, bool x11Display);

// Suffix of the empty file that claims a recording name while it is in use.
inline const QString kReservationSuffix = QStringLiteral(".reserved");
// Claims `<dir>/<baseName>` (or `<baseName>-2`, `-3`, ...) for one recording and returns it without extension. The
// name is free only when none of the recording's files exist and the claim could be created exclusively.
// The caller removes `<stem>.reserved` when it is done. Empty when no name could be claimed (unwritable directory).
// The files are looked for again once the claim is held (a recording that finished meanwhile keeps its name).
// `beforeClaim` runs between the first look and the claim (tests make that gap observable).
QString reserveRecordingStem(const QString &dir, const QString &baseName,
                             const std::function<void(const QString &stem)> &beforeClaim = {});

// Whether a captured .mkv has picture. NoVideo only when ffprobe ran, exited 0 and listed streams without a
// video one. Unknown for everything else (no ffprobe, it hung, crashed, failed or said something unreadable):
// such a file is kept, never deleted.
enum class VideoProbe { Video, NoVideo, Unknown };
VideoProbe probeVideo(const QString &mkv);

} // namespace recorder
