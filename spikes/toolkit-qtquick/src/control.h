#pragma once
#include <QLocalServer>
#include <QObject>
#include <functional>

// Single-instance control channel: `reelbrief-qtquick --toggle` connects to the running
// instance over $XDG_RUNTIME_DIR/reelbrief-spike-qtquick.sock and sends one line.
QString controlSocketPath();

// Client side: returns the process exit code. 2 = no instance running.
int sendControlCommand(const QString &command, bool quietIfNotRunning = false);

class ControlServer : public QObject {
    Q_OBJECT
public:
    using Handler = std::function<QString(const QString &)>;
    ControlServer(Handler handler, QObject *parent = nullptr);
    bool listen();

private:
    Handler m_handler;
    QLocalServer m_server;
};
