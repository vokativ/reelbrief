#include "control.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QLocalSocket>
#include <QStandardPaths>
#include <QTextStream>

#include <optional>

#ifndef Q_OS_WIN
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

using namespace Qt::StringLiterals;

namespace {
#ifndef Q_OS_WIN
// A folder only the user can put things in: theirs, and not writable by group or others. A socket inside is
// then the user's own (nobody else can create or replace it).
bool isPrivateDirectory(const QString &path)
{
    struct stat st;
    return ::stat(QFile::encodeName(path).constData(), &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == ::geteuid()
        && (st.st_mode & (S_IWGRP | S_IWOTH)) == 0;
}

QString defaultSocketDirectory()
{
    const QString runtime = qEnvironmentVariable("XDG_RUNTIME_DIR");
    if (!runtime.isEmpty() && isPrivateDirectory(runtime))
        return runtime;
    // No (usable) runtime directory: a private one under the user's cache, never the shared temp directory.
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation) + u"/reelbrief/run"_s;
    QDir().mkpath(dir);
    QFile::setPermissions(dir, QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner);
    return dir;
}
#endif
} // namespace

QString controlSocketName(QString *problem)
{
    const QString name = qEnvironmentVariable("REELBRIEF_SOCKET");
#ifdef Q_OS_WIN
    Q_UNUSED(problem)
    return name.isEmpty() ? u"reelbrief"_s : name;
#else
    QString path;
    if (name.isEmpty())
        path = defaultSocketDirectory() + u"/reelbrief.sock"_s;
    else if (QDir::isAbsolutePath(name))
        path = name;
    else
        path = defaultSocketDirectory() + u'/' + name;
    const QString folder = QFileInfo(path).absolutePath();
    if (!isPrivateDirectory(folder)) {
        if (problem)
            *problem = u"%1 is not a private folder of yours (it has to be yours, and nobody else may be able to write to it), so ReelBrief does not use it for its command socket."_s.arg(QDir::toNativeSeparators(folder));
        return {};
    }
    return path;
#endif
}

int sendControlCommand(const QString &command, bool quietIfNotRunning)
{
    QString problem;
    const QString name = controlSocketName(&problem);
    if (name.isEmpty()) {
        // Nothing trustworthy to talk to: as far as this launch can tell, no instance is running.
        if (!quietIfNotRunning)
            QTextStream(stderr) << problem << '\n';
        return quietIfNotRunning ? 2 : 1;
    }
    QLocalSocket socket;
    socket.connectToServer(name);
    if (!socket.waitForConnected(500)) {
        if (!quietIfNotRunning)
            QTextStream(stderr) << "reelbrief-desktop is not running\n";
        return 2;
    }
    socket.write(command.toUtf8() + '\n');
    socket.flush();
    if (!socket.waitForReadyRead(5000)) {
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

ControlServer::~ControlServer()
{
    close();
}

ControlServer::ListenResult ControlServer::listen()
{
    QString problem;
    const QString name = controlSocketName(&problem);
    if (name.isEmpty()) {
        qWarning().noquote() << problem;
        return ListenResult::Failed;
    }
    m_server.setSocketOptions(QLocalServer::UserAccessOption);

    // Nothing when somebody answers (anything that answers is left alone), else why the connection failed.
    const auto probeFailure = [&name]() -> std::optional<QLocalSocket::LocalSocketError> {
        QLocalSocket probe;
        probe.connectToServer(name);
        if (probe.waitForConnected(1000))
            return std::nullopt;
        return probe.error();
    };

#ifdef Q_OS_WIN
    // A named pipe goes away with its owner; the first instance of a name cannot be taken over.
    if (m_server.listen(name))
        return ListenResult::Listening;
    return probeFailure() ? ListenResult::Failed : ListenResult::AlreadyRunning;
#else
    const QByteArray lockPath = QFile::encodeName(name + u".lock"_s);
    const int fd = ::open(lockPath.constData(), O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    struct stat lockInfo;
    if (fd < 0 || ::fstat(fd, &lockInfo) != 0 || !S_ISREG(lockInfo.st_mode) || lockInfo.st_uid != ::geteuid()) {
        qWarning("cannot use the lock file %s: %s", lockPath.constData(), std::strerror(errno));
        if (fd >= 0)
            ::close(fd);
        return ListenResult::Failed;
    }
    // One launch at a time between here and the end of the process: the kernel drops the lock when the owner
    // dies, so a crash never leaves a lock behind.
    if (::flock(fd, LOCK_EX | LOCK_NB) != 0) {
        const bool held = errno == EWOULDBLOCK;
        ::close(fd);
        return held ? ListenResult::AlreadyRunning : ListenResult::Failed;
    }
    const auto giveUp = [fd](ListenResult result) {
        ::close(fd);
        return result;
    };

    const std::optional<QLocalSocket::LocalSocketError> failure = probeFailure();
    if (!failure)
        return giveUp(ListenResult::AlreadyRunning); // connected: a live instance
    const QByteArray path = QFile::encodeName(name);
    struct stat info;
    if (::lstat(path.constData(), &info) == 0) {
        // Something is at the endpoint and nobody answers. Only a socket that refuses connections is a crash
        // leftover; anything else (a user's file, a socket that is merely busy) is never touched.
        if (!S_ISSOCK(info.st_mode)) {
            qWarning("%s exists and is not a socket; leaving it alone", path.constData());
            return giveUp(ListenResult::Failed);
        }
        if (*failure != QLocalSocket::ConnectionRefusedError || ::unlink(path.constData()) != 0) {
            qWarning("cannot take over the socket %s", path.constData());
            return giveUp(ListenResult::Failed);
        }
    }
    if (!m_server.listen(name)) {
        qWarning("cannot listen on %s: %s", path.constData(), qPrintable(m_server.errorString()));
        return giveUp(ListenResult::Failed);
    }
    m_lockFd = fd;
    return ListenResult::Listening;
#endif
}

void ControlServer::close()
{
    // Qt removes the socket file it created when the server closes, and only then: a server that never
    // listened removes nothing. The lock is given back last, after the endpoint is gone.
    m_server.close();
#ifndef Q_OS_WIN
    if (m_lockFd >= 0) {
        ::close(m_lockFd);
        m_lockFd = -1;
    }
#endif
}
