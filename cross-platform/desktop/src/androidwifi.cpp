#include "androidwifi.h"

#include <QAbstractSocket>
#include <QHostAddress>
#include <QProcessEnvironment>
#include <QRegularExpression>

#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

using namespace Qt::StringLiterals;

namespace {
constexpr int kMaxOutputBytes = 8192;
constexpr int kMdnsTimeoutMs = 5000;
constexpr int kPairConnectTimeoutMs = 20000;
constexpr int kDisconnectTimeoutMs = 10000;

void appendCapped(QByteArray &buffer, const QByteArray &more)
{
    buffer += more;
    if (buffer.size() > kMaxOutputBytes)
        buffer.remove(0, buffer.size() - kMaxOutputBytes);
}

QString stripTrailingDot(const QString &s)
{
    return s.endsWith(u'.') ? s.chopped(1) : s;
}

QString actionName(int action)
{
    switch (action) {
    case 1: return u"pair"_s;
    case 2: return u"connect"_s;
    case 3: return u"disconnect"_s;
    default: return {};
    }
}
} // namespace

EndpointValidation validateAndroidEndpoint(const QString &input)
{
    const QString trimmed = input.trimmed();
    const QString hint = u"Enter the IP address and port shown on your phone, such as 192.168.1.25:37123."_s;
    if (trimmed.isEmpty() || trimmed.startsWith(u'-') || trimmed.contains(u"://"_s))
        return {false, {}, hint};
    for (const QChar ch : trimmed) {
        const ushort code = ch.unicode();
        if (code <= 0x20 || code == 0x7f)
            return {false, {}, hint};
    }

    QString host;
    QString portStr;
    QString normalized;
    if (trimmed.startsWith(u'[')) {
        const qsizetype close = trimmed.indexOf(u']');
        if (close <= 1 || close + 1 >= trimmed.size() || trimmed.at(close + 1) != u':')
            return {false, {}, hint};
        host = trimmed.mid(1, close - 1);
        portStr = trimmed.mid(close + 2);
        QHostAddress addr;
        if (!addr.setAddress(host) || addr.protocol() != QAbstractSocket::IPv6Protocol)
            return {false, {}, hint};
        normalized = u"[%1]:%2"_s.arg(host, portStr);
    } else {
        const qsizetype colon = trimmed.lastIndexOf(u':');
        if (colon <= 0 || trimmed.indexOf(u':') != colon)
            return {false, {}, hint};
        host = trimmed.left(colon);
        portStr = trimmed.mid(colon + 1);
        static const QRegularExpression kIpv4Pattern(u"^\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}$"_s);
        if (!kIpv4Pattern.match(host).hasMatch())
            return {false, {}, hint};
        QHostAddress addr;
        if (!addr.setAddress(host) || addr.protocol() != QAbstractSocket::IPv4Protocol)
            return {false, {}, hint};
        normalized = u"%1:%2"_s.arg(host, portStr);
    }

    static const QRegularExpression kPortPattern(u"^\\d{1,5}$"_s);
    if (!kPortPattern.match(portStr).hasMatch())
        return {false, {}, hint};
    bool ok = false;
    const int port = portStr.toInt(&ok);
    if (!ok || port < 1 || port > 65535)
        return {false, {}, hint};

    return {true, normalized, {}};
}

PairingCodeValidation validatePairingCode(const QString &input)
{
    const QString trimmed = input.trimmed();
    static const QRegularExpression kSixDigits(u"^[0-9]{6}$"_s);
    if (!kSixDigits.match(trimmed).hasMatch())
        return {false, {}, u"Enter the 6-digit pairing code shown on your phone."_s};
    return {true, trimmed, {}};
}

QList<AndroidMdnsService> parseMdnsServices(const QByteArray &output)
{
    static const QRegularExpression kServicePattern(
        u"\\s+(_adb-tls-pairing\\._tcp\\.?|_adb-tls-connect\\._tcp\\.?)\\s+([^\\s]+)"_s);
    QList<AndroidMdnsService> result;
    for (const QString &raw : QString::fromUtf8(output).split(u'\n')) {
        const QString line = raw.trimmed();
        if (line.isEmpty() || line.startsWith(u'*') || line.startsWith(u"List of discovered"))
            continue;
        const QRegularExpressionMatch match = kServicePattern.match(line);
        if (!match.hasMatch())
            continue;
        const QString instance = line.left(match.capturedStart(0)).trimmed();
        if (instance.isEmpty())
            continue;
        const QString serviceType = stripTrailingDot(match.captured(1));
        const EndpointValidation endpoint = validateAndroidEndpoint(match.captured(2));
        if (!endpoint.ok)
            continue;
        result.append({instance, serviceType, endpoint.normalized});
    }
    return result;
}

AdbActionClassification classifyPairResult(int exitCode, QProcess::ExitStatus status, bool timedOut,
                                           const QByteArray &rawOutput)
{
    if (timedOut)
        return {false, u"Pairing timed out. Reopen \"Pair device with pairing code\" on your phone and try again."_s, false, false};

    const QString lower = QString::fromUtf8(rawOutput).toLower();
    const bool explicitFailure =
        lower.contains(u"failed") || lower.contains(u"error:") || lower.contains(u"wrong")
        || lower.contains(u"rejected") || lower.contains(u"cannot") || lower.contains(u"unable")
        || lower.contains(u"invalid") || lower.contains(u"protocol fault") || lower.contains(u"refused")
        || lower.contains(u"no route") || lower.contains(u"unreachable");

    if (lower.contains(u"wrong") || lower.contains(u"rejected") || lower.contains(u"invalid"))
        return {false, u"Pairing was rejected. Check the 6-digit code and reopen the pairing dialog if it expired."_s, false, false};
    if (lower.contains(u"refused") || lower.contains(u"no route") || lower.contains(u"unreachable"))
        return {false, u"Couldn't reach the phone at that pairing address. Check that both devices are on the same Wi-Fi network."_s, false, false};
    if (explicitFailure || status != QProcess::NormalExit || exitCode != 0)
        return {false, u"Pairing didn't succeed. Keep the pairing dialog open on your phone, check the address and code, and try again."_s, false, false};
    if (lower.contains(u"successfully paired"))
        return {true, u"Paired. Looking for your phone\u2026"_s, false, false};
    return {false, u"Pairing didn't confirm success. Check your phone and try again."_s, false, false};
}

AdbActionClassification classifyConnectResult(int exitCode, QProcess::ExitStatus status, bool timedOut,
                                              const QByteArray &rawOutput)
{
    if (timedOut)
        return {false, u"Connection timed out. Check the address and port on the main Wireless debugging page."_s, false, false};

    const QString lower = QString::fromUtf8(rawOutput).toLower();
    if (lower.contains(u"already connected to"))
        return {true, u"Already connected to this phone."_s, true, false};

    const bool explicitFailure =
        lower.contains(u"failed") || lower.contains(u"cannot connect") || lower.contains(u"unable to connect")
        || lower.contains(u"refused") || lower.contains(u"no route") || lower.contains(u"error:")
        || lower.contains(u"bad port") || lower.contains(u"unreachable");
    if (lower.contains(u"unauthorized") || lower.contains(u"not paired"))
        return {false, u"This computer isn't paired with that phone yet. Pair it under Wi-Fi first."_s, false, true};
    if (lower.contains(u"refused") || lower.contains(u"no route") || lower.contains(u"unreachable"))
        return {false, u"Couldn't reach the phone at that address. Check that both devices are on the same trusted Wi-Fi network."_s, false, false};
    if (explicitFailure || status != QProcess::NormalExit || exitCode != 0)
        return {false, u"Couldn't connect to the phone. Check the IP address and port on the main Wireless debugging page."_s, false, false};
    if (lower.contains(u"connected to"))
        return {true, u"Connected. Refreshing device list\u2026"_s, false, false};
    return {false, u"Connection didn't confirm success. Check the address and try again."_s, false, false};
}

AdbActionClassification classifyDisconnectResult(int exitCode, QProcess::ExitStatus status, bool timedOut,
                                                 const QByteArray &rawOutput)
{
    if (timedOut)
        return {false, u"Disconnecting timed out. Try again or turn off Wireless debugging on the phone."_s, false, false};
    const QString lower = QString::fromUtf8(rawOutput).toLower();
    if (status != QProcess::NormalExit || exitCode != 0 || lower.contains(u"error:") || lower.contains(u"no such device"))
        return {false, u"Couldn't disconnect that Wi-Fi connection. It may already be disconnected."_s, false, false};
    return {true, u"Disconnected. Note that adb may reconnect automatically while Wireless debugging stays on."_s, false, false};
}

QString disconnectTargetForDevice(const AndroidDevice &device, const QList<AndroidMdnsService> &)
{
    if (device.transport != AndroidTransport::Wifi || device.serial.isEmpty())
        return {};
    // Modern adb matches the exact transport serial (including mDNS names like
    // `adb-X._adb-tls-connect._tcp`). Passing a rewritten ip:port fails with "no such device".
    return device.serial;
}

// ---- AndroidWifiManager -----------------------------------------------------------------------------------------

AndroidWifiManager::AndroidWifiManager(QObject *parent) : QObject(parent)
{
#ifdef Q_OS_WIN
    const auto hideConsole = [](QProcess::CreateProcessArguments *args) {
        args->flags |= CREATE_NO_WINDOW;
    };
    m_mdnsProcess.setCreateProcessArgumentsModifier(hideConsole);
    m_actionProcess.setCreateProcessArgumentsModifier(hideConsole);
#endif
    m_mdnsProcess.setStandardInputFile(QProcess::nullDevice());
    m_mdnsTimeout.setSingleShot(true);
    connect(&m_mdnsTimeout, &QTimer::timeout, this, [this] {
        if (m_mdnsProcess.state() != QProcess::NotRunning) {
            m_mdnsTimedOut = true;
            m_mdnsProcess.kill();
        }
    });
    connect(&m_mdnsProcess, &QProcess::readyReadStandardOutput, this, [this] {
        appendCapped(m_mdnsOut, m_mdnsProcess.readAllStandardOutput());
    });
    connect(&m_mdnsProcess, &QProcess::readyReadStandardError, this, [this] {
        appendCapped(m_mdnsErr, m_mdnsProcess.readAllStandardError());
    });
    connect(&m_mdnsProcess, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        m_mdnsTimeout.stop();
        const bool running = m_mdnsRunning;
        setDiscovering(false);
        if (!running)
            return;
        appendCapped(m_mdnsOut, m_mdnsProcess.readAllStandardOutput());
        appendCapped(m_mdnsErr, m_mdnsProcess.readAllStandardError());
        const QByteArray combined = m_mdnsOut + '\n' + m_mdnsErr;
        const QString lower = QString::fromUtf8(combined).toLower();
        if (m_mdnsTimedOut) {
            emit mdnsUnavailable(u"Looking for wireless phones timed out. You can enter the address and port manually."_s);
            return;
        }
        if (status != QProcess::NormalExit || code != 0
            || lower.contains(u"unknown command") || lower.contains(u"mdns disabled")
            || lower.contains(u"failed to check")) {
            emit mdnsUnavailable(u"Automatic discovery isn't available right now. You can enter the address and port manually."_s);
            return;
        }
        const QList<AndroidMdnsService> parsed = parseMdnsServices(m_mdnsOut);
        if (parsed != m_services) {
            m_services = parsed;
            emit mdnsServicesChanged(m_services);
        }
    });
    connect(&m_mdnsProcess, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        m_mdnsTimeout.stop();
        setDiscovering(false);
        emit mdnsUnavailable(androidToolsMissingReason());
    });

    // Action process: stdin stays open so pair() can write the 6-digit code over stdin only.
    m_actionTimeout.setSingleShot(true);
    connect(&m_actionTimeout, &QTimer::timeout, this, [this] {
        if (m_actionProcess.state() != QProcess::NotRunning) {
            m_actionTimedOut = true;
            m_actionProcess.kill();
        }
    });
    connect(&m_actionProcess, &QProcess::started, this, [this] {
        if (!m_pendingStdin.isEmpty()) {
            m_actionProcess.write(m_pendingStdin);
            wipePendingStdin();
        }
        m_actionProcess.closeWriteChannel();
    });
    connect(&m_actionProcess, &QProcess::readyReadStandardOutput, this, [this] {
        appendCapped(m_actionOut, m_actionProcess.readAllStandardOutput());
    });
    connect(&m_actionProcess, &QProcess::readyReadStandardError, this, [this] {
        appendCapped(m_actionErr, m_actionProcess.readAllStandardError());
    });
    connect(&m_actionProcess, &QProcess::finished, this, [this](int code, QProcess::ExitStatus status) {
        finishAction(m_activeActionGen, code, status, m_actionTimedOut, false);
    });
    connect(&m_actionProcess, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        finishAction(m_activeActionGen, -1, QProcess::CrashExit, false, true);
    });
}

AndroidWifiManager::~AndroidWifiManager()
{
    wipePendingStdin();
    ++m_mdnsGeneration;
    ++m_actionGeneration;
    if (m_mdnsProcess.state() != QProcess::NotRunning) {
        m_mdnsProcess.kill();
        m_mdnsProcess.waitForFinished(1000);
    }
    if (m_actionProcess.state() != QProcess::NotRunning) {
        m_actionProcess.kill();
        m_actionProcess.waitForFinished(1000);
    }
}

void AndroidWifiManager::setAdbProgramOverride(const QString &path)
{
    m_adbOverride = path;
}

QString AndroidWifiManager::adbProgram() const
{
    return m_adbOverride.isEmpty() ? findAdb() : m_adbOverride;
}

void AndroidWifiManager::discoverMdns()
{
    if (m_mdnsRunning || m_mdnsProcess.state() != QProcess::NotRunning)
        return;
    const QString adb = adbProgram();
    if (adb.isEmpty()) {
        emit mdnsUnavailable(androidToolsMissingReason());
        return;
    }
    m_mdnsOut.clear();
    m_mdnsErr.clear();
    m_mdnsTimedOut = false;
    ++m_mdnsGeneration;
    setDiscovering(true);
    m_mdnsProcess.setProcessEnvironment(sanitizedAndroidEnv());
    m_mdnsProcess.start(adb, {u"mdns"_s, u"services"_s});
    m_mdnsTimeout.start(kMdnsTimeoutMs);
}

void AndroidWifiManager::pair(const QString &endpoint, const QString &code)
{
    if (m_actionRunning)
        return;
    const EndpointValidation ep = validateAndroidEndpoint(endpoint);
    if (!ep.ok) {
        emit actionFinished(u"pair"_s, false, ep.error);
        return;
    }
    const PairingCodeValidation pv = validatePairingCode(code);
    if (!pv.ok) {
        emit actionFinished(u"pair"_s, false, pv.error);
        return;
    }
    QByteArray stdinBytes = pv.code.toUtf8();
    stdinBytes.append('\n');
    // Code is NEVER placed in argv or environment.
    startAction(Action::Pair, {u"pair"_s, ep.normalized}, kPairConnectTimeoutMs, stdinBytes);
    stdinBytes.fill('\0');
}

void AndroidWifiManager::connectEndpoint(const QString &endpoint)
{
    if (m_actionRunning)
        return;
    const EndpointValidation ep = validateAndroidEndpoint(endpoint);
    if (!ep.ok) {
        emit actionFinished(u"connect"_s, false, ep.error);
        return;
    }
    startAction(Action::Connect, {u"connect"_s, ep.normalized}, kPairConnectTimeoutMs);
}

void AndroidWifiManager::disconnectTarget(const QString &target)
{
    if (m_actionRunning)
        return;
    const QString trimmed = target.trimmed();
    if (trimmed.isEmpty() || trimmed.startsWith(u'-')) {
        emit actionFinished(u"disconnect"_s, false, u"Choose a specific Wi-Fi phone to disconnect."_s);
        return;
    }
    startAction(Action::Disconnect, {u"disconnect"_s, trimmed}, kDisconnectTimeoutMs);
}

void AndroidWifiManager::cancel()
{
    wipePendingStdin();
    ++m_mdnsGeneration;
    m_mdnsTimeout.stop();
    if (m_mdnsProcess.state() != QProcess::NotRunning) {
        m_mdnsProcess.kill();
        m_mdnsProcess.waitForFinished(500);
    }
    setDiscovering(false);

    ++m_actionGeneration;
    m_actionTimeout.stop();
    m_action = Action::None;
    m_actionTimedOut = false;
    m_actionOut.fill('\0');
    m_actionOut.clear();
    m_actionErr.fill('\0');
    m_actionErr.clear();
    if (m_actionProcess.state() != QProcess::NotRunning) {
        m_actionProcess.kill();
        m_actionProcess.waitForFinished(500);
    }
    setBusy(false);
}

void AndroidWifiManager::startAction(Action action, const QStringList &args, int timeoutMs, const QByteArray &stdinSecret)
{
    if (m_actionProcess.state() != QProcess::NotRunning)
        return;
    const QString adb = adbProgram();
    if (adb.isEmpty()) {
        emit actionFinished(actionName(int(action)), false, androidToolsMissingReason());
        return;
    }
    m_actionOut.clear();
    m_actionErr.clear();
    m_actionTimedOut = false;
    m_action = action;
    m_activeActionGen = ++m_actionGeneration;
    m_pendingStdin = stdinSecret;
    setBusy(true);
    m_actionProcess.setProcessEnvironment(sanitizedAndroidEnv());
    m_actionProcess.start(adb, args);
    m_actionTimeout.start(timeoutMs);
}

void AndroidWifiManager::finishAction(quint64 generation, int exitCode, QProcess::ExitStatus status,
                                      bool timedOut, bool failedToStart)
{
    if (generation != m_actionGeneration || !m_actionRunning)
        return;
    m_actionTimeout.stop();
    wipePendingStdin();
    appendCapped(m_actionOut, m_actionProcess.readAllStandardOutput());
    appendCapped(m_actionErr, m_actionProcess.readAllStandardError());
    const QByteArray combined = m_actionOut + '\n' + m_actionErr;
    const Action finished = m_action;
    m_action = Action::None;
    m_actionOut.fill('\0');
    m_actionOut.clear();
    m_actionErr.fill('\0');
    m_actionErr.clear();
    setBusy(false);

    if (failedToStart) {
        emit actionFinished(actionName(int(finished)), false, androidToolsMissingReason());
        return;
    }

    AdbActionClassification cls;
    switch (finished) {
    case Action::Pair:
        cls = classifyPairResult(exitCode, status, timedOut, combined);
        break;
    case Action::Connect:
        cls = classifyConnectResult(exitCode, status, timedOut, combined);
        break;
    case Action::Disconnect:
        cls = classifyDisconnectResult(exitCode, status, timedOut, combined);
        break;
    case Action::None:
        return;
    }
    emit actionFinished(actionName(int(finished)), cls.ok, cls.message);
}

void AndroidWifiManager::wipePendingStdin()
{
    if (!m_pendingStdin.isEmpty()) {
        m_pendingStdin.fill('\0');
        m_pendingStdin.clear();
    }
}

void AndroidWifiManager::setBusy(bool busy)
{
    if (busy == m_actionRunning)
        return;
    m_actionRunning = busy;
    emit busyChanged(busy);
}

void AndroidWifiManager::setDiscovering(bool discovering)
{
    if (discovering == m_mdnsRunning)
        return;
    m_mdnsRunning = discovering;
    emit mdnsDiscoveringChanged(discovering);
}
