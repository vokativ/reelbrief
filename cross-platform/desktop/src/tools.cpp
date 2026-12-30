#include "tools.h"

#include <QCoreApplication>
#include <QDir>
#include <QStandardPaths>

namespace tools {

QStringList bundledDirs(const QString &appDir)
{
    return {appDir, QDir(appDir).filePath(QStringLiteral("tools"))};
}

QStringList extraDirs()
{
    QStringList dirs;
    const auto addSdk = [&dirs](const char *var) {
        const QString val = qEnvironmentVariable(var).trimmed();
        if (val.isEmpty())
            return;
        const QString platformTools = QDir(val).filePath(QStringLiteral("platform-tools"));
        if (!dirs.contains(platformTools))
            dirs << platformTools;
    };
    addSdk("ANDROID_HOME");
    addSdk("ANDROID_SDK_ROOT");
#ifdef Q_OS_WIN
    const QString local = qEnvironmentVariable("LOCALAPPDATA");
    if (!local.isEmpty()) {
        dirs << QDir(local).filePath(QStringLiteral("Microsoft/WinGet/Links"))
             << QDir(local).filePath(QStringLiteral("Android/Sdk/platform-tools"));
    }
    dirs << QStringLiteral("C:/Program Files/ffmpeg/bin");
#else
    const QString home = QDir::homePath();
    dirs << QDir(home).filePath(QStringLiteral("Android/Sdk/platform-tools"))
         << QDir(home).filePath(QStringLiteral("Library/Android/sdk/platform-tools"));
#endif
    return dirs;
}

QString find(const QString &name, const QString &appDir)
{
    const QString dir = appDir.isEmpty() ? QCoreApplication::applicationDirPath() : appDir;
    if (const QString hit = QStandardPaths::findExecutable(name, bundledDirs(dir)); !hit.isEmpty())
        return hit;
    if (const QString hit = QStandardPaths::findExecutable(name); !hit.isEmpty())
        return hit;
    return QStandardPaths::findExecutable(name, extraDirs());
}

} // namespace tools
