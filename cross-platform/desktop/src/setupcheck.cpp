#include "setupcheck.h"

#include "androidrecorder.h"
#include "briefrunner.h"

#include <QCoreApplication>
#include <QDesktopServices>
#include <QDir>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMediaDevices>
#include <QAudioDevice>
#include <QProcess>
#include <QLoggingCategory>
#include <QMetaObject>
#include <QPointer>
#include <QQmlEngine>
#include <QSettings>
#include <QTimer>

#include <functional>

#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <appmodel.h>
#include <audioclient.h>
#include <mmdeviceapi.h>
#include <roapi.h>
#include <windows.devices.enumeration.h>
#include <windows.foundation.h>
#include <windows.media.capture.h>
#include <windows.security.authorization.appcapabilityaccess.h>
#include <winstring.h>
#include <wrl/client.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>

#include <string>
#endif

using namespace Qt::StringLiterals;

// QT_LOGGING_RULES="reelbrief.mic.debug=true" says what is asked of Windows about the microphone and what it answers.
Q_LOGGING_CATEGORY(lcMic, "reelbrief.mic", QtInfoMsg)

namespace setupcheck {

namespace {

constexpr int kCheckTimeoutMs = 60 * 1000; // the voice model's checksum is the slow part

QJsonObject parseObject(const QByteArray &output)
{
    QJsonParseError parseError;
    QJsonDocument doc = QJsonDocument::fromJson(output, &parseError);
    if (parseError.error == QJsonParseError::NoError && doc.isObject())
        return doc.object();
    // Something else printed before or after the one JSON line: take the last line that starts an object.
    const QList<QByteArray> lines = output.split('\n');
    for (auto line = lines.crbegin(); line != lines.crend(); ++line) {
        const QByteArray trimmed = line->trimmed();
        if (!trimmed.startsWith('{'))
            continue;
        doc = QJsonDocument::fromJson(trimmed, &parseError);
        if (parseError.error == QJsonParseError::NoError && doc.isObject())
            return doc.object();
    }
    return {};
}

Item toolItem(const QJsonObject &o)
{
    Item item;
    item.name = o.value("name"_L1).toString();
    item.found = o.value("found"_L1).toBool();
    item.required = o.value("required"_L1).toBool();
    item.hint = o.value("hint"_L1).toString();
    item.path = o.value("path"_L1).toString();
    item.label = plainLabel(item.name);
    return item;
}

// videoDecoders / voiceModel / vadModel: {found, required, hint, path?, valid?}
Item sectionItem(const QString &name, const QJsonObject &o)
{
    Item item = toolItem(o);
    item.name = name;
    item.label = plainLabel(name);
    if (o.contains("valid"_L1))
        item.found = o.value("valid"_L1).toBool();
    return item;
}

} // namespace

QString plainLabel(const QString &name)
{
    if (name == "ffmpeg"_L1)
        return QObject::tr("Video tool (ffmpeg)");
    if (name == "ffprobe"_L1)
        return QObject::tr("Video reader (ffprobe)");
    if (name == "whisper-cli"_L1)
        return QObject::tr("Speech-to-text (whisper-cli)");
    if (name == "adb"_L1)
        return QObject::tr("Phone connection (adb)");
    if (name == "scrcpy"_L1)
        return QObject::tr("Phone screen (scrcpy)");
    if (name == "videoDecoders"_L1)
        return QObject::tr("Video decoders");
    if (name == "voiceModel"_L1)
        return QObject::tr("Voice model");
    if (name == "vadModel"_L1)
        return QObject::tr("Speech detector");
    return name;
}

QVariantMap toVariant(const Item &item)
{
    return {{u"name"_s, item.name},         {u"label"_s, item.label}, {u"found"_s, item.found},
            {u"required"_s, item.required}, {u"hint"_s, item.hint},   {u"path"_s, item.path}};
}

std::optional<Report> parseDoctor(const QByteArray &output)
{
    const QJsonObject root = parseObject(output);
    if (root.value("version"_L1).toInt() != 1 || !root.value("ready"_L1).isBool() || !root.value("tools"_L1).isArray())
        return std::nullopt;
    Report report;
    report.ready = root.value("ready"_L1).toBool();
    report.androidReady = root.value("androidReady"_L1).toBool();
    report.os = root.value("os"_L1).toString();
    report.backend = root.value("backend"_L1).toString();
    report.backendName = root.value("backendName"_L1).toString();
    const QJsonArray tools = root.value("tools"_L1).toArray();
    for (const QJsonValue &tool : tools) {
        if (tool.isObject())
            report.items.append(toolItem(tool.toObject()));
    }
    for (const char *key : {"videoDecoders", "voiceModel", "vadModel"}) {
        const QJsonValue section = root.value(QLatin1StringView(key));
        if (section.isObject())
            report.items.append(sectionItem(QLatin1StringView(key), section.toObject()));
    }
    const auto voice = root.value("voiceModel"_L1).toObject();
    const auto download = voice.value("download"_L1).toObject();
    const VoiceModel model{QUrl(download.value("url"_L1).toString()), voice.value("path"_L1).toString(),
                           QByteArray::fromHex(download.value("sha256"_L1).toString().toLatin1()),
                           download.value("bytes"_L1).toInteger()};
    if (!voice.value("valid"_L1).toBool() && model.url.scheme() == "https"_L1 && model.bytes > 0
        && model.sha256.size() == 32 && QDir::isAbsolutePath(model.path))
        report.download = model;
    return report;
}

namespace {

bool isValue(const QString &value, QLatin1StringView wanted)
{
    return value.trimmed().compare(wanted, Qt::CaseInsensitive) == 0;
}

#ifdef Q_OS_WIN
const QString kConsentStore = u"Software\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\microphone"_s;

QString consentValue(const QString &root, const QString &subKey)
{
    QSettings store(root + u"\\"_s + kConsentStore, QSettings::NativeFormat);
    const QString key = subKey.isEmpty() ? u"Value"_s : subKey + u"/Value"_s;
    return store.value(key).toString();
}

// The package family name when the app runs from an MSIX package, else empty.
QString packageFamilyName()
{
    UINT32 length = 0;
    if (GetCurrentPackageFamilyName(&length, nullptr) != ERROR_INSUFFICIENT_BUFFER || length <= 1)
        return {};
    std::wstring family(length, L'\0');
    if (GetCurrentPackageFamilyName(&length, family.data()) != ERROR_SUCCESS)
        return {};
    return QString::fromWCharArray(family.c_str());
}

MicrophoneConsent readMicrophoneConsent()
{
    const QString hkcu = u"HKEY_CURRENT_USER"_s;
    MicrophoneConsent consent;
    consent.policy = consentValue(u"HKEY_LOCAL_MACHINE"_s, QString());
    consent.global = consentValue(hkcu, QString());
    const QString family = packageFamilyName();
    consent.packaged = !family.isEmpty();
    if (consent.packaged) {
        consent.app = consentValue(hkcu, family);
    } else {
        consent.app = consentValue(hkcu, u"NonPackaged/"_s + consentKeyForExe(QCoreApplication::applicationFilePath()));
        consent.desktopApps = consentValue(hkcu, u"NonPackaged"_s);
    }
    return consent;
}

QString hresultText(HRESULT hr)
{
    return u"0x%1"_s.arg(quint32(hr), 8, 16, QLatin1Char('0'));
}
#endif

} // namespace

MicAccess microphoneAccessFrom(const MicrophoneConsent &consent, bool hasInputDevice)
{
    if (isValue(consent.policy, "Deny"_L1) || isValue(consent.global, "Deny"_L1))
        return MicAccess::BlockedForAll;
    if (isValue(consent.app, "Deny"_L1) || isValue(consent.desktopApps, "Deny"_L1))
        return MicAccess::BlockedForApp;
    if (!hasInputDevice)
        return MicAccess::NoDevice;
    if (isValue(consent.app, "Allow"_L1))
        return MicAccess::Allowed;
    // An unpackaged program that Windows has not recorded yet is covered by the desktop switch (on unless denied above).
    if (!consent.packaged && consent.app.isEmpty())
        return MicAccess::Allowed;
    // A packaged app has its own record once Windows has asked; without one nobody was asked.
    return MicAccess::PromptRequired;
}

QString consentKeyForExe(const QString &exePath)
{
    QString key = exePath;
    key.replace(u'\\', u'#');
    key.replace(u'/', u'#');
    return key;
}

MicAccess microphoneAccess()
{
    return MicrophoneGate::instance()->check();
}

QString microphoneProblem(MicAccess access)
{
    switch (access) {
    case MicAccess::BlockedForApp:
        return QCoreApplication::translate("setupcheck", "Microphone access is off for ReelBrief. Turn it on in Windows Settings.");
    case MicAccess::BlockedForAll:
        return QCoreApplication::translate("setupcheck", "Microphone access is off for all apps in Windows Settings.");
    case MicAccess::NoDevice:
        return QCoreApplication::translate("setupcheck", "No microphone was found.");
    case MicAccess::PromptRequired:
        return QCoreApplication::translate("setupcheck", "ReelBrief needs your permission to use the microphone.");
    case MicAccess::Allowed:
        break;
    }
    return {};
}

void openMicrophoneSettings()
{
#ifdef Q_OS_WIN
    QDesktopServices::openUrl(QUrl(u"ms-settings:privacy-microphone"_s));
#endif
}

// ---- The calls into Windows, behind an interface -------------------------------------------------------------------

// What the gate needs from Windows. `request` never blocks: `done` comes later on the Qt thread (never after the object
// is gone), with whether the request took long enough for a person to have answered it. `changed` is called on the Qt
// thread when Windows says the setting changed.
class MicrophoneSystem {
public:
    using Done = std::function<void(bool answered)>;
    virtual ~MicrophoneSystem() = default;
    virtual MicAccess check() = 0;
    virtual void request(int rung, Done done) = 0; // rung 1: the app capability's own request, 2: the Media Capture prompt
    virtual void openSettings() = 0;
    virtual int pollIntervalMs() const = 0;
    virtual int watchIntervalMs() const = 0;
    virtual int watchLimitMs() const = 0;
    std::function<void()> changed;
};

namespace {

// A request that came back sooner than this was not answered by a person.
constexpr qint64 kPersonMs = 400;
// A request that nobody has answered after this long is given up on (the gate gives up sooner).
constexpr qint64 kPollLimitMs = 4 * 60 * 1000;

// Not Windows: the setting does not exist; only a missing microphone matters.
class PlainMicrophone final : public MicrophoneSystem {
public:
    MicAccess check() override
    {
        return QMediaDevices::audioInputs().isEmpty() ? MicAccess::NoDevice : MicAccess::Allowed;
    }
    void request(int, Done done) override { QTimer::singleShot(0, [done = std::move(done)] { done(false); }); }
    void openSettings() override {}
    int pollIntervalMs() const override { return 2000; }
    int watchIntervalMs() const override { return 1000; }
    int watchLimitMs() const override { return 120000; }
};

MicAccess fakeState(const QString &word)
{
    if (word == u"app" || word == u"user")
        return MicAccess::BlockedForApp;
    if (word == u"all" || word == u"system")
        return MicAccess::BlockedForAll;
    if (word == u"none")
        return MicAccess::NoDevice;
    if (word == u"prompt")
        return MicAccess::PromptRequired;
    return MicAccess::Allowed;
}

// Tests: what REELBRIEF_FAKE_MICROPHONE says (see MicrophoneGate). The variable is read at every use, so a test changes
// the answer by changing it; what a request did (a person said yes) lasts until the variable changes.
class FakeMicrophone final : public MicrophoneSystem {
public:
    FakeMicrophone() : m_context(new QObject) {}
    ~FakeMicrophone() override { delete m_context; }

    MicAccess check() override
    {
        sync();
        return m_state;
    }
    void request(int rung, Done done) override
    {
        sync();
        const QString mode = m_spec.startsWith(u"prompt:") ? m_spec.mid(7) : QString();
        bool answered = false;
        MicAccess becomes = m_state;
        if (m_state == MicAccess::PromptRequired) {
            if (mode == u"hang")
                return; // never answered
            if ((mode == u"allow" && rung == 1) || (mode == u"allow2" && rung == 2)) {
                answered = true;
                becomes = MicAccess::Allowed;
            } else if (mode == u"deny" && rung == 1) {
                answered = true;
                becomes = MicAccess::BlockedForApp;
            }
        }
        const quint64 epoch = m_epoch;
        QTimer::singleShot(answered ? 30 : 0, m_context, [this, done = std::move(done), epoch, answered, becomes] {
            if (answered && epoch == m_epoch && becomes != m_state) {
                m_state = becomes;
                if (changed)
                    changed();
            }
            done(answered);
        });
    }
    void openSettings() override {}
    int pollIntervalMs() const override { return 200; }
    int watchIntervalMs() const override { return 100; }
    int watchLimitMs() const override { return 1500; }

private:
    void sync()
    {
        const QString spec = qEnvironmentVariable("REELBRIEF_FAKE_MICROPHONE");
        if (!m_synced || spec != m_spec) {
            m_synced = true;
            m_spec = spec;
            ++m_epoch;
            m_flipped = false;
            m_flipMs = -1;
            if (spec.startsWith(u"flip:")) {
                const QStringList parts = spec.split(u':');
                m_flipMs = parts.value(1).toInt();
                m_flipTarget = fakeState(parts.value(2));
                m_state = MicAccess::Allowed;
                m_clock.start();
                const quint64 epoch = m_epoch;
                QTimer::singleShot(int(m_flipMs), m_context, [this, epoch] {
                    if (epoch != m_epoch)
                        return;
                    flipNow();
                    if (changed)
                        changed();
                });
            } else {
                m_state = fakeState(spec.section(u':', 0, 0));
            }
        }
        if (m_flipMs >= 0 && !m_flipped && m_clock.elapsed() >= m_flipMs)
            flipNow();
    }
    void flipNow()
    {
        m_flipped = true;
        m_state = m_flipTarget;
    }

    QObject *m_context;
    QString m_spec;
    MicAccess m_state = MicAccess::Allowed;
    MicAccess m_flipTarget = MicAccess::Allowed;
    QElapsedTimer m_clock;
    qint64 m_flipMs = -1;
    quint64 m_epoch = 0;
    bool m_synced = false;
    bool m_flipped = false;
};

#ifdef Q_OS_WIN
namespace ACA = ABI::Windows::Security::Authorization::AppCapabilityAccess;
namespace WF = ABI::Windows::Foundation;
namespace WMC = ABI::Windows::Media::Capture;
namespace WDE = ABI::Windows::Devices::Enumeration;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;

QString appCapabilityName(ACA::AppCapabilityAccessStatus status)
{
    switch (status) {
    case ACA::AppCapabilityAccessStatus_Allowed:
        return u"Allowed"_s;
    case ACA::AppCapabilityAccessStatus_UserPromptRequired:
        return u"UserPromptRequired"_s;
    case ACA::AppCapabilityAccessStatus_DeniedByUser:
        return u"DeniedByUser"_s;
    case ACA::AppCapabilityAccessStatus_DeniedBySystem:
        return u"DeniedBySystem"_s;
    case ACA::AppCapabilityAccessStatus_NotDeclaredByApp:
        return u"NotDeclaredByApp"_s;
    }
    return u"unknown %1"_s.arg(int(status));
}

// Windows' own check of what this app may do with the microphone: one long-lived AppCapability, asked fresh every
// time (its answer follows the Settings switches within a moment) and told by Windows when it changes.
class WinMicrophone final : public MicrophoneSystem {
public:
    WinMicrophone() : m_context(new QObject)
    {
        ComPtr<ACA::IAppCapabilityStatics> statics;
        const HRESULT hr = RoGetActivationFactory(
            HStringReference(RuntimeClass_Windows_Security_Authorization_AppCapabilityAccess_AppCapability).Get(),
            __uuidof(ACA::IAppCapabilityStatics), reinterpret_cast<void **>(statics.GetAddressOf()));
        if (SUCCEEDED(hr) && SUCCEEDED(statics->Create(HStringReference(L"microphone").Get(), m_capability.GetAddressOf())))
            subscribe();
    }
    ~WinMicrophone() override
    {
        if (m_capability && m_token.value != 0)
            m_capability->remove_AccessChanged(m_token);
        closeCapture();
        m_pending.Reset();
        delete m_context; // posted answers that have not run yet go with it
    }

    MicAccess check() override
    {
        const bool hasInput = !QMediaDevices::audioInputs().isEmpty();
        if (m_capability) {
            ACA::AppCapabilityAccessStatus status = ACA::AppCapabilityAccessStatus_NotDeclaredByApp;
            if (SUCCEEDED(m_capability->CheckAccess(&status))) {
                switch (status) {
                case ACA::AppCapabilityAccessStatus_Allowed:
                    return hasInput ? MicAccess::Allowed : MicAccess::NoDevice;
                case ACA::AppCapabilityAccessStatus_UserPromptRequired:
                    return hasInput ? MicAccess::PromptRequired : MicAccess::NoDevice;
                case ACA::AppCapabilityAccessStatus_DeniedByUser:
                    return MicAccess::BlockedForApp;
                case ACA::AppCapabilityAccessStatus_DeniedBySystem:
                    return MicAccess::BlockedForAll;
                case ACA::AppCapabilityAccessStatus_NotDeclaredByApp:
                    break;
                }
            }
        }
        // Windows could not be asked: the consent store says what it can.
        return microphoneAccessFrom(readMicrophoneConsent(), hasInput);
    }

    void request(int rung, Done done) override
    {
        auto timer = std::make_shared<QElapsedTimer>();
        timer->start();
        auto callback = std::make_shared<Done>(std::move(done));
        // Windows answers on a thread of its own: the answer goes to the Qt thread.
        const auto finished = [ctx = QPointer<QObject>(m_context), timer, callback] {
            if (QObject *context = ctx.data())
                QMetaObject::invokeMethod(context, [timer, callback] { (*callback)(timer->elapsed() >= kPersonMs); },
                                          Qt::QueuedConnection);
        };
        const auto failed = [this, callback] {
            QTimer::singleShot(0, m_context, [callback] { (*callback)(false); });
        };
        m_pending.Reset();
        if (rung == 1) {
            ComPtr<WF::IAsyncOperation<ACA::AppCapabilityAccessStatus>> operation;
            const HRESULT hr = m_capability ? m_capability->RequestAccessAsync(operation.GetAddressOf()) : E_FAIL;
            qCDebug(lcMic) << "rung 1: RequestAccessAsync returned" << hresultText(hr);
            if (FAILED(hr))
                return failed();
            // No completion delegate: Windows has no marshaling for this operation's handler type (put_Completed
            // answers REGDB_E_IIDNOTFOUND), so the operation is asked now and then whether it is done.
            ComPtr<WF::IAsyncInfo> info;
            if (FAILED(operation.As(&info)))
                return failed();
            m_pending = operation;
            auto *poll = new QTimer(m_context);
            poll->setInterval(50);
            QObject::connect(poll, &QTimer::timeout, poll, [this, poll, operation, info, timer, callback] {
                WF::AsyncStatus status = WF::AsyncStatus::Started;
                const HRESULT got = info->get_Status(&status);
                if (SUCCEEDED(got) && status == WF::AsyncStatus::Started && timer->elapsed() < kPollLimitMs)
                    return;
                poll->stop();
                poll->deleteLater();
                ACA::AppCapabilityAccessStatus result = ACA::AppCapabilityAccessStatus_NotDeclaredByApp;
                HRESULT error = S_OK;
                info->get_ErrorCode(&error);
                const HRESULT results = status == WF::AsyncStatus::Completed ? operation->GetResults(&result) : error;
                qCDebug(lcMic) << "rung 1: done after" << timer->elapsed() << "ms, async status" << int(status) << "results"
                               << hresultText(results) << (SUCCEEDED(results) ? appCapabilityName(result) : QString());
                m_pending.Reset();
                (*callback)(timer->elapsed() >= kPersonMs);
            });
            poll->start();
            return;
        }
        // Rung 2: opening the microphone through Media Capture is documented to bring up the consent prompt.
        ComPtr<IInspectable> settingsObject;
        ComPtr<IInspectable> captureObject;
        ComPtr<WMC::IMediaCaptureInitializationSettings> settings;
        ComPtr<WMC::IMediaCapture> capture;
        ComPtr<WF::IAsyncAction> action;
        HRESULT step = RoActivateInstance(HStringReference(RuntimeClass_Windows_Media_Capture_MediaCaptureInitializationSettings).Get(),
                                          settingsObject.GetAddressOf());
        if (SUCCEEDED(step))
            step = settingsObject.As(&settings);
        if (SUCCEEDED(step))
            step = settings->put_StreamingCaptureMode(WMC::StreamingCaptureMode_Audio);
        if (SUCCEEDED(step))
            step = RoActivateInstance(HStringReference(RuntimeClass_Windows_Media_Capture_MediaCapture).Get(), captureObject.GetAddressOf());
        if (SUCCEEDED(step))
            step = captureObject.As(&capture);
        if (SUCCEEDED(step))
            step = capture->InitializeWithSettingsAsync(settings.Get(), action.GetAddressOf());
        qCDebug(lcMic) << "rung 2: MediaCapture InitializeWithSettingsAsync ->" << hresultText(step);
        if (FAILED(step))
            return failed();
        m_capture = capture;
        m_pending = action;
        // The capture is closed when the answer is in (on the Qt thread), whatever it was.
        const Done inner = *callback;
        *callback = [this, inner](bool answered) {
            closeCapture();
            inner(answered);
        };
        auto handler = Callback<WF::IAsyncActionCompletedHandler>([finished, timer](WF::IAsyncAction *a, WF::AsyncStatus status) -> HRESULT {
            const HRESULT got = a ? a->GetResults() : E_POINTER;
            qCDebug(lcMic) << "rung 2: done after" << timer->elapsed() << "ms, async status" << int(status) << "results" << hresultText(got);
            finished();
            return S_OK;
        });
        if (FAILED(action->put_Completed(handler.Get())))
            return failed();
    }
    void openSettings() override { setupcheck::openMicrophoneSettings(); }
    int pollIntervalMs() const override { return 2000; }
    int watchIntervalMs() const override { return 1000; }
    int watchLimitMs() const override { return 120000; }

private:
    void subscribe()
    {
        auto handler = Callback<WF::ITypedEventHandler<ACA::AppCapability *, ACA::AppCapabilityAccessChangedEventArgs *>>(
            [this, ctx = QPointer<QObject>(m_context)](ACA::IAppCapability *, ACA::IAppCapabilityAccessChangedEventArgs *) -> HRESULT {
                if (QObject *context = ctx.data()) {
                    QMetaObject::invokeMethod(context, [this] {
                        if (changed)
                            changed();
                    }, Qt::QueuedConnection);
                }
                return S_OK;
            });
        if (FAILED(m_capability->add_AccessChanged(handler.Get(), &m_token)))
            m_token.value = 0;
    }
    void closeCapture()
    {
        ComPtr<WF::IClosable> closable;
        if (m_capture && SUCCEEDED(m_capture.As(&closable)))
            closable->Close();
        m_capture.Reset();
    }

    QObject *m_context;
    ComPtr<ACA::IAppCapability> m_capability;
    EventRegistrationToken m_token = {};
    ComPtr<WMC::IMediaCapture> m_capture;
    ComPtr<IInspectable> m_pending; // the request in flight (WRL keeps it alive through its handler, this makes it certain)
};

// ---- --mic-probe ---------------------------------------------------------------------------------------------------

QString probeAppCapability()
{
    ComPtr<ACA::IAppCapabilityStatics> statics;
    ComPtr<ACA::IAppCapability> capability;
    HRESULT hr = RoGetActivationFactory(
        HStringReference(RuntimeClass_Windows_Security_Authorization_AppCapabilityAccess_AppCapability).Get(),
        __uuidof(ACA::IAppCapabilityStatics), reinterpret_cast<void **>(statics.GetAddressOf()));
    if (SUCCEEDED(hr))
        hr = statics->Create(HStringReference(L"microphone").Get(), capability.GetAddressOf());
    ACA::AppCapabilityAccessStatus status = ACA::AppCapabilityAccessStatus_NotDeclaredByApp;
    if (SUCCEEDED(hr))
        hr = capability->CheckAccess(&status);
    return SUCCEEDED(hr) ? appCapabilityName(status) : u"error "_s + hresultText(hr);
}

QString probeDeviceAccess()
{
    ComPtr<WDE::IDeviceAccessInformationStatics> statics;
    ComPtr<WDE::IDeviceAccessInformation> information;
    HRESULT hr = RoGetActivationFactory(HStringReference(RuntimeClass_Windows_Devices_Enumeration_DeviceAccessInformation).Get(),
                                        __uuidof(WDE::IDeviceAccessInformationStatics),
                                        reinterpret_cast<void **>(statics.GetAddressOf()));
    if (SUCCEEDED(hr))
        hr = statics->CreateFromDeviceClass(WDE::DeviceClass_AudioCapture, information.GetAddressOf());
    WDE::DeviceAccessStatus status = WDE::DeviceAccessStatus_Unspecified;
    if (SUCCEEDED(hr))
        hr = information->get_CurrentStatus(&status);
    if (FAILED(hr))
        return u"error "_s + hresultText(hr);
    switch (status) {
    case WDE::DeviceAccessStatus_Allowed:
        return u"Allowed"_s;
    case WDE::DeviceAccessStatus_DeniedByUser:
        return u"DeniedByUser"_s;
    case WDE::DeviceAccessStatus_DeniedBySystem:
        return u"DeniedBySystem"_s;
    case WDE::DeviceAccessStatus_Unspecified:
        break;
    }
    return u"Unspecified"_s;
}

// What opening the default microphone for capture returns: the first step that fails, or "ok".
QJsonObject probeWasapi()
{
    ComPtr<IMMDeviceEnumerator> enumerator;
    ComPtr<IMMDevice> device;
    ComPtr<IAudioClient> client;
    WAVEFORMATEX *format = nullptr;
    QString step = u"ok"_s;
    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(enumerator.GetAddressOf()));
    if (FAILED(hr)) {
        step = u"CoCreateInstance"_s;
    } else if (FAILED(hr = enumerator->GetDefaultAudioEndpoint(eCapture, eConsole, device.GetAddressOf()))) {
        step = u"GetDefaultAudioEndpoint"_s;
    } else if (FAILED(hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                            reinterpret_cast<void **>(client.GetAddressOf())))) {
        step = u"Activate"_s;
    } else if (FAILED(hr = client->GetMixFormat(&format))) {
        step = u"GetMixFormat"_s;
    } else if (FAILED(hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, 0, 10000000, 0, format, nullptr))) {
        step = u"Initialize"_s;
    }
    if (format)
        CoTaskMemFree(format);
    return {{u"step"_s, step}, {u"hresult"_s, hresultText(hr)}};
}
#endif

} // namespace

QByteArray microphoneProbeJson()
{
    QJsonObject out;
#ifdef Q_OS_WIN
    const HRESULT init = RoInitialize(RO_INIT_MULTITHREADED); // S_FALSE / RPC_E_CHANGED_MODE: already initialized, fine
    const MicrophoneConsent consent = readMicrophoneConsent();
    const QString family = packageFamilyName();
    out[u"supported"_s] = true;
    out[u"packaged"_s] = !family.isEmpty();
    out[u"packageFamilyName"_s] = family;
    out[u"appCapability"_s] = probeAppCapability();
    out[u"deviceAccessInformation"_s] = probeDeviceAccess();
    out[u"consentStore"_s] = QJsonObject{{u"policy"_s, consent.policy},
                                         {u"global"_s, consent.global},
                                         {u"app"_s, consent.app},
                                         {u"desktopApps"_s, consent.desktopApps}};
    out[u"wasapi"_s] = probeWasapi();
    if (SUCCEEDED(init))
        RoUninitialize();
#else
    out[u"supported"_s] = false;
#endif
    return QJsonDocument(out).toJson(QJsonDocument::Compact);
}

} // namespace setupcheck

// ---- MicrophoneGate ------------------------------------------------------------------------------------------------

namespace {
constexpr int kAskGiveUpMs = 3 * 60 * 1000; // a question nobody answers (no prompt was drawn): stop waiting
} // namespace

MicrophoneGate::MicrophoneGate(QObject *parent) : QObject(parent), m_watchTimer(new QTimer(this)), m_askTimer(new QTimer(this))
{
    connect(m_watchTimer, &QTimer::timeout, this, [this] {
        check();
        if (m_access != m_watchFrom || m_watchClock.elapsed() >= system()->watchLimitMs())
            stopWatch();
    });
    m_askTimer->setSingleShot(true);
    m_askTimer->setInterval(kAskGiveUpMs);
    connect(m_askTimer, &QTimer::timeout, this, &MicrophoneGate::cancel);
    // Windows' objects go before the application's COM does.
    if (QCoreApplication *app = QCoreApplication::instance()) {
        connect(app, &QCoreApplication::aboutToQuit, this, [this] {
            m_down = true;
            m_asking = false;
            stopWatch();
            m_askTimer->stop();
            m_real.reset();
        });
    }
}

MicrophoneGate::~MicrophoneGate() = default;

MicrophoneGate *MicrophoneGate::instance()
{
    static QPointer<MicrophoneGate> gate;
    if (!gate)
        gate = new MicrophoneGate(QCoreApplication::instance());
    return gate;
}

bool MicrophoneGate::applies() const
{
    if (qEnvironmentVariableIsSet("REELBRIEF_FAKE_RECORDER"))
        return true;
#ifdef Q_OS_WIN
    return true;
#else
    return false;
#endif
}

setupcheck::MicrophoneSystem *MicrophoneGate::system()
{
    static setupcheck::PlainMicrophone plain; // after the application is closing: nothing of Windows is created again
    if (qEnvironmentVariableIsSet("REELBRIEF_FAKE_RECORDER")) {
        if (!m_fake) {
            m_fake = std::make_unique<setupcheck::FakeMicrophone>();
            m_fake->changed = [this] { onSystemChanged(); };
        }
        return m_fake.get();
    }
    if (m_down)
        return &plain;
    if (!m_real) {
#ifdef Q_OS_WIN
        m_real = std::make_unique<setupcheck::WinMicrophone>();
#else
        m_real = std::make_unique<setupcheck::PlainMicrophone>();
#endif
        m_real->changed = [this] { onSystemChanged(); };
    }
    return m_real.get();
}

setupcheck::MicAccess MicrophoneGate::check()
{
    const setupcheck::MicAccess now = system()->check();
    if (!m_known) {
        m_known = true;
        m_access = now;
    } else if (now != m_access) {
        const setupcheck::MicAccess before = m_access;
        m_access = now;
        qCDebug(lcMic) << "access" << int(before) << "->" << int(now);
        emit accessChanged(now, before);
    }
    return now;
}

int MicrophoneGate::pollIntervalMs()
{
    return system()->pollIntervalMs();
}

void MicrophoneGate::onSystemChanged()
{
    ++m_notifications;
    qCDebug(lcMic) << "Windows says the setting changed";
    check();
}

void MicrophoneGate::request()
{
    if (m_asking)
        return;
    const setupcheck::MicAccess now = check();
    switch (now) {
    case setupcheck::MicAccess::PromptRequired:
        runLadder();
        return;
    case setupcheck::MicAccess::BlockedForApp:
    case setupcheck::MicAccess::BlockedForAll:
        openSettingsAndWatch();
        break;
    case setupcheck::MicAccess::Allowed:
    case setupcheck::MicAccess::NoDevice:
        break;
    }
    emit requestFinished(now);
}

// 1. the app capability's own request; 2. when that did nothing (it came back too soon for a person to have answered),
// the Media Capture prompt; 3. when that did nothing either, Windows Settings and a watch. A request a person answered
// is the end of it, whatever the answer was.
void MicrophoneGate::runLadder()
{
    setAsking(true);
    m_askTimer->start();
    const quint64 generation = m_generation;
    ++m_requests[0];
    system()->request(1, [this, generation](bool answered) {
        if (generation == m_generation && m_asking)
            afterRung(1, answered);
    });
}

void MicrophoneGate::afterRung(int rung, bool answered)
{
    const setupcheck::MicAccess now = check();
    if (now == setupcheck::MicAccess::Allowed || now == setupcheck::MicAccess::NoDevice || answered)
        return finishLadder(now);
    if (now == setupcheck::MicAccess::PromptRequired && rung == 1) {
        const quint64 generation = m_generation;
        ++m_requests[1];
        system()->request(2, [this, generation](bool answered2) {
            if (generation == m_generation && m_asking)
                afterRung(2, answered2);
        });
        return;
    }
    openSettingsAndWatch();
    finishLadder(check());
}

void MicrophoneGate::finishLadder(setupcheck::MicAccess access)
{
    m_askTimer->stop();
    setAsking(false);
    emit requestFinished(access);
}

void MicrophoneGate::setAsking(bool asking)
{
    if (asking == m_asking)
        return;
    m_asking = asking;
    emit askingChanged();
}

void MicrophoneGate::openSettingsAndWatch()
{
    ++m_settingsOpened;
    qCDebug(lcMic) << "opening Windows Settings and watching";
    system()->openSettings();
    startWatch();
}

void MicrophoneGate::startWatch()
{
    m_watchFrom = check();
    m_watching = true;
    m_watchClock.restart();
    m_watchTimer->start(system()->watchIntervalMs());
}

void MicrophoneGate::stopWatch()
{
    m_watchTimer->stop();
    m_watching = false;
}

void MicrophoneGate::cancel()
{
    ++m_generation;
    m_askTimer->stop();
    if (m_asking) {
        setAsking(false);
        emit requestFinished(m_access);
    }
}

void MicrophoneGate::reset()
{
    ++m_generation;
    m_askTimer->stop();
    stopWatch();
    m_asking = false;
    m_known = false;
    m_access = setupcheck::MicAccess::PromptRequired;
    m_requests[0] = m_requests[1] = 0;
    m_settingsOpened = 0;
    m_notifications = 0;
    m_fake.reset();
}

SetupCheck::SetupCheck(QObject *parent) : QObject(parent)
{
    m_timeout = new QTimer(this);
    m_timeout->setSingleShot(true);
    m_timeout->setInterval(setupcheck::kCheckTimeoutMs);
    connect(m_timeout, &QTimer::timeout, this, [this] {
        if (m_process) {
            QProcess *process = m_process;
            m_process = nullptr;
            process->disconnect(this);
            process->kill();
            process->waitForFinished(2000);
            process->deleteLater();
            finishCheck({}, tr("Checking took too long. Try again."));
        }
    });
}

SetupCheck *SetupCheck::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    return new SetupCheck(qmlEngine);
}

SetupCheck::~SetupCheck()
{
    dropProcess();
}

void SetupCheck::dropProcess()
{
    if (!m_process)
        return;
    m_process->disconnect(this);
    m_process->kill();
    m_process->waitForFinished(2000);
    delete m_process;
    m_process = nullptr;
}

QVariantList SetupCheck::items() const
{
    QVariantList list;
    if (m_report) {
        for (const setupcheck::Item &item : m_report->items)
            list.append(setupcheck::toVariant(item));
    }
    return list;
}

QVariantList SetupCheck::problems() const
{
    QVariantList list;
    if (m_report) {
        for (const setupcheck::Item &item : m_report->items) {
            if (item.required && !item.found)
                list.append(setupcheck::toVariant(item));
        }
    }
    return list;
}

QVariantList SetupCheck::phoneItems() const
{
    QVariantList list;
    if (m_report) {
        for (const setupcheck::Item &item : m_report->items) {
            if (item.name == "adb"_L1 || item.name == "scrcpy"_L1)
                list.append(setupcheck::toVariant(item));
        }
    }
    return list;
}

bool SetupCheck::voiceModelReady() const
{
    if (!m_report)
        return false;
    for (const setupcheck::Item &item : m_report->items) {
        if (item.name == "voiceModel"_L1)
            return item.found;
    }
    return false;
}

bool SetupCheck::voiceModelEnglishOnly() const
{
    if (m_report) {
        for (const setupcheck::Item &item : m_report->items) {
            if (item.name == "voiceModel"_L1)
                return item.found && item.path.endsWith(".en.bin"_L1, Qt::CaseInsensitive);
        }
    }
    return false;
}

QString SetupCheck::voiceModelHint() const
{
    if (m_report) {
        for (const setupcheck::Item &item : m_report->items) {
            if (item.name == "voiceModel"_L1)
                return item.hint;
        }
    }
    return {};
}

bool SetupCheck::microphoneSettingsAvailable() const
{
#ifdef Q_OS_WIN
    return true;
#else
    return false;
#endif
}

void SetupCheck::updateMicrophone()
{
    if (!m_devices) {
        m_devices = new QMediaDevices(this);
        connect(m_devices, &QMediaDevices::audioInputsChanged, this, &SetupCheck::updateMicrophone);
        // Windows said the setting changed, or a request is waiting for an answer.
        MicrophoneGate *gate = MicrophoneGate::instance();
        connect(gate, &MicrophoneGate::accessChanged, this, &SetupCheck::updateMicrophone);
        connect(gate, &MicrophoneGate::askingChanged, this, &SetupCheck::microphoneChanged);
    }
    const bool present = !QMediaDevices::audioInputs().isEmpty();
    const QString name = present ? QMediaDevices::defaultAudioInput().description() : QString();
    const setupcheck::MicAccess access = setupcheck::microphoneAccess();
    if (m_microphoneChecked && present == m_microphonePresent && name == m_microphoneName && access == m_microphoneAccess)
        return;
    m_microphoneChecked = true;
    m_microphonePresent = present;
    m_microphoneName = name;
    m_microphoneAccess = access;
    emit microphoneChanged();
}

void SetupCheck::refreshMicrophone()
{
    updateMicrophone();
}

void SetupCheck::downloadVoice()
{
    if (!canDownloadVoice() || m_checking || m_download)
        return;
    m_download = new VoiceDownload(*m_report->download, this);
    m_downloadPercent = 0;
    m_downloadError.clear();
    connect(m_download, &VoiceDownload::progress, this, [this](int percent) {
        m_downloadPercent = percent;
        emit downloadChanged();
    });
    connect(m_download, &VoiceDownload::finished, this, [this](const QString &error) {
        m_download->deleteLater();
        m_download = nullptr;
        m_downloadPercent = -1;
        m_downloadError = error;
        emit downloadChanged();
        if (error.isEmpty())
            refresh();
    });
    emit downloadChanged();
    m_download->start();
}

void SetupCheck::cancelDownload()
{
    if (m_download)
        m_download->cancel();
}

bool SetupCheck::canDownloadAndroidTools() const
{
#ifdef Q_OS_WIN
    return true;
#else
    return false;
#endif
}

int SetupCheck::androidDownloadApproxMB() const
{
    return androidtools::pinnedArchive().approxMB;
}

void SetupCheck::downloadAndroidTools()
{
    if (!canDownloadAndroidTools() || m_androidDownload)
        return;
    m_androidDownload = new AndroidToolsDownload(androidtools::pinnedArchive(), androidToolsDir(), this);
    m_androidDownloadPercent = 0;
    m_androidDownloadError.clear();
    connect(m_androidDownload, &AndroidToolsDownload::progress, this, [this](int percent) {
        m_androidDownloadPercent = percent;
        emit androidDownloadChanged();
    });
    connect(m_androidDownload, &AndroidToolsDownload::finished, this, [this](const QString &error) {
        m_androidDownload->deleteLater();
        m_androidDownload = nullptr;
        m_androidDownloadPercent = -1;
        m_androidDownloadError = error;
        emit androidDownloadChanged();
        if (error.isEmpty()) {
            emit androidToolsInstalled();
            refresh();
        }
    });
    emit androidDownloadChanged();
    m_androidDownload->start();
}

void SetupCheck::cancelAndroidDownload()
{
    if (m_androidDownload)
        m_androidDownload->cancel();
}

void SetupCheck::refresh()
{
    updateMicrophone();
    if (m_process || m_download)
        return;
    const QString cli = brief::findCli(QCoreApplication::applicationDirPath());
    m_cliFound = !cli.isEmpty();
    if (!m_cliFound) {
        m_report.reset();
        m_checking = false;
        m_error = tr("ReelBrief's engine (reelbrief-cli) was not found next to the app. Reinstall ReelBrief.");
        emit changed();
        return;
    }
    m_checking = true;
    m_error.clear();
    emit changed();

    m_process = new QProcess(this);
#ifdef Q_OS_WIN
    m_process->setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *args) {
        args->flags |= CREATE_NO_WINDOW;
    });
#endif
    m_process->setProgram(cli);
    m_process->setArguments({u"doctor"_s, u"--json"_s});
    connect(m_process, &QProcess::finished, this, [this](int, QProcess::ExitStatus status) {
        QProcess *process = m_process;
        m_process = nullptr;
        m_timeout->stop();
        const QByteArray output = process->readAllStandardOutput();
        process->deleteLater();
        finishCheck(output, status == QProcess::NormalExit ? QString() : tr("The check stopped unexpectedly. Try again."));
    });
    connect(m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        QProcess *process = m_process;
        m_process = nullptr;
        m_timeout->stop();
        process->deleteLater();
        finishCheck({}, tr("The check could not be started. Try again."));
    });
    m_timeout->start();
    m_process->start();
}

void SetupCheck::finishCheck(const QByteArray &output, const QString &failure)
{
    m_checking = false;
    m_error = failure;
    if (failure.isEmpty()) {
        m_report = setupcheck::parseDoctor(output);
        if (!m_report)
            m_error = tr("The check gave an answer ReelBrief does not understand. Update ReelBrief and try again.");
    } else {
        m_report.reset();
    }
    emit changed();
}

void SetupCheck::openMicrophoneSettings()
{
    MicrophoneGate::instance()->openSettingsAndWatch(); // and the page follows when the switch is turned on
}

void SetupCheck::requestMicrophone()
{
    MicrophoneGate *gate = MicrophoneGate::instance();
    if (gate->applies())
        gate->request();
    else
        openMicrophoneSettings();
}

QString SetupCheck::pathOf(const QUrl &url) const
{
    return url.isLocalFile() ? QDir::cleanPath(url.toLocalFile()) : url.toString();
}

QUrl SetupCheck::urlOf(const QString &path) const
{
    return QUrl::fromLocalFile(path);
}

QString SetupCheck::displayPath(const QString &path) const
{
#ifdef Q_OS_WIN
    return QDir::toNativeSeparators(QDir::cleanPath(path));
#else
    const QString home = QDir::homePath();
    const QString clean = QDir::cleanPath(path);
    if (clean == home)
        return u"~"_s;
    if (clean.startsWith(home + u'/'))
        return u"~"_s + clean.mid(home.size());
    return clean;
#endif
}
