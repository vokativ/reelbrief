#pragma once
#include <QDateTime>
#include <QElapsedTimer>
#include <QPointer>
#include <QObject>
#include <QProcess>
#include <QSettings>
#include <QList>
#include <QStringList>
#include <QTemporaryDir>
#include <QThread>
#include <QUrl>
#include <QTimer>
#include <QVariantList>
#include <QtQml/qqmlregistration.h>

#include "androidrecorder.h"
#include "briefrunner.h"
#include "inputlog.h"
#include "recorder.h"

#include <atomic>
#include <memory>

class GlobalHotkeys;
class Platform;
class QQmlEngine;
class QJSEngine;
class QQuickWindow;

// App state + actions, exposed to QML as the singleton `App`. The tray, the control socket and the
// QML windows all drive the same slots; QML only binds to the properties.
class Controller : public QObject {
    Q_OBJECT
    QML_NAMED_ELEMENT(App)
    QML_SINGLETON
    // `recording` is true from the first captured frame to Stop. `starting` covers the time before (the
    // capture is being set up, maybe the screen share picker is open); `locked` = starting or recording.
    Q_PROPERTY(bool recording READ recording NOTIFY recordingChanged)
    Q_PROPERTY(bool starting READ starting NOTIFY phaseChanged)
    Q_PROPERTY(bool locked READ locked NOTIFY phaseChanged)
    // The two sound switches (settings `captureMic`, `captureSystemAudio`, both on by default). Ignored while locked.
    Q_PROPERTY(bool captureMic READ captureMic WRITE setCaptureMic NOTIFY captureMicChanged)
    Q_PROPERTY(bool captureSystemAudio READ captureSystemAudio WRITE setCaptureSystemAudio NOTIFY captureSystemAudioChanged)
    // A plain sentence about what went wrong with the last Record/Stop; empty when all is well.
    Q_PROPERTY(QString notice READ notice NOTIFY noticeChanged)
    Q_PROPERTY(bool processing READ processing NOTIFY phaseChanged)
    Q_PROPERTY(QString lastRecording READ lastRecording NOTIFY lastRecordingChanged)
    Q_PROPERTY(int seconds READ seconds NOTIFY elapsedChanged)
    Q_PROPERTY(QString elapsed READ elapsed NOTIFY elapsedChanged)
    Q_PROPERTY(int flags READ flags NOTIFY flagsChanged)
    Q_PROPERTY(int mode READ mode WRITE setMode NOTIFY modeChanged)
    // Flags make sense when the recording makes notes: false in Video mode (the pill dims its FLAG key).
    Q_PROPERTY(bool flagsAvailable READ flagsAvailable NOTIFY phaseChanged)
    // The flag key caps light up for a moment when a flag came from the hotkey or the socket
    // (shows people the shortcut works); the FLAG button lights for every flag.
    Q_PROPERTY(bool keysLit READ keysLit NOTIFY keysLitChanged)
    Q_PROPERTY(bool flagPulse READ flagPulse NOTIFY flagPulseChanged)
    Q_PROPERTY(QStringList flagKeys READ flagKeys CONSTANT)
    Q_PROPERTY(QStringList recordKeys READ recordKeys CONSTANT)
    Q_PROPERTY(QString flagShortcut READ flagShortcut CONSTANT)     // "Ctrl ⇧ 8"
    Q_PROPERTY(QString recordShortcut READ recordShortcut CONSTANT) // "Ctrl ⇧ 9"
    // The pill's short label: "Desktop", the app picked in Prefs.onlyAppName, or the phone's model. Frozen while recording.
    Q_PROPERTY(QString sourceLabel READ sourceLabel NOTIFY sourceLabelChanged)
    // Where the notes go (setting `saveFolder`, default ~/Documents/ReelBrief) and where a Video-only recording goes
    // (setting `videosFolder`, default ~/Videos/ReelBrief). Setting saveFolder also puts it first in Prefs.recentProjects.
    Q_PROPERTY(QString saveFolder READ saveFolder WRITE setSaveFolder NOTIFY saveFolderChanged)
    Q_PROPERTY(QString videosFolder READ videosFolder WRITE setVideosFolder NOTIFY videosFolderChanged)
    // "Screen or Device": one entry per thing that can be recorded, [{id, kind: "screen"|"phone", title, ready, hint}],
    // screens first (the main screen first of them). `selectedSource` is the id of the chosen one (always one of them);
    // it is remembered for the session, and falls back to the main screen when a phone goes away. Locked while recording.
    Q_PROPERTY(QVariantList sources READ sources NOTIFY sourcesChanged)
    Q_PROPERTY(QString selectedSource READ selectedSource NOTIFY sourcesChanged)
    Q_PROPERTY(bool phoneSelected READ phoneSelected NOTIFY sourcesChanged)
    // A plain sentence under the list when no phone is shown (none connected, or adb/scrcpy are missing).
    Q_PROPERTY(QString phoneHint READ phoneHint NOTIFY sourcesChanged)
    Q_PROPERTY(bool scanning READ scanning NOTIFY scanningChanged)
    // The shortcut keys could not be registered (another app owns one): a plain sentence, "" when fine or not applicable.
    Q_PROPERTY(QString hotkeyProblem READ hotkeyProblem NOTIFY hotkeyProblemChanged)
    // The session folder (<project>/feedback/<session>) of the last brief; "" if none.
    Q_PROPERTY(QString lastSession READ lastSession NOTIFY lastSessionChanged)
    // What the panel's "latest" row is about: "brief" (lastSession), "video" (a Video-only recording, lastRecording) or "".
    Q_PROPERTY(QString latestKind READ latestKind NOTIFY latestChanged)
    // The project folder's name for a brief, the file's name for a video.
    Q_PROPERTY(QString latestName READ latestName NOTIFY latestChanged)
    // Clicks and app switches can be logged on this computer (InputLog::available()).
    Q_PROPERTY(bool canLogClicks READ canLogClicks CONSTANT)
public:
    explicit Controller(Platform *platform, QObject *parent = nullptr);
    ~Controller() override;

    static Controller *create(QQmlEngine *, QJSEngine *);
    // "MM:SS" below one hour, "H:MM:SS" from then on.
    static QString formatElapsed(int seconds);

    bool recording() const { return m_phase == Phase::Recording; }
    bool starting() const { return m_phase == Phase::Starting; }
    bool locked() const { return m_phase == Phase::Starting || m_phase == Phase::Recording; }
    // The notes are being made from the recording that just ended.
    bool processing() const { return m_phase == Phase::Processing; }
    bool captureMic() const { return m_captureMic; }
    void setCaptureMic(bool on);
    bool captureSystemAudio() const { return m_captureSystemAudio; }
    void setCaptureSystemAudio(bool on);
    QString notice() const { return m_notice; }
    // What `--last` prints: the FEEDBACK.md of the last brief, the .mp4 in the videos folder after a Video-only
    // recording, or the recording itself when the brief could not be made. Empty until one exists.
    QString lastRecording() const { return m_lastRecording; }
    int seconds() const { return m_seconds; }
    QString elapsed() const { return formatElapsed(m_seconds); }
    int flags() const { return m_flags; }
    // 0 Brief, 1 Brief + Video, 2 Video. Remembered (setting `mode`); the mode at Record decides what Stop makes.
    int mode() const { return m_mode; }
    void setMode(int mode);
    bool flagsAvailable() const;
    QString saveFolder() const;
    void setSaveFolder(const QString &folder);
    QString videosFolder() const;
    void setVideosFolder(const QString &folder);
    bool keysLit() const { return m_keysLit; }
    bool flagPulse() const { return m_flagPulse; }
    QStringList flagKeys() const { return {QStringLiteral("Ctrl"), QStringLiteral("\u21E7"), QStringLiteral("8")}; }
    QStringList recordKeys() const { return {QStringLiteral("Ctrl"), QStringLiteral("\u21E7"), QStringLiteral("9")}; }
    QString flagShortcut() const { return flagKeys().join(QLatin1Char(' ')); }
    QString recordShortcut() const { return recordKeys().join(QLatin1Char(' ')); }
    QString sourceLabel() const;
    QVariantList sources() const;
    QString selectedSource() const;
    bool phoneSelected() const;
    QString phoneHint() const;
    bool scanning() const { return m_scanning; }
    QString hotkeyProblem() const;
    QString lastSession() const { return m_lastSession; }
    QString latestKind() const;
    QString latestName() const;
    bool canLogClicks() const { return InputLog::available(); }

    // One line reply per control command: toggle flag status last copy panel quit.
    QString handleCommand(const QString &command);

    // The windows are created on first use (the tray-only state stays small). Never null.
    QQuickWindow *pillWindow();
    QQuickWindow *panelWindow();

    // Freeze the state to given values and show/hide the pill accordingly: screenshots and tests.
    // Stops the clock; the next toggle() starts a normal recording again.
    void preview(bool recording, int seconds, int flags, bool keysLit);
    // Tests and screenshots: show these phones in the source list without looking for any (see refreshSources).
    void previewSources(const QList<AndroidDevice> &phones);

    // The global shortcuts (main.cpp makes them in the running app only): Ctrl+Shift+9 toggles, Ctrl+Shift+8 flags
    // (registered only while a recording makes notes). A key that could not be taken is shown once as a notice.
    void attachHotkeys(GlobalHotkeys *hotkeys);

public slots:
    void toggle();
    // A flag from the hotkey / control socket: lights the key caps.
    void flag();
    // A flag from a button (pill, tray): the user is not using the keys, so they stay dark.
    void flagClick();
    // Puts the AI prompt of the last finished brief on the clipboard; the sample prompt until one exists.
    void copyPrompt();
    // While the notes are being made: stop making them. The recording stays where it is, the notice says where.
    void cancelNotes();
    void showPanel();
    void hidePanel();
    void togglePanel();
    void quit();

    // The windows (created on first use, then shown again and raised). The panel closes when one opens.
    void showSettings();
    void showSetup();
    void showReview(const QString &sessionDir);
    // The review window saved its edits: the notes (and the AI prompt) of the last brief are the reviewed ones.
    void briefReviewed(const QString &reportPath, const QString &prompt);
    // The latest brief's FEEDBACK.md (or the latest video) in its program / selected in the file manager.
    void openNotes();
    void showInFolder();
    void reviewLatest();
    // A folder picked in a QML FolderDialog becomes the folder the notes go into.
    void useSaveFolder(const QUrl &folder);
    // The same for the folder a Video-only recording goes into.
    void useVideosFolder(const QUrl &folder);
    // "Screen or Device": choose what to record (ignored while recording or when the id is not in `sources`), and look
    // for phones again (never blocks; `scanning` is true meanwhile).
    void selectSource(const QString &id);
    void refreshSources();

signals:
    void recordingChanged();
    void phaseChanged();
    void captureMicChanged();
    void captureSystemAudioChanged();
    void noticeChanged();
    void lastRecordingChanged();
    void lastSessionChanged();
    void latestChanged();
    void elapsedChanged();
    void flagsChanged();
    void modeChanged();
    void keysLitChanged();
    void flagPulseChanged();
    void saveFolderChanged();
    void videosFolderChanged();
    void sourcesChanged();
    void sourceLabelChanged();
    void scanningChanged();
    void hotkeyProblemChanged();
    // Something the user should hear about outside the app ("Brief Ready"); the tray shows it as a message.
    void briefReady(const QString &title, const QString &body);

private slots:
    void onPromptConfirmed(int mode, bool dontAskAgain);

private:
    enum class Phase { Idle, Starting, Recording, Saving, Processing };

    // One thing in the "Screen or Device" list.
    struct Source {
        QString id;         // "screen:<QScreen::name>" ("screen:" for the system's own picker), "phone:<serial>"
        QString screenName; // screens only: what RecordingOptions::screen takes
        AndroidDevice device; // phones only
        bool phone = false;
        bool ready = true;
        QString title;
        QString hint;
    };

    void start();
    void beginRecording();
    void stop();
    void setPhase(Phase phase);
    void setNotice(const QString &notice, bool problem = false);
    void setLastRecording(const QString &path);
    void setLastSession(const QString &session);
    void setLatest(bool brief);
    void onStarted(qint64 startEpochMs);
    void onFinished(const RecordingResult &result);
    void onFailed(const QString &message);
    // Everything that ends with the capture (Stop, a failure, a phone that was unplugged): clock, pill, shortcut, click log.
    void endCapture();
    void startBrief(const RecordingResult &result);
    void onBriefFinished(bool ok);
    void onVerified(const brief::Verdict &verdict);
    // The notes were not made (or not known to be): the recording stays, and the notice says where it is.
    void keepRecording(const QString &what, bool problem = true);
    // Video mode. Returns true when it is still busy (the microphone is being put into the video); then
    // finishRecording() comes by itself.
    bool saveVideo(const RecordingResult &result);
    void moveVideo(const QString &recording, const QString &mic, const QString &log, const QString &noSoundReason);
    void onMuxFinished(int exitCode, QProcess::ExitStatus status);
    void finishRecording();
    void tick();
    void addFlag(bool viaKeys);
    void ensureEngine();
    QQuickWindow *createWindow(const QString &type);
    QQuickWindow *showWindow(QPointer<QQuickWindow> &slot, const QString &type);
    void announcePillSurface();
    void onHotkeyProblemChanged();
    void setFlagHotkey(bool on);
    void connectRecorder(Recorder *recorder);
    Recorder *recorderForSelection();
    QList<Source> buildSources() const;
    const Source *effectiveSource() const;
    QString computeSourceLabel() const;
    void rebuildSources();
    void setScanning(bool scanning);
    void startInputLog(qint64 startEpochMs);
    QJsonArray inputEventsJson(const RecordingResult &result) const;

    Platform *m_platform;
    Recorder *m_desktop;            // this computer's screen (createRecorder)
    AndroidRecorder *m_phone = nullptr; // created when a phone is first recorded
    Recorder *m_recorder;           // the one recording right now (or the last one): the one Stop and release go to
    QSettings m_settings;
    QQmlEngine *m_engine = nullptr;
    QQuickWindow *m_pill = nullptr;
    QQuickWindow *m_panel = nullptr;
    QPointer<QQuickWindow> m_settingsWindow;
    QPointer<QQuickWindow> m_setupWindow;
    QPointer<QQuickWindow> m_reviewWindow;
    QPointer<QQuickWindow> m_promptWindow;
    QTimer m_ticker;
    QTimer m_pulseTimer;
    QTimer m_keysTimer;
    QElapsedTimer m_clock;
    Phase m_phase = Phase::Idle;
    bool m_captureMic = true;
    bool m_captureSystemAudio = true;
    bool m_quitWhenIdle = false;
    QString m_notice;
    QString m_resultNotice; // what the recorder said about a recording it kept ("The phone was disconnected. ...")
    QString m_lastRecording;
    QString m_lastSession;
    bool m_latestIsVideo = false; // the newest result is a Video-only recording, not a brief
    QString m_lastVideo;          // that recording, in the videos folder
    bool m_keysLit = false;
    bool m_flagPulse = false;
    bool m_surfaceAnnounced = false;
    int m_seconds = 0;
    int m_flags = 0;
    int m_mode = 0;
    // What this recording was started with: the mode at Record decides what Stop produces, whatever
    // the panel shows later.
    int m_recordedMode = 0;
    qint64 m_startEpochMs = 0;    // wall clock of the first frame, 0 = unknown
    double m_startOffsetSec = 0;  // how long after it the clock (m_clock) started
    QList<brief::Flag> m_flagLog; // every flag of this recording, for events.json

    // "Screen or Device"
    QList<Source> m_sources;
    QList<AndroidDevice> m_phones; // what the last scan found
    AndroidDeviceScanner *m_scanner = nullptr;
    QString m_sourceId;            // the chosen source; "" = the main screen
    Source m_recordedSource;       // the source of the recording that is running (or ran last)
    QString m_recordedLabel;       // its pill label
    QString m_phoneMissing;        // adb/scrcpy are missing: the sentence for under the list
    bool m_scanning = false;

    // Shortcuts and click log
    QPointer<GlobalHotkeys> m_hotkeys;
    QString m_shownHotkeyProblem;
    InputLog *m_inputLog = nullptr;
    QList<InputEvent> m_inputEvents; // of the recording that just ended
    QSize m_inputVideo;              // the video size those clicks were mapped to
    bool m_inputNamed = false;

    // Video-only recording of a phone: the microphone is put into the video by ffmpeg.
    struct VideoSave {
        QString recording, mic, log, target, partial;
    } m_save;
    QProcess m_mux;
    QTimer m_muxLimit;

    BriefRunner *m_brief;
    // The brief being made: what it was made from, and what the project folder held before it began (a report
    // counts only when its session folder is new and written after that).
    struct BriefJob {
        QString video;           // the recording being turned into a brief
        QString events;          // its events.json
        QString audio;           // a phone's microphone file; empty = none
        QString log;             // a phone's device log; empty = none
        QString projectDir;
        QStringList sessionsBefore;
        QDateTime started;
        bool keepVideo = false;  // Brief + Video: a verified copy must be kept with the notes
        // The CLI's receipt goes into a folder of its own that only this user can enter, fresh for this run; it is
        // removed with the job.
        std::shared_ptr<QTemporaryDir> receiptDir;
        QString receiptFile;
        QString id; // brief::newJobId(): given to the CLI (--job), which must stamp its session and receipt with it
        // Stop Making Notes / Quit set it; the CLI wait, the receipt check (also on its own thread) and the final
        // delete all look at it, so the cancellation holds until the recording is actually deleted.
        std::shared_ptr<std::atomic_bool> stop;
        bool cancelled() const { return stop && stop->load(); }
    } m_job;
    QPointer<QThread> m_verifier; // checks the receipt (and compares the kept video) off the UI thread
    QString m_aiPrompt;           // of the last finished brief; empty until there is one
    static inline Controller *s_instance = nullptr;
};
