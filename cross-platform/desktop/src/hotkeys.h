#pragma once
#include <QObject>
#include <QString>

// Global keyboard shortcuts, like the macOS app's HotKeyManager:
//   Ctrl+Shift+9  start / stop a recording (registered for the lifetime of this object)
//   Ctrl+Shift+8  flag the current moment (registered only while recording, so the key is never taken otherwise)
// Windows: RegisterHotKey on a message-only window of its own, so the keys arrive through that window's procedure
// (WM_HOTKEY) and nothing depends on Qt looking at thread messages. Create it on the thread that runs the event loop
// (the main thread): the signals are emitted from there. Linux and macOS: not available, every call is a no-op;
// Linux users bind keys in their compositor to `reelbrief-desktop --toggle` / `--flag` instead.
class GlobalHotkeys : public QObject {
    Q_OBJECT
public:
    explicit GlobalHotkeys(QObject *parent = nullptr);
    ~GlobalHotkeys() override; // unregisters both keys

    // True when this platform has global shortcuts and the start/stop one is registered.
    bool available() const;
    // A plain sentence when a combination could not be registered (usually: another app owns it), e.g.
    // "Ctrl ⇧ 9 is used by another app, so the shortcut won't work. Use the tray or the panel instead."
    // Empty when everything asked for works. The start/stop one is reported first.
    QString problem() const;

    // Turns Ctrl+Shift+8 on (while recording) or off. A refusal shows up in problem() until it is turned off again.
    void setFlagEnabled(bool enabled);

signals:
    void toggleRequested();
    void flagRequested();
    void problemChanged();

private:
    void setProblem(QString &slot, const QString &text);

    QString m_toggleProblem;
    QString m_flagProblem;
    void *m_window = nullptr; // the message-only HWND (Windows)
    bool m_toggleRegistered = false;
    bool m_flagRegistered = false;
#ifdef Q_OS_WIN
    friend struct HotkeyWindow;
#endif
};
