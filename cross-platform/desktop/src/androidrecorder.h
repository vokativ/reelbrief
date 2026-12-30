#pragma once
#include "micrecorder.h"
#include "recorder.h"

#include <QList>
#include <QMetaType>
#include <QProcess>
#include <QProcessEnvironment>
#include <QSize>
#include <QTimer>

// ---- Phone mode (Android) -------------------------------------------------------------------------------------
// Video comes from scrcpy (the phone's screen, no window, no phone sound), the app log from `adb logcat`, the
// voice from this computer's microphone. The brief engine gets the three as --audio / --logs / --log-format
// android / --start-epoch / --source-label (see RecordingResult).

enum class AndroidTransport { Unknown, Usb, Wifi, Emulator };

// One line of `adb devices -l`.
struct AndroidDevice {
    QString serial;
    QString model;   // "Pixel 8"; empty when adb did not say
    QString state;   // "device" (usable), "unauthorized" (USB debugging not allowed yet), "offline", ...
    AndroidTransport transport = AndroidTransport::Unknown;
    QString transportId;

    // "Android · Pixel 8" (the serial when the model is unknown): the name in lists and the brief's source.
    QString label() const;
    // "USB", "Wi-Fi", "Emulator", or "" when unknown.
    QString transportLabel() const;
    // "Pixel 8 · Wi-Fi" / "Pixel 8 · USB" / "Pixel 8" (when Unknown): concise label for the pill.
    QString pillLabel() const;
    // "Android · Pixel 8 · Wi-Fi" (plus optional local disambiguator suffix).
    QString displayTitle(const QString &disambiguator = {}) const;
    // Whether recording can start: the phone is unlocked and trusts this computer.
    bool ready() const { return state == QLatin1String("device"); }
    bool operator==(const AndroidDevice &) const = default;
};
Q_DECLARE_METATYPE(AndroidDevice)

// Plain sentence naming every kept file (video, optional microphone WAV, optional device log).
QString androidKeptFilesNotice(const QString &baseSentence, const QString &videoPath,
                               const QString &audioPath, const QString &logPath);

// Shared child environment for every adb and scrcpy invocation: strips ADB_TRACE,
// ANDROID_ADB_SERVER_ADDRESS, and ADB_SERVER_SOCKET so pairing codes and sessions stay local.
QProcessEnvironment sanitizedAndroidEnv(const QString &adb = {}, const QString &scrcpy = {});

// `adb devices -l` output -> devices, in adb's order. Header, blank and daemon lines ("* daemon started
// successfully") and anything that is not "<serial> <state> ..." are skipped. Phones that are not ready are kept
// with their state, so the UI can say "Allow USB debugging on the phone".
QList<AndroidDevice> parseAdbDevices(const QByteArray &adbDevicesL);

// scrcpy and adb. Both searched by tools::find (next to the app, <app>/tools, PATH, usual install places); on
// Windows scrcpy is also looked for in the winget package folder. adb is the one that sits next to scrcpy when
// there is one (they must be the same version, or the two fight over the adb server), else any adb.
// Empty when not found.
QString findScrcpy();
QString findAdb();

// Where ReelBrief's on-demand verified Android helper (scrcpy + adb) is installed.
// Inside an MSIX package this uses the unvirtualized LocalCache path so child processes (scrcpy,
// adb, reelbrief-cli) all see the exact same folder.
QString androidToolsDir();
QString androidToolsDirFor(const QString &dataDir, const QString &localAppData, const QString &packageFamily);

// "Phone recording needs adb and scrcpy on this computer. ..." with the install hint of this platform.
QString androidToolsMissingReason();

// Where phone recordings are written. scrcpy is a program of its own, and when the app is installed as an MSIX
// package the programs it starts do not see the app's private copy of AppData: a folder the app made in
// "%LOCALAPPDATA%\ReelBrief" exists for scrcpy nowhere, so it could not create its file there ("Failed to open
// output file"). In a package the folder is therefore the one that private copy really lives in
// (%LOCALAPPDATA%\Packages\<package family>\LocalCache\Local\...), which every program sees. Elsewhere it is
// <data>/recordings.
QString androidRecordingsDir();
// The pure part: `dataDir` (under `localAppData`) as seen from outside the package `packageFamily`; unchanged when
// the package family is empty (not packaged) or `dataDir` is not under `localAppData`. Forward slashes.
QString packagedDataDir(const QString &dataDir, const QString &localAppData, const QString &packageFamily);

// Command lines (without the program name).
//   scrcpy: this phone, no window, no phone sound (the Mac app records none either), straight into a .mkv (which
//           survives an unclean stop; the .mp4 is made afterwards)
//   adb:    the log, every line stamped with epoch seconds + microseconds, starting at "now"
//   ffmpeg: stream-copy of the .mkv into an .mp4 that does not exist yet
QStringList scrcpyArguments(const QString &serial, const QString &mkvPath);
QStringList logcatArguments(const QString &serial);
QStringList androidRemuxArguments(const QString &mkv, const QString &mp4);

// What scrcpy printed -> one plain sentence for the user (the phone is not unlocked, not connected, scrcpy is too
// old, ...; else its last error line).
QString plainScrcpyError(const QByteArray &scrcpyOutput);
// `ffprobe -show_entries stream=width,height -of csv=p=0` ("1080,2400") -> size; invalid when unreadable.
QSize parseVideoSize(const QByteArray &ffprobeCsv);

// Looks for phones with `adb devices -l` and reports what it found. Never blocks: adb runs as a child process
// with a 5 second limit. The caller decides how often to refresh() (a few seconds while the phone list is shown).
class AndroidDeviceScanner : public QObject {
    Q_OBJECT
public:
    explicit AndroidDeviceScanner(QObject *parent = nullptr);
    ~AndroidDeviceScanner() override;

    // Start a scan. Ignored while one is running.
    void refresh();
    void setAdbProgramOverride(const QString &path);
    bool scanning() const { return m_process.state() != QProcess::NotRunning; }
    // The adb of the last scan (the one to use for anything else too); looked up when there was no scan yet.
    QString adbProgram();
    const QList<AndroidDevice> &devices() const { return m_devices; }

signals:
    // After every scan whose answer differs from the previous one (and after the first).
    void devicesChanged(const QList<AndroidDevice> &devices);
    // Transient adb failure or timeout: the previously known device list is preserved.
    void scanFailed(const QString &sentence);
    void scanningChanged(bool scanning);
    // adb cannot be found/started: the plain sentence (androidToolsMissingReason). Sent once until adb is found again.
    void missingTool(const QString &sentence);

private:
    void publish(const QList<AndroidDevice> &devices);
    void reportMissing();

    QProcess m_process;
    QTimer m_timeout;
    QString m_adb;
    QString m_adbOverride;
    QList<AndroidDevice> m_devices;
    bool m_published = false;
    bool m_reportedMissing = false;
    bool m_timedOut = false;
};

// Records one phone. Same asynchronous contract as every Recorder.
//   <data>/recordings/reelbrief-phone-<yyyyMMdd-HHmmss>[-N].reserved     the claim on the name
//   ...                                                    .mkv           scrcpy's recording (kept when the remux fails)
//   ...                                                    .partial.mp4   the remux while it runs
//   ...                                                    .mp4           the result: picture only, no audio track
//   ...                                                    .logcat.txt    `adb logcat -v epoch,usec` (kept when it holds lines)
//   ...                                                    .mic.wav       this computer's microphone (kept when it holds sound)
// Only the `microphone` switch of RecordingOptions applies: the phone's own sound is never recorded and
// `computerSound` is ignored. The microphone starts together with the first video frame, so the WAV and the video
// begin at the same moment. started(epochMs) is the clock time of that moment.
// The result has no audio track in the .mp4: audioPath is the microphone WAV (when it was on and holds sound),
// logPath/logFormat "android" the log (when it holds lines), sourceLabel the device label.
// A phone that is unplugged while recording ends the recording by itself: finished(ok = true) with the file up to
// that point and `error` set to "The phone was disconnected. ..." (a notice, the file is good).
class AndroidRecorder : public Recorder {
    Q_OBJECT
public:
    explicit AndroidRecorder(const AndroidDevice &device, QObject *parent = nullptr);
    ~AndroidRecorder() override;

    // The phone to record. Ignored while a recording is running.
    void setDevice(const AndroidDevice &device);
    const AndroidDevice &device() const { return m_device; }
    // What scrcpy printed (its last 8 KB, both streams): for diagnosing a recording that did not start or end well.
    QByteArray scrcpyOutput() const { return m_scrcpyOut; }

    QString unavailableReason() const override;
    void start(const RecordingOptions &options) override;
    void stop() override;
    void releaseRecording() override;

private:
    enum class State { Idle, Starting, Recording, Stopping, Remuxing, Probing };

    void onScrcpyOutput();
    void onScrcpyFinished();
    void pollForStart();
    void noteStart();
    void interruptScrcpy();
    void stopSideRecorders();
    void afterScrcpyExit();
    void remux();
    void onRemuxFinished(int code, QProcess::ExitStatus status);
    void probeSize();
    void finishOk();
    void finishWithSideFiles(RecordingResult result);
    void finish(const RecordingResult &result);
    void fail(const QString &message);
    void removeTemporaries();
    void releaseStem();

    AndroidDevice m_device;
    State m_state = State::Idle;
    bool m_microphone = false;
    bool m_startSeen = false;    // scrcpy has begun writing the video
    bool m_disconnected = false;
    qint64 m_startEpochMs = 0;
    QString m_stem;              // the reserved name without extension; empty when none is held
    QString m_mkv, m_part, m_mp4, m_log, m_wav;
    int m_width = 0, m_height = 0;
    QProcess m_scrcpy;
    QProcess m_logcat;
    QProcess m_ffmpeg;
    QProcess m_probe;
    MicRecorder m_mic;
    QByteArray m_scrcpyOut, m_ffmpegErr, m_probeOut;
    QTimer m_poll;               // while starting: the file appearing also counts as a start
    QTimer m_limit;              // scrcpy that ignores the stop is killed, a hung ffprobe too
    qint64 m_pollTicks = 0;
};
