#pragma once
#include <QElapsedTimer>
#include <QObject>
#include <QSettings>
#include <QStringList>
#include <QTimer>
#include <QtQml/qqmlregistration.h>

class Platform;
class Recorder;
struct RecordingResult;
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
    Q_PROPERTY(QString lastRecording READ lastRecording NOTIFY lastRecordingChanged)
    Q_PROPERTY(int seconds READ seconds NOTIFY elapsedChanged)
    Q_PROPERTY(QString elapsed READ elapsed NOTIFY elapsedChanged)
    Q_PROPERTY(int flags READ flags NOTIFY flagsChanged)
    Q_PROPERTY(int mode READ mode WRITE setMode NOTIFY modeChanged)
    // The flag key caps light up for a moment when a flag came from the hotkey or the socket
    // (shows people the shortcut works); the FLAG button lights for every flag.
    Q_PROPERTY(bool keysLit READ keysLit NOTIFY keysLitChanged)
    Q_PROPERTY(bool flagPulse READ flagPulse NOTIFY flagPulseChanged)
    Q_PROPERTY(QStringList flagKeys READ flagKeys CONSTANT)
    Q_PROPERTY(QStringList recordKeys READ recordKeys CONSTANT)
    Q_PROPERTY(QString flagShortcut READ flagShortcut CONSTANT)     // "Ctrl ⇧ 8"
    Q_PROPERTY(QString recordShortcut READ recordShortcut CONSTANT) // "Ctrl ⇧ 9"
    Q_PROPERTY(QString sourceLabel READ sourceLabel CONSTANT)
public:
    explicit Controller(Platform *platform, QObject *parent = nullptr);
    ~Controller() override;

    static Controller *create(QQmlEngine *, QJSEngine *);
    // "MM:SS" below one hour, "H:MM:SS" from then on.
    static QString formatElapsed(int seconds);

    bool recording() const { return m_phase == Phase::Recording; }
    bool starting() const { return m_phase == Phase::Starting; }
    bool locked() const { return m_phase == Phase::Starting || m_phase == Phase::Recording; }
    bool captureMic() const { return m_captureMic; }
    void setCaptureMic(bool on);
    bool captureSystemAudio() const { return m_captureSystemAudio; }
    void setCaptureSystemAudio(bool on);
    QString notice() const { return m_notice; }
    // Path of the last finished recording (the .mp4); empty until one exists.
    QString lastRecording() const { return m_lastRecording; }
    int seconds() const { return m_seconds; }
    QString elapsed() const { return formatElapsed(m_seconds); }
    int flags() const { return m_flags; }
    int mode() const { return m_mode; }
    void setMode(int mode);
    bool keysLit() const { return m_keysLit; }
    bool flagPulse() const { return m_flagPulse; }
    QStringList flagKeys() const { return {QStringLiteral("Ctrl"), QStringLiteral("\u21E7"), QStringLiteral("8")}; }
    QStringList recordKeys() const { return {QStringLiteral("Ctrl"), QStringLiteral("\u21E7"), QStringLiteral("9")}; }
    QString flagShortcut() const { return flagKeys().join(QLatin1Char(' ')); }
    QString recordShortcut() const { return recordKeys().join(QLatin1Char(' ')); }
    QString sourceLabel() const { return QStringLiteral("Desktop"); }

    // One line reply per control command: toggle flag status last copy panel quit.
    QString handleCommand(const QString &command);

    // The windows are created on first use (the tray-only state stays small). Never null.
    QQuickWindow *pillWindow();
    QQuickWindow *panelWindow();

    // Freeze the state to given values and show/hide the pill accordingly: screenshots and tests.
    // Stops the clock; the next toggle() starts a normal recording again.
    void preview(bool recording, int seconds, int flags, bool keysLit);

public slots:
    void toggle();
    // A flag from the hotkey / control socket: lights the key caps.
    void flag();
    // A flag from a button (pill, tray): the user is not using the keys, so they stay dark.
    void flagClick();
    void copyPrompt();
    void showPanel();
    void hidePanel();
    void togglePanel();
    void quit();

signals:
    void recordingChanged();
    void phaseChanged();
    void captureMicChanged();
    void captureSystemAudioChanged();
    void noticeChanged();
    void lastRecordingChanged();
    void elapsedChanged();
    void flagsChanged();
    void modeChanged();
    void keysLitChanged();
    void flagPulseChanged();

private:
    enum class Phase { Idle, Starting, Recording, Saving };

    void start();
    void stop();
    void setPhase(Phase phase);
    void setNotice(const QString &notice);
    void onStarted();
    void onFinished(const RecordingResult &result);
    void onFailed(const QString &message);
    void tick();
    void addFlag(bool viaKeys);
    void ensureEngine();
    QQuickWindow *createWindow(const QString &type);
    void announcePillSurface();

    Platform *m_platform;
    Recorder *m_recorder;
    QSettings m_settings;
    QQmlEngine *m_engine = nullptr;
    QQuickWindow *m_pill = nullptr;
    QQuickWindow *m_panel = nullptr;
    QTimer m_ticker;
    QTimer m_pulseTimer;
    QTimer m_keysTimer;
    QElapsedTimer m_clock;
    Phase m_phase = Phase::Idle;
    bool m_captureMic = true;
    bool m_captureSystemAudio = true;
    bool m_quitWhenIdle = false;
    QString m_notice;
    QString m_lastRecording;
    bool m_keysLit = false;
    bool m_flagPulse = false;
    bool m_surfaceAnnounced = false;
    int m_seconds = 0;
    int m_flags = 0;
    int m_mode = 0;
    static inline Controller *s_instance = nullptr;
};
