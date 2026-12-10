#pragma once
#include <QObject>
#include <QRect>
#include <QString>
#include <QVariantList>
#include <QtQml/qqmlregistration.h>

class QQmlEngine;
class QJSEngine;

// The apps that are open on this computer, for "Only this app" in the panel and in Settings. QML singleton
// `AppWindows`. Only Windows can record a single app, so everywhere else `supported` is false and list() is empty.
class AppWindows : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    Q_PROPERTY(bool supported READ supported CONSTANT)
public:
    // No default on purpose: the QML engine would make its own instance instead of calling create().
    explicit AppWindows(QObject *parent);

    static AppWindows *instance();
    static AppWindows *create(QQmlEngine *, QJSEngine *);

    bool supported() const;
    // Every running app that has a visible window (not ReelBrief itself, not the desktop and the taskbar), one entry
    // per program: [{path, name}] with the program's path (what RecordingOptions::onlyAppPath takes) and the name
    // people know it by ("Google Chrome"), sorted by name without regard to case. Looks again on every call.
    Q_INVOKABLE QVariantList list();
};

#ifdef Q_OS_WIN
// What the recorder and the list share: who owns a window and what the app is called. Windows are passed as `void *`
// (an HWND) so that no Windows header is needed here.
namespace appwindows {

// Full path of the program of process `pid`; empty for a process that cannot be opened (elevated, gone).
QString imagePath(quint32 pid);
// The program a top-level window belongs to. A Store app lives in a frame window of ApplicationFrameHost.exe: its
// real program is the owner of the frame's child window. Empty when unknown.
QString appPathOfWindow(void *window);
// The name people know the program by: the exe's FileDescription, else its file name without ".exe".
QString appName(const QString &exePath);
// Programs are compared by this: forward slashes, no "." or "..", lower case.
QString normalizedPath(const QString &path);
// The window is hidden by Windows although it is "visible" (another virtual desktop, a suspended Store app).
bool isCloaked(void *window);
// The window's frame in virtual-desktop pixels without its shadow; empty when it has none.
QRect frameRect(void *window);

} // namespace appwindows
#endif
