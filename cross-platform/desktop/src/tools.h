#pragma once
#include <QString>
#include <QStringList>

// Where the app finds the programs it runs (ffmpeg, ffprobe, adb, scrcpy). The Windows package carries ffmpeg and
// ffprobe in `tools\` next to the app; adb and scrcpy are the user's own.
namespace tools {

// The folders looked in, in order: `<appDir>`, `<appDir>/tools`, then PATH, then the usual install places of this
// platform (Windows: %LOCALAPPDATA%\Microsoft\WinGet\Links, %LOCALAPPDATA%\Android\Sdk\platform-tools,
// C:\Program Files\ffmpeg\bin; Linux/macOS: ~/Android/Sdk/platform-tools, ~/Library/Android/sdk/platform-tools).
// PATH is not in the list: it is searched by QStandardPaths itself.
QStringList bundledDirs(const QString &appDir);
QStringList extraDirs();

// `name` (without .exe) in the folders above; empty when it is nowhere. `appDir` defaults to the running app's folder.
QString find(const QString &name, const QString &appDir = {});

} // namespace tools
