#pragma once
#include "androidrecorder.h"

#include <QList>
#include <QObject>
#include <QProcess>
#include <QString>
#include <QTimer>

struct AndroidMdnsService {
    QString instance;
    QString serviceType; // "_adb-tls-pairing._tcp" or "_adb-tls-connect._tcp" (no trailing dot)
    QString endpoint;    // "192.168.1.25:37123" or "[fe80::1]:37123"

    bool isPairing() const { return serviceType == QLatin1String("_adb-tls-pairing._tcp"); }
    bool isConnect() const { return serviceType == QLatin1String("_adb-tls-connect._tcp"); }
    bool operator==(const AndroidMdnsService &) const = default;
};

struct EndpointValidation {
    bool ok = false;
    QString normalized;
    QString error;
};

struct PairingCodeValidation {
    bool ok = false;
    QString code;
    QString error;
};

struct AdbActionClassification {
    bool ok = false;
    QString message;
    bool alreadyConnected = false;
    bool needsRepair = false;
};

// Pure validation and parsing helpers for Android wireless debugging.
EndpointValidation validateAndroidEndpoint(const QString &input);
PairingCodeValidation validatePairingCode(const QString &input);
QList<AndroidMdnsService> parseMdnsServices(const QByteArray &output);

// Never embeds raw adb output in `message` (pairing output may reflect sensitive context).
AdbActionClassification classifyPairResult(int exitCode, QProcess::ExitStatus status, bool timedOut,
                                           const QByteArray &rawOutput);
AdbActionClassification classifyConnectResult(int exitCode, QProcess::ExitStatus status, bool timedOut,
                                              const QByteArray &rawOutput);
AdbActionClassification classifyDisconnectResult(int exitCode, QProcess::ExitStatus status, bool timedOut,
                                                 const QByteArray &rawOutput);

// Target passed to `adb disconnect <target>`. Empty for USB/emulator or ambiguous mDNS matches.
QString disconnectTargetForDevice(const AndroidDevice &device, const QList<AndroidMdnsService> &services);

// Async single-in-flight Android wireless debugging helper (mDNS discovery, pair via stdin, connect, disconnect).
// Never passes the 6-digit pairing code in argv, environment variables, logs, settings, or UI errors.
class AndroidWifiManager : public QObject {
    Q_OBJECT
public:
    explicit AndroidWifiManager(QObject *parent = nullptr);
    ~AndroidWifiManager() override;

    void setAdbProgramOverride(const QString &path);
    bool busy() const { return m_actionRunning; }
    bool discovering() const { return m_mdnsRunning; }
    const QList<AndroidMdnsService> &services() const { return m_services; }

    void discoverMdns();
    void pair(const QString &endpoint, const QString &code);
    void connectEndpoint(const QString &endpoint);
    void disconnectTarget(const QString &target);
    void cancel();

signals:
    void mdnsDiscoveringChanged(bool discovering);
    void mdnsServicesChanged(const QList<AndroidMdnsService> &services);
    void mdnsUnavailable(const QString &reason);
    void busyChanged(bool busy);
    void actionFinished(const QString &action, bool ok, const QString &message);

private:
    enum class Action { None, Pair, Connect, Disconnect };

    QString adbProgram() const;
    void startAction(Action action, const QStringList &args, int timeoutMs, const QByteArray &stdinSecret = {});
    void finishAction(quint64 generation, int exitCode, QProcess::ExitStatus status, bool timedOut, bool failedToStart);
    void wipePendingStdin();
    void setBusy(bool busy);
    void setDiscovering(bool discovering);

    QString m_adbOverride;
    QProcess m_mdnsProcess;
    QTimer m_mdnsTimeout;
    QByteArray m_mdnsOut;
    QByteArray m_mdnsErr;
    QList<AndroidMdnsService> m_services;
    bool m_mdnsRunning = false;
    bool m_mdnsTimedOut = false;
    quint64 m_mdnsGeneration = 0;

    QProcess m_actionProcess;
    QTimer m_actionTimeout;
    QByteArray m_actionOut;
    QByteArray m_actionErr;
    QByteArray m_pendingStdin;
    Action m_action = Action::None;
    bool m_actionRunning = false;
    bool m_actionTimedOut = false;
    quint64 m_actionGeneration = 0;
    quint64 m_activeActionGen = 0;
};
