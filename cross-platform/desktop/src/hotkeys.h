#pragma once
#include "portalshortcuts.h"

#include <QObject>
#include <QString>

// Global keyboard shortcuts, like the macOS app's HotKeyManager:
//   Ctrl+Shift+9  start / stop a recording
//   Ctrl+Shift+8  flag the current moment (registered only while recording on Windows)
// Windows: RegisterHotKey on a message-only window of its own.
// Linux (with QtDBus): XDG Desktop Portal GlobalShortcuts over a dedicated session-bus connection
//   so Registry.Register("com.reelbrief.app", {}) is guaranteed to be the first portal call on it.
// Elsewhere / without QtDBus: no-op; users bind `reelbrief-desktop --toggle` / `--flag` instead.
class GlobalHotkeys : public QObject {
    Q_OBJECT
public:
    explicit GlobalHotkeys(QObject *parent = nullptr);
    ~GlobalHotkeys() override;

    // True when this platform has global shortcuts and the start/stop one is registered.
    bool available() const;
    // A plain sentence when a combination could not be registered; empty when fine.
    QString problem() const;

    // Turns Ctrl+Shift+8 on (while recording) or off (Windows).
    void setFlagEnabled(bool enabled);

    // XDG Portal GlobalShortcuts state (Linux with QtDBus; inert defaults elsewhere).
    bool portalAvailable() const;
    uint portalVersion() const;
    QString portalState() const;
    QString recordTrigger() const;
    QString flagTrigger() const;
    QString recordStatus() const;
    QString flagStatus() const;
    bool recordBound() const;
    bool flagBound() const;

    void initialize(const QString &savedMode);
    void setupShortcuts();
    void configureShortcuts();
    void disablePortalShortcuts(const QString &reason = QStringLiteral("declined"));
    void closeSession();

signals:
    void toggleRequested();
    void flagRequested();
    void problemChanged();
    void shortcutsChanged();
    void assignmentInvalidated();

private:
    void setProblem(QString &slot, const QString &text);

    QString m_toggleProblem;
    QString m_flagProblem;
    void *m_window = nullptr; // the message-only HWND (Windows)
    bool m_toggleRegistered = false;
    bool m_flagRegistered = false;
    QObject *m_portal = nullptr; // LinuxPortal* when REELBRIEF_HAVE_DBUS on Linux
#ifdef Q_OS_WIN
    friend struct HotkeyWindow;
#endif
};
