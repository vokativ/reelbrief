#include "control.h"

#include <QCoreApplication>
#include <QDir>
#include <QLocalSocket>
#include <QTextStream>

using namespace Qt::StringLiterals;

QString controlSocketPath()
{
    return qEnvironmentVariable("XDG_RUNTIME_DIR", QDir::tempPath()) + u"/reelbrief-spike-qtquick.sock"_s;
}

int sendControlCommand(const QString &command, bool quietIfNotRunning)
{
    QLocalSocket socket;
    socket.connectToServer(controlSocketPath());
    if (!socket.waitForConnected(500)) {
        if (!quietIfNotRunning)
            QTextStream(stderr) << "reelbrief-qtquick is not running\n";
        return 2;
    }
    socket.write(command.toUtf8() + '\n');
    socket.flush();
    if (!socket.waitForReadyRead(2000)) {
        QTextStream(stderr) << "no reply\n";
        return 1;
    }
    const QString reply = QString::fromUtf8(socket.readLine()).trimmed();
    QTextStream(stdout) << reply << '\n';
    return reply.startsWith(u"ok") ? 0 : 1;
}

ControlServer::ControlServer(Handler handler, QObject *parent)
    : QObject(parent), m_handler(std::move(handler))
{
    connect(&m_server, &QLocalServer::newConnection, this, [this] {
        while (QLocalSocket *client = m_server.nextPendingConnection()) {
            connect(client, &QLocalSocket::disconnected, client, &QObject::deleteLater);
            connect(client, &QLocalSocket::readyRead, client, [this, client] {
                while (client->canReadLine()) {
                    const QString cmd = QString::fromUtf8(client->readLine()).trimmed();
                    client->write(m_handler(cmd).toUtf8() + '\n');
                    client->flush();
                }
            });
        }
    });
}

bool ControlServer::listen()
{
    // A crashed instance leaves its socket file behind; a live one was already ruled out
    // by the client probe in main().
    QLocalServer::removeServer(controlSocketPath());
    m_server.setSocketOptions(QLocalServer::UserAccessOption);
    return m_server.listen(controlSocketPath());
}
