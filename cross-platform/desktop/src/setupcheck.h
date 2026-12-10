#pragma once
#include <QObject>
#include <QString>
#include <QUrl>
#include <QVariantList>
#include <QtQml/qqmlregistration.h>

#include <optional>

class QJSEngine;
class QProcess;
class QQmlEngine;
class QTimer;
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
};

// The engine's `doctor --json` output (version 1). Tolerates lines before and after the JSON line. Nothing when the
// output is not a version 1 report.
std::optional<Report> parseDoctor(const QByteArray &output);
// "Speech-to-text (whisper-cli)" for "whisper-cli"; unknown keys keep their own name.
QString plainLabel(const QString &name);
// {name, label, found, required, hint, path}
QVariantMap toVariant(const Item &item);

} // namespace setupcheck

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
    // "Vulkan", "CPU", ... what the speech engine computes on; empty until checked.
    Q_PROPERTY(QString backendName READ backendName NOTIFY changed)
    Q_PROPERTY(bool microphonePresent READ microphonePresent NOTIFY microphoneChanged)
    Q_PROPERTY(QString microphoneName READ microphoneName NOTIFY microphoneChanged)
    // True where openMicrophoneSettings() does something (Windows).
    Q_PROPERTY(bool microphoneSettingsAvailable READ microphoneSettingsAvailable CONSTANT)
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
    QString backendName() const { return m_report ? m_report->backendName : QString(); }
    bool microphonePresent() const { return m_microphonePresent; }
    QString microphoneName() const { return m_microphoneName; }
    bool microphoneSettingsAvailable() const;

    // Starts a check; ignored while one runs. changed() follows when it starts and when it ends.
    Q_INVOKABLE void refresh();
    // Windows: opens Settings > Privacy > Microphone. Elsewhere nothing happens.
    Q_INVOKABLE void openMicrophoneSettings();
    // A folder chosen in a QML FolderDialog as a path, and back; the path in the words of this platform
    // (native separators, "~" for the home folder where that is the habit).
    Q_INVOKABLE QString pathOf(const QUrl &url) const;
    Q_INVOKABLE QUrl urlOf(const QString &path) const;
    Q_INVOKABLE QString displayPath(const QString &path) const;

signals:
    void changed();
    void microphoneChanged();

private:
    void updateMicrophone();
    void finishCheck(const QByteArray &output, const QString &failure);
    void dropProcess();

    QMediaDevices *m_devices = nullptr;
    QProcess *m_process = nullptr;
    QTimer *m_timeout = nullptr;
    std::optional<setupcheck::Report> m_report;
    bool m_checking = false;
    bool m_cliFound = true;
    bool m_microphonePresent = false;
    bool m_microphoneChecked = false;
    QString m_microphoneName;
    QString m_error;
};
