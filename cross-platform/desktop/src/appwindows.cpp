#include "appwindows.h"

#include <QCoreApplication>
#include <QDir>
#include <QHash>
#include <QQmlEngine>
#include <QStringList>

#include <algorithm>
#include <iterator>

#ifdef Q_OS_WIN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <dwmapi.h>
#include <winver.h>

#ifdef _MSC_VER
#pragma comment(lib, "version.lib") // FileDescription of an exe
#pragma comment(lib, "dwmapi.lib")  // cloaked windows, frames without shadows
#endif
#endif

using namespace Qt::StringLiterals;

namespace {
AppWindows *s_instance = nullptr;
} // namespace

AppWindows::AppWindows(QObject *parent) : QObject(parent) {}

AppWindows *AppWindows::instance()
{
    if (!s_instance)
        s_instance = new AppWindows(QCoreApplication::instance());
    return s_instance;
}

AppWindows *AppWindows::create(QQmlEngine *, QJSEngine *)
{
    AppWindows *windows = instance();
    QQmlEngine::setObjectOwnership(windows, QQmlEngine::CppOwnership);
    return windows;
}

#ifdef Q_OS_WIN

namespace appwindows {

namespace {
QString fileDescription(const QString &exe)
{
    const std::wstring path = exe.toStdWString();
    DWORD ignored = 0;
    const DWORD size = GetFileVersionInfoSizeW(path.c_str(), &ignored);
    if (!size)
        return {};
    QByteArray data(int(size), 0);
    if (!GetFileVersionInfoW(path.c_str(), 0, size, data.data()))
        return {};

    struct LangAndCodePage {
        WORD language, codePage;
    };
    QStringList keys;
    LangAndCodePage *translations = nullptr;
    UINT length = 0;
    if (VerQueryValueW(data.data(), L"\\VarFileInfo\\Translation", reinterpret_cast<LPVOID *>(&translations), &length)
        && translations) {
        const UINT count = std::min<UINT>(UINT(length / sizeof(LangAndCodePage)), 4u);
        for (UINT i = 0; i < count; ++i)
            keys << u"%1%2"_s.arg(translations[i].language, 4, 16, QLatin1Char('0'))
                        .arg(translations[i].codePage, 4, 16, QLatin1Char('0'));
    }
    keys << u"040904B0"_s << u"040904E4"_s << u"000004B0"_s;

    for (const QString &key : std::as_const(keys)) {
        const std::wstring query = (u"\\StringFileInfo\\"_s + key + u"\\FileDescription"_s).toStdWString();
        wchar_t *value = nullptr;
        UINT valueLength = 0;
        if (VerQueryValueW(data.data(), query.c_str(), reinterpret_cast<LPVOID *>(&value), &valueLength) && value
            && valueLength > 1) {
            const QString description = QString::fromWCharArray(value).trimmed();
            if (!description.isEmpty())
                return description;
        }
    }
    return {};
}

struct ChildOwner {
    DWORD hostPid;
    DWORD found;
};

BOOL CALLBACK findChildOwner(HWND child, LPARAM param)
{
    auto *search = reinterpret_cast<ChildOwner *>(param);
    DWORD pid = 0;
    GetWindowThreadProcessId(child, &pid);
    if (pid && pid != search->hostPid) {
        search->found = pid;
        return FALSE;
    }
    return TRUE;
}

bool isFrameHost(const QString &exePath)
{
    return exePath.section(u'\\', -1).compare(u"ApplicationFrameHost.exe"_s, Qt::CaseInsensitive) == 0;
}

// The desktop, the taskbars and the other windows of the shell that are not apps.
bool isShellClass(HWND window)
{
    wchar_t name[64] = {};
    if (GetClassNameW(window, name, int(std::size(name))) == 0)
        return false;
    const QString cls = QString::fromWCharArray(name);
    static const QStringList shell = {u"Progman"_s, u"WorkerW"_s, u"Shell_TrayWnd"_s, u"Shell_SecondaryTrayWnd"_s,
                                      u"Shell_InputSwitchTopLevelWindow"_s};
    return shell.contains(cls);
}

struct Collect {
    QHash<QString, QString> apps; // normalized path -> path
    DWORD ownPid = 0;
};

BOOL CALLBACK collectWindow(HWND window, LPARAM param)
{
    auto *collect = reinterpret_cast<Collect *>(param);
    if (!IsWindowVisible(window) || isCloaked(window) || isShellClass(window))
        return TRUE;
    const LONG_PTR ex = GetWindowLongPtrW(window, GWL_EXSTYLE);
    const bool appWindow = (ex & WS_EX_APPWINDOW) != 0;
    if (!appWindow && ((ex & WS_EX_TOOLWINDOW) != 0 || GetWindow(window, GW_OWNER) != nullptr))
        return TRUE; // tool palettes and dialogs of another window: the app has a main window of its own
    if ((ex & WS_EX_TRANSPARENT) != 0)
        return TRUE; // click-through overlays
    if ((ex & WS_EX_LAYERED) != 0) {
        BYTE alpha = 255;
        DWORD flags = 0;
        if (GetLayeredWindowAttributes(window, nullptr, &alpha, &flags) && (flags & LWA_ALPHA) != 0 && alpha == 0)
            return TRUE;
    }
    if (GetWindowTextLengthW(window) <= 0)
        return TRUE;
    const QRect frame = frameRect(window);
    if (frame.width() < 2 || frame.height() < 2)
        return TRUE;
    DWORD pid = 0;
    GetWindowThreadProcessId(window, &pid);
    if (pid == 0 || pid == collect->ownPid)
        return TRUE;
    const QString path = appPathOfWindow(window);
    if (path.isEmpty() || isFrameHost(path))
        return TRUE; // elevated, or a Store app's frame without its app
    collect->apps.insert(normalizedPath(path), path);
    return TRUE;
}
} // namespace

QString imagePath(quint32 pid)
{
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process)
        return {}; // an elevated app or one that is gone
    wchar_t buffer[MAX_PATH * 4];
    DWORD size = DWORD(std::size(buffer));
    if (!QueryFullProcessImageNameW(process, 0, buffer, &size))
        size = 0;
    CloseHandle(process);
    return QString::fromWCharArray(buffer, int(size));
}

QString appPathOfWindow(void *window)
{
    HWND hwnd = static_cast<HWND>(window);
    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    if (!pid)
        return {};
    QString exe = imagePath(pid);
    if (!exe.isEmpty() && isFrameHost(exe)) {
        // A Store app lives in a frame window of the host; the app itself owns a child window.
        ChildOwner search{pid, 0};
        EnumChildWindows(hwnd, &findChildOwner, reinterpret_cast<LPARAM>(&search));
        if (const QString inner = search.found ? imagePath(search.found) : QString(); !inner.isEmpty())
            exe = inner;
    }
    return exe;
}

QString appName(const QString &exePath)
{
    QString name = fileDescription(exePath);
    if (name.isEmpty()) {
        const QString base = exePath.section(u'\\', -1);
        name = base.endsWith(u".exe"_s, Qt::CaseInsensitive) ? base.chopped(4) : base;
    }
    return name;
}

QString normalizedPath(const QString &path)
{
    return QDir::cleanPath(QDir::fromNativeSeparators(path)).toLower();
}

bool isCloaked(void *window)
{
    DWORD cloaked = 0;
    return SUCCEEDED(DwmGetWindowAttribute(static_cast<HWND>(window), DWMWA_CLOAKED, &cloaked, sizeof(cloaked)))
        && cloaked != 0;
}

QRect frameRect(void *window)
{
    HWND hwnd = static_cast<HWND>(window);
    RECT r{};
    if (FAILED(DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &r, sizeof(r))) && !GetWindowRect(hwnd, &r))
        return {};
    return QRect(r.left, r.top, r.right - r.left, r.bottom - r.top);
}

} // namespace appwindows

bool AppWindows::supported() const { return true; }

QVariantList AppWindows::list()
{
    appwindows::Collect collect;
    collect.ownPid = GetCurrentProcessId();
    EnumWindows(&appwindows::collectWindow, reinterpret_cast<LPARAM>(&collect));

    struct Entry {
        QString path;
        QString name;
    };
    QList<Entry> entries;
    entries.reserve(collect.apps.size());
    for (const QString &path : std::as_const(collect.apps))
        entries.append(Entry{path, appwindows::appName(path)});
    std::sort(entries.begin(), entries.end(), [](const Entry &a, const Entry &b) {
        if (const int c = a.name.compare(b.name, Qt::CaseInsensitive); c != 0)
            return c < 0;
        return a.path.compare(b.path, Qt::CaseInsensitive) < 0;
    });
    QVariantList result;
    result.reserve(entries.size());
    for (const Entry &entry : std::as_const(entries))
        result.append(QVariantMap{{u"path"_s, entry.path}, {u"name"_s, entry.name}});
    return result;
}

#else

bool AppWindows::supported() const { return false; }

QVariantList AppWindows::list() { return {}; }

#endif
