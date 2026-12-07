#pragma once
#include <QLocalServer>
#include <QObject>
#include <functional>

// Single-instance control channel: `reelbrief-desktop --toggle` connects to the running instance and
// sends one line, the instance answers with one line.
//   Linux/macOS: $XDG_RUNTIME_DIR/reelbrief.sock (falls back to the temp dir)
//   Windows:     the named pipe `reelbrief`
// REELBRIEF_SOCKET overrides the name (tests, side-by-side instances).
QString controlSocketName();

// Client side: returns the process exit code. 0 = "ok ...", 1 = error reply, 2 = no instance running.
int sendControlCommand(const QString &command, bool quietIfNotRunning = false);

class ControlServer : public QObject {
    Q_OBJECT
public:
    using Handler = std::function<QString(const QString &)>;
    explicit ControlServer(Handler handler, QObject *parent = nullptr);
    bool listen();
    void close();

private:
    Handler m_handler;
    QLocalServer m_server;
};
