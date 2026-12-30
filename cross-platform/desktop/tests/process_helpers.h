#pragma once
// Helpers for tests that drive the finished binary as a separate process.
#include <QFile>
#include <QProcess>
#include <QProcessEnvironment>
#include <QSettings>
#include <QString>
#include <QTemporaryDir>
#include <QtTest>

#ifndef Q_OS_WIN
#include <csignal>
#include <sys/types.h>
#include <unistd.h>
#else
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

using namespace Qt::StringLiterals;

struct RunResult {
    int exitCode = -1;
    QString out;
    QString err;
};

// Windows consoles and QTextStream write \r\n; compare on \n everywhere.
inline QString fromProcessOutput(const QByteArray &bytes)
{
    return QString::fromUtf8(bytes).replace(u"\r\n"_s, u"\n"_s);
}

inline QString binaryPath()
{
    const QString bin = qEnvironmentVariable("REELBRIEF_BIN");
    if (bin.isEmpty())
        qFatal("REELBRIEF_BIN is not set (run through ctest)");
    return bin;
}

// A name for REELBRIEF_SOCKET that is unique to this test run: a file in `dir` on Unix, a plain pipe
// name on Windows (named pipes are not files).
inline QString testSocketName(const QString &dir)
{
#ifdef Q_OS_WIN
    Q_UNUSED(dir)
    return u"reelbrief-test-%1"_s.arg(QCoreApplication::applicationPid());
#else
    return dir + u"/reelbrief.sock"_s;
#endif
}

// The settings file the binary reads in these tests: what would pop up windows or play sounds on a desktop is off
// (the review window after every brief). Returns true so it can run once, in a static initialiser.
inline bool writeQuietSettings(const QString &configDir)
{
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, configDir);
    QSettings settings(QSettings::IniFormat, QSettings::UserScope, u"ReelBrief"_s, u"ReelBrief"_s);
    settings.setValue(u"reviewAfterRecording"_s, false);
    settings.setValue(u"soundsEnabled"_s, false);
    settings.sync();
    return true;
}

// An environment that cannot touch the user's session: no compositor, no D-Bus portal, own socket.
inline QProcessEnvironment isolatedEnvironment(const QString &socket)
{
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    // Qt warns on stderr when XDG_RUNTIME_DIR is missing (containers, CI); give it a private one (mode 0700).
    static const QTemporaryDir runtimeDir;
    env.insert(u"XDG_RUNTIME_DIR"_s, runtimeDir.path());
    env.insert(u"QT_QPA_PLATFORM"_s, u"offscreen"_s);
    // The host's theme plugin can query the desktop portal even on the offscreen platform.
    env.remove(u"QT_QPA_PLATFORMTHEME"_s);
    env.insert(u"QT_QUICK_BACKEND"_s, u"software"_s);
    env.insert(u"QT_FORCE_STDERR_LOGGING"_s, u"1"_s);
    env.insert(u"XDG_CURRENT_DESKTOP"_s, u"test"_s);
    env.remove(u"HYPRLAND_INSTANCE_SIGNATURE"_s);
    env.insert(u"DBUS_SESSION_BUS_ADDRESS"_s, u"unix:path=/nonexistent"_s);
    env.insert(u"REELBRIEF_SOCKET"_s, socket);
    // No capture, and not the user's settings (switches, config file).
    static const QTemporaryDir configDir;
    static const bool quiet = writeQuietSettings(configDir.path());
    Q_UNUSED(quiet)
    env.insert(u"REELBRIEF_FAKE_RECORDER"_s, u"1"_s);
    env.insert(u"REELBRIEF_CONFIG_DIR"_s, configDir.path());
    return env;
}

inline RunResult runBinary(const QStringList &args, const QProcessEnvironment &env, int timeoutMs = 20000)
{
    QProcess process;
    process.setProcessEnvironment(env);
    process.start(binaryPath(), args);
    RunResult result;
    if (!process.waitForFinished(timeoutMs)) {
        process.kill();
        process.waitForFinished();
        result.err = u"timeout"_s;
        return result;
    }
    result.exitCode = process.exitStatus() == QProcess::NormalExit ? process.exitCode() : -1;
    result.out = fromProcessOutput(process.readAllStandardOutput());
    result.err = fromProcessOutput(process.readAllStandardError());
    return result;
}

// True when no live process has this pid: it never was, it ended, or it is only a zombie nobody has reaped yet.
inline bool processIsGone(qint64 pid)
{
#ifdef Q_OS_WIN
    if (pid <= 0)
        return true;
    HANDLE h = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, static_cast<DWORD>(pid));
    if (!h)
        return ::GetLastError() == ERROR_INVALID_PARAMETER;
    DWORD exitCode = 0;
    const BOOL ok = ::GetExitCodeProcess(h, &exitCode);
    const DWORD wait = ::WaitForSingleObject(h, 0);
    ::CloseHandle(h);
    return wait == WAIT_OBJECT_0 || (ok && exitCode != STILL_ACTIVE);
#else
    QFile stat(u"/proc/%1/stat"_s.arg(pid));
    if (stat.open(QIODevice::ReadOnly)) {
        const QByteArray text = stat.readAll();
        const qsizetype close = text.lastIndexOf(')');
        return close >= 0 && text.mid(close + 2, 1) == "Z";
    }
    return ::kill(pid_t(pid), 0) != 0;
#endif
}
