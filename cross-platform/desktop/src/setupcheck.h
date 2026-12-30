#pragma once
#include "androidtoolsdownload.h"
#include "voicedownload.h"
#include <QByteArray>
#include <QElapsedTimer>
#include <QObject>
#include <QString>
#include <QTimer>
#include <QUrl>
#include <QVariantList>
#include <QtQml/qqmlregistration.h>

#include <memory>
#include <optional>

class QJSEngine;
class QProcess;
class QQmlEngine;
class QMediaDevices;

// What the Setup window needs to know: is the engine (`reelbrief-cli`) there, are its tools and the voice model in
// place, is a microphone plugged in. The engine is asked with `reelbrief-cli doctor --json`.
namespace setupcheck {

// One line of the doctor's report: a program or a file the engine needs.
struct Item {
    QString name;  // the engine's own key: ffmpeg, ffprobe, whisper-cli, adb, scrcpy, videoDecoders, voiceModel, vadModel
    QString label; // the same in plain words
    bool found = false; // the voice model counts as found only when it is complete and checked (`valid`)
    bool required = false;
    QString hint;  // what to do about it (an install command), empty when nothing is missing
    QString path;  // where it was found, empty when not
};

struct Report {
    bool ready = false;        // everything Brief mode needs is there
    bool androidReady = false; // adb and scrcpy are there
    QString os;
    QString backend;     // vulkan | cpu | openvino | directml | coreml-metal
    QString backendName; // Vulkan | CPU | ...
    QList<Item> items;   // tools, video decoders, voice model, speech detector, in the engine's order
    std::optional<VoiceModel> download;
};

// The engine's `doctor --json` output (version 1). Tolerates lines before and after the JSON line. Nothing when the
// output is not a version 1 report.
std::optional<Report> parseDoctor(const QByteArray &output);
// "Speech-to-text (whisper-cli)" for "whisper-cli"; unknown keys keep their own name.
QString plainLabel(const QString &name);
// {name, label, found, required, hint, path}
QVariantMap toVariant(const Item &item);

// Can this app use the microphone? Windows can switch it off for all apps, for desktop apps, or for one app, and it
// asks once per app: the first time nothing is decided and a recording fails if nobody answers. The numbers are what
// the QML property SetupCheck.microphoneAccess holds, in this order.
enum class MicAccess {
    Allowed = 0,
    BlockedForApp = 1,  // off for ReelBrief (its own switch, or the user said no when Windows asked)
    BlockedForAll = 2,  // off for all apps (Windows Settings, or a policy)
    NoDevice = 3,       // no microphone is plugged in or turned on
    PromptRequired = 4, // Windows has not been asked yet: asking is the way to get it
};

// The consent store's "Value" entries that matter, each "Allow", "Deny" or empty (not there). Case does not matter.
struct MicrophoneConsent {
    QString policy;      // HKLM ...\microphone\Value: a policy that overrides the user
    QString global;      // HKCU ...\microphone\Value: "Microphone access" for all apps
    QString app;         // ...\microphone\<package family name>\Value, or ...\NonPackaged\<exe>\Value
    QString desktopApps; // ...\microphone\NonPackaged\Value: "Let desktop apps access your microphone" (unpackaged only)
    bool packaged = false; // the app runs from an MSIX package: Windows keeps its decision under its package family name
};
// The pure decision, used when Windows itself cannot be asked: blocked for all first, then blocked for this app, then
// no device, then allowed when the app's own value (or, unpackaged, the desktop switch) says so. A packaged app with
// no value of its own has not been asked yet: PromptRequired, never "allowed".
MicAccess microphoneAccessFrom(const MicrophoneConsent &consent, bool hasInputDevice);
// The consent store's name of a program: its path with "#" for every "\" (and "/").
QString consentKeyForExe(const QString &exePath);
// This app's access, read now through MicrophoneGate (Windows: Windows' own answer; elsewhere Allowed unless there is
// no microphone).
MicAccess microphoneAccess();
// "" when Allowed; else a plain sentence for the user.
QString microphoneProblem(MicAccess access);
// Windows: opens Settings > Privacy > Microphone. Elsewhere nothing happens.
void openMicrophoneSettings();
// `reelbrief-desktop --mic-probe`: one line of JSON with what each oracle says about this app right now (Windows' app
// capability check, the device access check, the consent store, the package, and what opening the default microphone
// returns). {"supported":false} elsewhere. Needs no QGuiApplication.
QByteArray microphoneProbeJson();

class MicrophoneSystem; // the calls into Windows, behind an interface (setupcheck.cpp); tests get a fake

} // namespace setupcheck

// Asks Windows about the microphone and keeps what it said. The one place that knows how to get access: from a
// user's click, request() asks Windows (RequestAccessAsync, then the Media Capture prompt when that did nothing), and
// when nobody can be asked any more it opens Windows Settings and watches until the setting changes. Never blocks;
// every signal comes on the thread that made it (the main thread). One per process.
//
// Tests: with REELBRIEF_FAKE_RECORDER set, REELBRIEF_FAKE_MICROPHONE says what "Windows" answers (read at every use):
//   (empty) allowed; app | user: off for this app; all | system: off for all apps; none: no microphone;
//   prompt: not asked yet and no question can be asked (both requests do nothing); prompt:allow | prompt:deny: the
//   first request is answered by a person; prompt:allow2: the first request does nothing, the second is answered
//   (allow); prompt:hang: a request that never ends; flip:<ms>:<state>: allowed, then <state> after <ms>.
class MicrophoneGate : public QObject {
    Q_OBJECT
public:
    static MicrophoneGate *instance();
    ~MicrophoneGate() override;

    // True where Windows is asked (Windows, or the fake of the tests): elsewhere the desktop does not gate recording.
    bool applies() const;
    // Windows' answer now (also what changes `access()`).
    setupcheck::MicAccess check();
    // What the last check() said; PromptRequired before the first.
    setupcheck::MicAccess access() const { return m_access; }
    // request() is waiting for Windows (or for the person it asked).
    bool asking() const { return m_asking; }
    // Settings was opened and the setting is being watched (stops on a change, or after a while).
    bool watching() const { return m_watching; }
    // How often the setting should be read while recording (Windows tells when it changes, this is the net under it).
    int pollIntervalMs();

    // A user's click on "fix the microphone": not asked yet -> the request ladder; off -> Settings and a watch;
    // allowed or no device -> nothing. requestFinished() follows in every case.
    void request();
    // Opens Windows Settings and watches until the setting changes (or two minutes have passed).
    void openSettingsAndWatch();
    // Gives up waiting for an answer (the request's result is ignored if it comes later); requestFinished() follows.
    void cancel();
    // Stops everything in flight and forgets what was read (tests start clean).
    void reset();

    // What was done since the last reset(): requests made per rung (1 = the app capability, 2 = Media Capture) and how
    // often Settings was opened. Tests and the debugging commands read them.
    int requestsMade(int rung) const { return rung == 1 ? m_requests[0] : rung == 2 ? m_requests[1] : 0; }
    int settingsOpened() const { return m_settingsOpened; }
    // How often Windows told by itself that the setting changed (AccessChanged), since the last reset().
    int notifications() const { return m_notifications; }

signals:
    // Windows' answer changed (also when Windows said so by itself, or the watch noticed).
    void accessChanged(setupcheck::MicAccess now, setupcheck::MicAccess before);
    void askingChanged();
    // The ladder ended (or was given up): this is the access it ended with.
    void requestFinished(setupcheck::MicAccess access);

private:
    explicit MicrophoneGate(QObject *parent);
    setupcheck::MicrophoneSystem *system();
    void runLadder();
    void afterRung(int rung, bool answered);
    void finishLadder(setupcheck::MicAccess access);
    void setAsking(bool asking);
    void startWatch();
    void stopWatch();
    void onSystemChanged();

    std::unique_ptr<setupcheck::MicrophoneSystem> m_real;
    std::unique_ptr<setupcheck::MicrophoneSystem> m_fake;
    QTimer *m_watchTimer;
    QTimer *m_askTimer;
    QElapsedTimer m_watchClock;
    setupcheck::MicAccess m_access = setupcheck::MicAccess::PromptRequired;
    setupcheck::MicAccess m_watchFrom = setupcheck::MicAccess::PromptRequired;
    bool m_known = false;
    bool m_asking = false;
    bool m_watching = false;
    bool m_down = false; // the application is closing: nothing is created again
    quint64 m_generation = 0;
    int m_requests[2] = {0, 0};
    int m_settingsOpened = 0;
    int m_notifications = 0;
};

// QML singleton `SetupCheck`. refresh() runs the check in the background; every property is valid at any time (the
// result of the last finished check, or "not checked yet").
class SetupCheck : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    Q_PROPERTY(bool checking READ checking NOTIFY changed)
    Q_PROPERTY(bool cliFound READ cliFound NOTIFY changed)
    // The engine says Brief mode can run (tools, video decoders and the voice model are all there).
    Q_PROPERTY(bool ready READ ready NOTIFY changed)
    // A plain sentence when the check could not be done (engine missing, crashed, too slow); empty otherwise.
    Q_PROPERTY(QString error READ error NOTIFY changed)
    // Every item of the report: [{name, label, found, required, hint, path}]
    Q_PROPERTY(QVariantList items READ items NOTIFY changed)
    // The required items that are missing, and the optional ones for phone recording (adb, scrcpy).
    Q_PROPERTY(QVariantList problems READ problems NOTIFY changed)
    Q_PROPERTY(QVariantList phoneItems READ phoneItems NOTIFY changed)
    Q_PROPERTY(bool androidReady READ androidReady NOTIFY changed)
    Q_PROPERTY(bool voiceModelReady READ voiceModelReady NOTIFY changed)
    // The voice model is an English-only one (its file ends in ".en.bin"), so other spoken languages cannot work.
    Q_PROPERTY(bool voiceModelEnglishOnly READ voiceModelEnglishOnly NOTIFY changed)
    Q_PROPERTY(QString voiceModelHint READ voiceModelHint NOTIFY changed)
    Q_PROPERTY(bool canDownloadVoice READ canDownloadVoice NOTIFY changed)
    Q_PROPERTY(int downloadPercent READ downloadPercent NOTIFY downloadChanged)
    Q_PROPERTY(QString downloadError READ downloadError NOTIFY downloadChanged)
    Q_PROPERTY(bool canDownloadAndroidTools READ canDownloadAndroidTools CONSTANT)
    Q_PROPERTY(int androidDownloadPercent READ androidDownloadPercent NOTIFY androidDownloadChanged)
    Q_PROPERTY(QString androidDownloadError READ androidDownloadError NOTIFY androidDownloadChanged)
    Q_PROPERTY(int androidDownloadApproxMB READ androidDownloadApproxMB CONSTANT)
    // "Vulkan", "CPU", ... what the speech engine computes on; empty until checked.
    Q_PROPERTY(QString backendName READ backendName NOTIFY changed)
    Q_PROPERTY(bool microphonePresent READ microphonePresent NOTIFY microphoneChanged)
    // setupcheck::MicAccess as a number (0 allowed, 1 off for ReelBrief, 2 off for all apps, 3 no microphone, 4 Windows
    // has not been asked yet) and its sentence ("" when there is nothing to say). Read again on refresh(),
    // refreshMicrophone() and whenever Windows says the setting changed.
    Q_PROPERTY(int microphoneAccess READ microphoneAccess NOTIFY microphoneChanged)
    Q_PROPERTY(QString microphoneProblem READ microphoneProblem NOTIFY microphoneChanged)
    // Windows has the microphone switched off for this app or for all apps.
    Q_PROPERTY(bool microphoneBlocked READ microphoneBlocked NOTIFY microphoneChanged)
    Q_PROPERTY(QString microphoneName READ microphoneName NOTIFY microphoneChanged)
    // True where openMicrophoneSettings() does something (Windows).
    Q_PROPERTY(bool microphoneSettingsAvailable READ microphoneSettingsAvailable CONSTANT)
    // requestMicrophone() is waiting for Windows (or for the person it asked).
    Q_PROPERTY(bool microphoneAsking READ microphoneAsking NOTIFY microphoneChanged)
public:
    // No default on purpose: a default-constructible singleton would be instantiated by the QML engine itself
    // instead of going through create().
    explicit SetupCheck(QObject *parent);
    ~SetupCheck() override;

    // The engine's singleton: one per QML engine, owned by it.
    static SetupCheck *create(QQmlEngine *qmlEngine, QJSEngine *);

    bool checking() const { return m_checking; }
    bool cliFound() const { return m_cliFound; }
    bool ready() const { return m_report && m_report->ready; }
    QString error() const { return m_error; }
    QVariantList items() const;
    QVariantList problems() const;
    QVariantList phoneItems() const;
    bool androidReady() const { return m_report && m_report->androidReady; }
    bool voiceModelReady() const;
    bool voiceModelEnglishOnly() const;
    QString voiceModelHint() const;
    bool canDownloadVoice() const { return m_report && m_report->download.has_value(); }
    int downloadPercent() const { return m_downloadPercent; }
    QString downloadError() const { return m_downloadError; }
    Q_INVOKABLE void downloadVoice();
    Q_INVOKABLE void cancelDownload();
    bool canDownloadAndroidTools() const;
    int androidDownloadPercent() const { return m_androidDownloadPercent; }
    QString androidDownloadError() const { return m_androidDownloadError; }
    int androidDownloadApproxMB() const;
    Q_INVOKABLE void downloadAndroidTools();
    Q_INVOKABLE void cancelAndroidDownload();
    QString backendName() const { return m_report ? m_report->backendName : QString(); }
    bool microphonePresent() const { return m_microphonePresent; }
    int microphoneAccess() const { return static_cast<int>(m_microphoneAccess); }
    QString microphoneProblem() const { return setupcheck::microphoneProblem(m_microphoneAccess); }
    bool microphoneBlocked() const
    {
        return m_microphoneAccess == setupcheck::MicAccess::BlockedForApp
            || m_microphoneAccess == setupcheck::MicAccess::BlockedForAll;
    }
    QString microphoneName() const { return m_microphoneName; }
    bool microphoneSettingsAvailable() const;
    bool microphoneAsking() const { return MicrophoneGate::instance()->asking(); }

    // Starts a check; ignored while one runs. changed() follows when it starts and when it ends.
    Q_INVOKABLE void refresh();
    // Reads the microphone again (a device, or the switch in Windows Settings, changed); the engine is not asked.
    Q_INVOKABLE void refreshMicrophone();
    // Windows: opens Settings > Privacy > Microphone. Elsewhere nothing happens.
    Q_INVOKABLE void openMicrophoneSettings();
    // "Allow microphone": asks Windows (the request ladder of MicrophoneGate); where it cannot be asked, opens Settings.
    Q_INVOKABLE void requestMicrophone();
    // A folder chosen in a QML FolderDialog as a path, and back; the path in the words of this platform
    // (native separators, "~" for the home folder where that is the habit).
    Q_INVOKABLE QString pathOf(const QUrl &url) const;
    Q_INVOKABLE QUrl urlOf(const QString &path) const;
    Q_INVOKABLE QString displayPath(const QString &path) const;

signals:
    void changed();
    void microphoneChanged();
    void downloadChanged();
    void androidDownloadChanged();
    void androidToolsInstalled();

private:
    void updateMicrophone();
    void finishCheck(const QByteArray &output, const QString &failure);
    void dropProcess();

    QMediaDevices *m_devices = nullptr;
    QProcess *m_process = nullptr;
    QTimer *m_timeout = nullptr;
    std::optional<setupcheck::Report> m_report;
    VoiceDownload *m_download = nullptr;
    int m_downloadPercent = -1;
    QString m_downloadError;
    AndroidToolsDownload *m_androidDownload = nullptr;
    int m_androidDownloadPercent = -1;
    QString m_androidDownloadError;
    bool m_checking = false;
    bool m_cliFound = true;
    bool m_microphonePresent = false;
    bool m_microphoneChecked = false;
    setupcheck::MicAccess m_microphoneAccess = setupcheck::MicAccess::PromptRequired;
    QString m_microphoneName;
    QString m_error;
};
