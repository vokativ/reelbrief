#include "setupcheck.h"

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
#include <QQmlEngine>
#include <QTimer>

using namespace Qt::StringLiterals;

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
    return report;
}

} // namespace setupcheck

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
    }
    const QList<QAudioDevice> inputs = QMediaDevices::audioInputs();
    const bool present = !inputs.isEmpty();
    const QString name = present ? QMediaDevices::defaultAudioInput().description() : QString();
    if (m_microphoneChecked && present == m_microphonePresent && name == m_microphoneName)
        return;
    m_microphoneChecked = true;
    m_microphonePresent = present;
    m_microphoneName = name;
    emit microphoneChanged();
}

void SetupCheck::refresh()
{
    updateMicrophone();
    if (m_process)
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
#ifdef Q_OS_WIN
    QDesktopServices::openUrl(QUrl(u"ms-settings:privacy-microphone"_s));
#endif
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
