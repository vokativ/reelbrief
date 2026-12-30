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
#include "androidwifi.h"
#include "launchrouter.h"
#include "portalshortcuts.h"
#include "setupcheck.h"
#include "briefrunner.h"
#include "inputlog.h"
#include "recorder.h"
#include "subtitlerunner.h"

#include <atomic>
#include <memory>

class GlobalHotkeys;
class WaylandWindowRecorder;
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
    // What the notice offers to do about it: "microphone" (open Windows' microphone privacy settings) or "".
    Q_PROPERTY(QString noticeAction READ noticeAction NOTIFY noticeChanged)
    // The notice is the microphone sentence the panel already says in the warning under the switches (with its own
    // buttons): the panel does not say it twice.
    Q_PROPERTY(bool noticeInWarning READ noticeInWarning NOTIFY noticeChanged)
    // What Windows lets ReelBrief do with the microphone: "allowed", "prompt" (Windows has not been asked: Allow
    // microphone asks), "asking" (waiting for the answer), "denied" (off in Windows Settings) or "nodevice". Always
    // "allowed" where Windows does not gate the microphone. Refreshed by refreshMicrophone() and whenever Windows says
    // the setting changed.
    Q_PROPERTY(QString microphoneState READ microphoneState NOTIFY microphoneWarningChanged)
    // A plain sentence for the panel to show under the sound switches while the state is not "allowed"; "" otherwise.
    // `Fixable`: Windows Settings can turn it back on (fixMicrophone() opens it).
    Q_PROPERTY(QString microphoneWarning READ microphoneWarning NOTIFY microphoneWarningChanged)
    Q_PROPERTY(bool microphoneWarningFixable READ microphoneWarningFixable NOTIFY microphoneWarningChanged)
    // While recording: Windows turned the microphone off (or it was unplugged); the sentence for the panel and the
    // result ("... at 02:14; the rest has no voice."). "" when it did not.
    Q_PROPERTY(QString microphoneLostNote READ microphoneLostNote NOTIFY microphoneLostChanged)
    Q_PROPERTY(bool processing READ processing NOTIFY phaseChanged)
    // 4-step segmented progress shown in the pill and panel while the brief is being built.
    Q_PROPERTY(int processingStep READ processingStep NOTIFY processingProgressChanged)
    Q_PROPERTY(int processingTotalSteps READ processingTotalSteps NOTIFY processingProgressChanged)
    Q_PROPERTY(QString processingTitle READ processingTitle NOTIFY processingProgressChanged)
    Q_PROPERTY(QString processingDetail READ processingDetail NOTIFY processingProgressChanged)
    // Video-mode standalone `.srt` subtitle state shown in the Latest video card.
    Q_PROPERTY(QString subtitleState READ subtitleState NOTIFY subtitleStateChanged)
    Q_PROPERTY(QString subtitleMessage READ subtitleMessage NOTIFY subtitleStateChanged)
    Q_PROPERTY(QString subtitleAction READ subtitleAction NOTIFY subtitleStateChanged)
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
    Q_PROPERTY(QStringList flagKeys READ flagKeys NOTIFY shortcutsChanged)
    Q_PROPERTY(QStringList recordKeys READ recordKeys NOTIFY shortcutsChanged)
    Q_PROPERTY(QString flagShortcut READ flagShortcut NOTIFY shortcutsChanged)     // "Ctrl ⇧ 8"
    Q_PROPERTY(QString recordShortcut READ recordShortcut NOTIFY shortcutsChanged) // "Ctrl ⇧ 9"
    // Linux XDG Portal GlobalShortcuts (#13)
    Q_PROPERTY(bool portalShortcutsAvailable READ portalShortcutsAvailable NOTIFY shortcutsChanged)
    Q_PROPERTY(int portalShortcutsVersion READ portalShortcutsVersion NOTIFY shortcutsChanged)
    Q_PROPERTY(QString portalShortcutsState READ portalShortcutsState NOTIFY shortcutsChanged)
    Q_PROPERTY(QString recordShortcutStatus READ recordShortcutStatus NOTIFY shortcutsChanged)
    Q_PROPERTY(QString flagShortcutStatus READ flagShortcutStatus NOTIFY shortcutsChanged)
    Q_PROPERTY(QString shortcutsBindingHint READ shortcutsBindingHint NOTIFY shortcutsChanged)
    Q_PROPERTY(bool recordShortcutVerified READ recordShortcutVerified NOTIFY shortcutsChanged)
    Q_PROPERTY(bool flagShortcutVerified READ flagShortcutVerified NOTIFY shortcutsChanged)
    // Safe shortcut rehearsal (#13)
    Q_PROPERTY(QString rehearsalState READ rehearsalState NOTIFY rehearsalChanged)
    Q_PROPERTY(bool rehearsalRecordSeen READ rehearsalRecordSeen NOTIFY rehearsalChanged)
    Q_PROPERTY(bool rehearsalFlagSeen READ rehearsalFlagSeen NOTIFY rehearsalChanged)
    Q_PROPERTY(bool rehearsalStopSeen READ rehearsalStopSeen NOTIFY rehearsalChanged)
    Q_PROPERTY(QString rehearsalMessage READ rehearsalMessage NOTIFY rehearsalChanged)
    Q_PROPERTY(QString rehearsalDuplicateWarning READ rehearsalDuplicateWarning NOTIFY rehearsalChanged)
    // Safe hidden pill while recording (#16)
    Q_PROPERTY(bool canHidePill READ canHidePill NOTIFY hidePillChanged)
    Q_PROPERTY(bool hidePillActive READ hidePillActive NOTIFY hidePillChanged)
    Q_PROPERTY(QString hidePillBlocker READ hidePillBlocker NOTIFY hidePillChanged)
    Q_PROPERTY(QString hidePillFlagWarning READ hidePillFlagWarning NOTIFY hidePillChanged)
    Q_PROPERTY(bool trayConfirmed READ trayConfirmed NOTIFY hidePillChanged)
    // The pill's short label: "Desktop", the app picked in Prefs.onlyAppName, or the phone's model. Frozen while recording.
    Q_PROPERTY(QString sourceLabel READ sourceLabel NOTIFY sourceLabelChanged)
    // Where the notes go (setting `saveFolder`, default ~/Documents/ReelBrief) and where a Video-only recording goes
    // (setting `videosFolder`, default ~/Videos/ReelBrief). Setting saveFolder also puts it first in Prefs.recentProjects.
    Q_PROPERTY(QString saveFolder READ saveFolder WRITE setSaveFolder NOTIFY saveFolderChanged)
    Q_PROPERTY(QString videosFolder READ videosFolder WRITE setVideosFolder NOTIFY videosFolderChanged)
    // "Screen or Device": one entry per thing that can be recorded, [{id, kind: "screen"|"phone", title, ready, hint}],
    // screens first (the main screen first of them). `selectedSource` preserves a missing/unready phone choice instead
    // of silently falling back to the desktop screen. Locked while recording.
    Q_PROPERTY(QVariantList sources READ sources NOTIFY sourcesChanged)
    Q_PROPERTY(QString selectedSource READ selectedSource NOTIFY sourcesChanged)
    Q_PROPERTY(bool phoneSelected READ phoneSelected NOTIFY sourcesChanged)
    Q_PROPERTY(bool selectedSourceMissing READ selectedSourceMissing NOTIFY sourcesChanged)
    Q_PROPERTY(QString selectedSourceProblem READ selectedSourceProblem NOTIFY sourcesChanged)
    // A plain sentence under the list when no phone is shown (none connected, or adb/scrcpy are missing).
    Q_PROPERTY(QString phoneHint READ phoneHint NOTIFY sourcesChanged)
    Q_PROPERTY(bool scanning READ scanning NOTIFY scanningChanged)
    // Guided Android Wi-Fi connection sheet state.
    Q_PROPERTY(QVariantList androidPairingServices READ androidPairingServices NOTIFY androidWifiChanged)
    Q_PROPERTY(QVariantList androidConnectServices READ androidConnectServices NOTIFY androidWifiChanged)
    Q_PROPERTY(bool androidWifiBusy READ androidWifiBusy NOTIFY androidWifiChanged)
    Q_PROPERTY(QString androidWifiStatus READ androidWifiStatus NOTIFY androidWifiChanged)
    Q_PROPERTY(bool androidWifiError READ androidWifiError NOTIFY androidWifiChanged)
    Q_PROPERTY(bool androidMdnsDiscovering READ androidMdnsDiscovering NOTIFY androidWifiChanged)
    Q_PROPERTY(QString androidMdnsNote READ androidMdnsNote NOTIFY androidWifiChanged)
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
    int processingStep() const { return m_processingStep; }
    int processingTotalSteps() const { return m_processingTotalSteps; }
    QString processingTitle() const { return m_processingTitle; }
    QString processingDetail() const { return m_processingDetail; }
    QString subtitleState() const { return m_subtitleState; }
    QString subtitleMessage() const { return m_subtitleMessage; }
    QString subtitleAction() const { return m_subtitleAction; }
    void setTrayAvailable(bool available);
    bool captureMic() const { return m_captureMic; }
    void setCaptureMic(bool on);
    bool captureSystemAudio() const { return m_captureSystemAudio; }
    void setCaptureSystemAudio(bool on);
    QString notice() const { return m_notice; }
    QString noticeAction() const;
    bool noticeInWarning() const { return m_noticeAction == NoticeAction::MicrophoneState; }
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
    QStringList flagKeys() const;
    QStringList recordKeys() const;
    QString flagShortcut() const { return flagKeys().join(QLatin1Char(' ')); }
    QString recordShortcut() const { return recordKeys().join(QLatin1Char(' ')); }
    bool portalShortcutsAvailable() const;
    int portalShortcutsVersion() const;
    QString portalShortcutsState() const;
    QString recordShortcutStatus() const;
    QString flagShortcutStatus() const;
    QString shortcutsBindingHint() const;
    bool recordShortcutVerified() const;
    bool flagShortcutVerified() const;
    QString rehearsalState() const;
    bool rehearsalRecordSeen() const { return m_rehearsal.recordSeen; }
    bool rehearsalFlagSeen() const { return m_rehearsal.flagSeen; }
    bool rehearsalStopSeen() const { return m_rehearsal.stopSeen; }
    QString rehearsalMessage() const { return m_rehearsal.lastEventText; }
    QString rehearsalDuplicateWarning() const { return m_rehearsal.duplicateWarning; }
    bool canHidePill() const;
    bool hidePillActive() const;
    QString hidePillBlocker() const;
    QString hidePillFlagWarning() const;
    bool trayConfirmed() const { return m_trayConfirmed; }
    QString sourceLabel() const;
    QVariantList sources() const;
    QString selectedSource() const;
    bool phoneSelected() const;
    bool selectedSourceMissing() const;
    QString selectedSourceProblem() const;
    QString phoneHint() const;
    bool scanning() const { return m_scanning; }
    QVariantList androidPairingServices() const;
    QVariantList androidConnectServices() const;
    bool androidWifiBusy() const;
    QString androidWifiStatus() const { return m_androidWifiStatus; }
    bool androidWifiError() const { return m_androidWifiError; }
    bool androidMdnsDiscovering() const;
    QString androidMdnsNote() const { return m_androidMdnsNote; }
    QString hotkeyProblem() const;
    QString lastSession() const { return m_lastSession; }
    QString latestKind() const;
    QString latestName() const;
    bool canLogClicks() const { return InputLog::available(); }
    QString microphoneState() const;
    QString microphoneWarning() const;
    bool microphoneWarningFixable() const { return microphoneState() == QLatin1String("denied"); }
    QString microphoneLostNote() const;
    // The panel is an ordinary window (Windows) and not a popup; and it is on screen (not hidden, not minimized).
    bool panelIsWindow() const;
    bool panelShowing() const;
    // A recording was just made into notes or is being saved: the tray shows an orange dot.
    bool busy() const { return m_phase == Phase::Starting || m_phase == Phase::Saving || m_phase == Phase::Processing; }

    // One line reply per control command: toggle flag status last copy panel quit.
    QString handleCommand(const QString &command);

    // The windows are created on first use (the tray-only state stays small). Never null.
    QQuickWindow *pillWindow();
    QQuickWindow *panelWindow();

    // Freeze the state to given values and show/hide the pill accordingly: screenshots and tests.
    // Stops the clock; the next toggle() starts a normal recording again.
    void preview(bool recording, int seconds, int flags, bool keysLit);
    // Tests and screenshots: show the 4-step processing pill without running reelbrief-cli.
    void previewProcessing(int step, int totalSteps, const QString &title, const QString &detail);
    // Tests and screenshots: show these phones in the source list without looking for any (see refreshSources).
    void previewSources(const QList<AndroidDevice> &phones);

    // The global shortcuts (main.cpp makes them in the running app only): Ctrl+Shift+9 toggles, Ctrl+Shift+8 flags
    // (registered only while a recording makes notes). A key that could not be taken is shown once as a notice.
    void attachHotkeys(GlobalHotkeys *hotkeys);

public slots:
    // Record/Stop from the hotkey, the control socket and the tray: never asks Windows for anything (nobody is looking
    // at the window that would show the question), so a microphone that is not allowed yet is said in the panel.
    void toggle();
    // Record/Stop from a click in the panel: a microphone that Windows has not been asked about is asked now, and the
    // recording starts when the answer is yes.
    void recordClicked();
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
    // Windows: the microphone setting is read again (the panel calls it when it shows and when it is back in front).
    void refreshMicrophone();
    // Windows Settings > Microphone, and watch it: the panel says "Microphone is ready." when the switch goes on.
    void openMicrophoneSettings();
    // The Microphone chip: allowed -> switches the microphone off for recordings; off -> on; on but not allowed ->
    // fixMicrophone() (the orange chip means "fix it", never "turn off").
    void micChipClicked();
    // Not asked yet -> asks Windows; off in Settings -> opens Settings and watches; no microphone -> says so. Does
    // nothing while a question is open.
    void fixMicrophone();
    // Switches the microphone off and records.
    void recordWithoutMicrophone();
    // Stops waiting for Windows' answer (the question may stay on screen; its answer is ignored).
    void cancelMicrophoneRequest();
    // The button of the notice: what noticeAction says.
    void runNoticeAction();
    void quit();

    // The windows (created on first use, then shown again and raised). Settings, Setup, Check Your Notes and the Record
    // prompt are the side windows: one at a time, docked beside the panel when that is an ordinary window (Windows),
    // else the panel closes when one opens.
    void showSettings();
    void showSetup();
    // Called by SetupWindow's Done button: marks onboarding complete and opens the main panel via launchrouter.
    void completeSetup();
    // First launch only: runs the engine check in the background and opens Setup when the engine is not ready (a
    // required tool or the voice model is missing, or the engine was not found). When everything is there the
    // onboarding is marked done silently. The microphone never opens Setup (the panel shows it).
    void setupIfEngineMissing();
    // Acts on the button shown next to the Video-mode subtitle status line (stop | retry | setup | folder).
    void runSubtitleAction();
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
    void switchToScreen();
    void refreshSources();
    void showConnectAndroid();
    void refreshAndroidWifiDiscovery();
    void pairAndroidWifi(const QString &endpoint, const QString &code);
    void connectAndroidWifi(const QString &endpoint);
    void disconnectAndroidPhone(const QString &serial);
    void cancelAndroidWifiAction();
    void setupPortalShortcuts();
    void configurePortalShortcuts();
    void declinePortalShortcuts();
    void startShortcutTest();
    void endShortcutTest();
    void simulateShortcutTimeoutForTests();
    void markTrayConfirmed();
    void invalidateShortcutVerification();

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
    void androidWifiChanged();
    void hotkeyProblemChanged();
    void shortcutsChanged();
    void rehearsalChanged();
    void hidePillChanged();
    void microphoneWarningChanged();
    void microphoneLostChanged();
    void processingProgressChanged();
    void subtitleStateChanged();
    // Something the user should hear about outside the app ("Brief Ready"); the tray shows it as a message.
    void briefReady(const QString &title, const QString &body);

private slots:
    void onPromptConfirmed(int mode, bool dontAskAgain);
    void onPanelMoved();
    void onSideWindowResized();

private:
    enum class Phase { Idle, Starting, Recording, Saving, Processing };
    enum class NoticeAction { None, Microphone, MicrophoneState };

    // One thing in the "Screen or Device" list.
    struct Source {
        QString id;         // "screen:<QScreen::name>" ("screen:" for Whole screen), "window:" (One window), "phone:<serial>"
        QString screenName; // screens only: what RecordingOptions::screen takes
        AndroidDevice device; // phones only
        bool phone = false;
        bool window = false;
        bool ready = true;
        QString title;
        QString hint;
        QString detail;     // screens: "<W>×<H>" (+ " · main"), the second line of the row
    };

    void start(bool fromClick = false);
    void beginRecording();
    void stop();
    void setPhase(Phase phase);
    void setNotice(const QString &notice, bool problem = false, NoticeAction action = NoticeAction::None);
    QString withResultNotice(const QString &message) const;
    // A failure the user must see: the panel comes back (when they started from it or were away while recording), with
    // the notice and its button; otherwise the tray says it.
    void reportProblem(const QString &message);
    bool m_problemShowsPanel = false;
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
    void setProcessingProgress(int step, int totalSteps, const QString &title, const QString &detail);
    void clearProcessingProgress();
    void setSubtitleState(const QString &state, const QString &message, const QString &action = {});
    void scheduleVideoSubtitles(const QString &videoPath, const QString &separateAudio);
    void enqueueSubtitleJob(const subtitles::Job &job, bool front = false);
    void startNextSubtitleJob();
    void onSubtitlesFinished(const subtitles::Job &job, const subtitles::Result &result);
    launchrouter::State currentLaunchState() const;
    void finishRecording();
    void tick();
    void addFlag(bool viaKeys);
    void ensureEngine();
    QQuickWindow *createWindow(const QString &type);
    QQuickWindow *showWindow(QPointer<QQuickWindow> &slot, const QString &type);
    // The panel as an ordinary window (Windows): where it opens, keeping it on screen, remembering where it was put.
    void placePanel(QQuickWindow *panel);
    void keepPanelOnScreen();
    void savePanelPosition();
    // Side windows: docked beside the panel.
    QList<QQuickWindow *> sideWindows() const;
    void dockSideWindow(QQuickWindow *window);
    void redockSideWindows();
    // Record with the microphone on while it is not allowed (or there is none): true when the recording must not
    // start. A click may ask Windows (the recording then starts by itself on a yes); anything else says why in the
    // panel, which is always shown for it (a tray message has no button to fix it).
    bool microphoneBlocksStart(bool fromClick);
    // Reads Windows' answer now (Allowed where it is not asked) and remembers it.
    setupcheck::MicAccess readMicrophone();
    void updateMicrophoneState();
    void onMicrophoneChanged(setupcheck::MicAccess now, setupcheck::MicAccess before);
    void onMicrophoneRequestFinished(setupcheck::MicAccess access);
    void reportMicrophoneProblem(setupcheck::MicAccess access, bool asked);
    void microphoneLost(setupcheck::MicAccess now);
    void announcePillSurface();
    void onHotkeyProblemChanged();
    void handleShortcutAction(const QString &action, const QString &source);
    QString currentShortcutsSignature() const;
    void recoverPillIfUnsafe();
    void notifyHidePillChanged();
    void updateOneWindowPlatformFlag();
    void setFlagHotkey(bool on);
    void connectRecorder(Recorder *recorder);
    Recorder *recorderForSelection();
    QList<Source> buildSources() const;
    const Source *effectiveSource() const;
    QString computeSourceLabel() const;
    void rebuildSources();
    void setScanning(bool scanning);
    void ensureWifiManager();
    QVariantList wifiServicesFor(bool pairing) const;
    void setAndroidWifiStatus(const QString &status, bool isError);
    void stopPostPairPoll();
    void startInputLog(qint64 startEpochMs);
    QJsonArray inputEventsJson(const RecordingResult &result) const;

    Platform *m_platform;
    Recorder *m_desktop;            // this computer's screen (createRecorder)
    WaylandWindowRecorder *m_windowRecorder = nullptr; // Wayland "One window" capture (created when available)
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
    QPointer<QQuickWindow> m_androidConnectWindow;
    QTimer m_ticker;
    QTimer m_pulseTimer;
    QTimer m_keysTimer;
    QElapsedTimer m_clock;
    Phase m_phase = Phase::Idle;
    bool m_captureMic = true;
    bool m_captureSystemAudio = true;
    bool m_quitWhenIdle = false;
    QString m_notice;
    NoticeAction m_noticeAction = NoticeAction::None;
    setupcheck::MicAccess m_micAccess = setupcheck::MicAccess::Allowed; // what Windows said at the last read
    bool m_micRead = false;        // m_micAccess is from a real read
    QString m_micShownState;       // microphoneState() as of the last microphoneWarningChanged
    bool m_pendingStart = false;   // Record asked Windows for the microphone: the recording starts on a yes
    bool m_recordedMic = false;    // the recording that runs (or ran last) was asked to record the microphone
    int m_micLostAt = -1;          // second of the recording at which the microphone stopped; -1 = it did not
    setupcheck::MicAccess m_micLostTo = setupcheck::MicAccess::Allowed;
    QTimer m_micPoll;              // while recording: reads Windows' answer now and then, under its own notifications
    NoticeAction m_resultAction = NoticeAction::None;
    QTimer m_panelSaveTimer;
    bool m_panelPlaced = false; // placePanel() has put the (ordinary-window) panel somewhere: its position means something
    QRect m_panelFrame;         // where the panel is (title bar and borders included); the window's own geometry lags a move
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
    QString m_selectedPhoneLabel;
    QString m_selectedPhonePillLabel;
    QString m_promptSourceId;
    Source m_recordedSource;       // the source of the recording that is running (or ran last)
    QString m_recordedLabel;       // its pill label
    QString m_phoneMissing;        // adb/scrcpy are missing: the sentence for under the list
    QString m_scanError;           // transient adb scan failure (preserves previous list)
    bool m_scanning = false;
    AndroidWifiManager *m_wifi = nullptr;
    QString m_androidWifiStatus;
    bool m_androidWifiError = false;
    QString m_androidMdnsNote;
    QTimer m_postPairPoll;
    int m_postPairTicks = 0;
    QStringList m_wifiSerialsBeforePair;

    // Shortcuts and click log
    QPointer<GlobalHotkeys> m_hotkeys;
    QString m_shownHotkeyProblem;
    ShortcutRehearsal m_rehearsal;
    QTimer m_rehearsalTimer;
    bool m_trayConfirmed = false;
    bool m_pillHiddenThisTake = false;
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
    SubtitleRunner *m_subtitles = nullptr;
    QList<subtitles::Job> m_subtitleQueue;
    subtitles::Job m_lastSubtitleJob;
    bool m_subtitlePausedForRecording = false;
    QString m_subtitleState;
    QString m_subtitleMessage;
    QString m_subtitleAction;
    int m_processingStep = 0;
    int m_processingTotalSteps = 4;
    QString m_processingTitle;
    QString m_processingDetail;
    bool m_trayAvailable = true;
    bool m_engineMissing = false;
    QDateTime m_recordedStartTime;
    bool m_recordedSaveSubtitles = true;
    QString m_recordedLanguage;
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
