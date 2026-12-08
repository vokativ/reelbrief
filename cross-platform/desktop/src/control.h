#pragma once
#include <QLocalServer>
#include <QObject>
#include <functional>

// Single-instance control channel: `reelbrief-desktop --toggle` connects to the running instance and
// sends one line, the instance answers with one line.
//   Linux/macOS: $XDG_RUNTIME_DIR/reelbrief.sock; without a usable runtime directory the socket lives in a
//                private folder of the user's cache directory (never in the shared temp directory)
//   Windows:     the named pipe `reelbrief`
// REELBRIEF_SOCKET overrides the name (tests, side-by-side instances). On Linux/macOS a relative value is
// placed in the same private folder.
// The folder of the socket must belong to the user and be writable by nobody else; otherwise nobody can
// tell whether the socket there is ReelBrief's, and it is not used.
// Returns the endpoint, or an empty string with the reason (a plain sentence) in `problem`.
QString controlSocketName(QString *problem = nullptr);

// Client side: returns the process exit code. 0 = "ok ...", 1 = error reply, 2 = no instance running.
int sendControlCommand(const QString &command, bool quietIfNotRunning = false);

class ControlServer : public QObject {
    Q_OBJECT
public:
    using Handler = std::function<QString(const QString &)>;
    enum class ListenResult {
        Listening,      // this process owns the endpoint now
        AlreadyRunning, // another instance owns it, or is just starting
        Failed,         // cannot be used (the reason went to the log); nothing was removed
    };
    explicit ControlServer(Handler handler, QObject *parent = nullptr);
    ~ControlServer() override;
    // Takes a per-endpoint lock for the life of the server (Linux/macOS), looks for a live instance, removes
    // a socket left behind by a crash (only a socket that refuses connections), then listens.
    ListenResult listen();
    // Stops listening and gives the endpoint back. Removes only what this process created.
    void close();

private:
    Handler m_handler;
    QLocalServer m_server;
    int m_lockFd = -1;
};
