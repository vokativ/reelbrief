#pragma once
#include <QMenu>
#include <QObject>
#include <QPointer>
#include <QSystemTrayIcon>

class Controller;
class QQmlEngine;
class QQuickWindow;

// Tray icon + menu (QSystemTrayIcon: StatusNotifierItem on Linux, Shell_NotifyIcon on Windows).
// Needs QApplication, which is why it lives outside the UI library.
class Tray : public QObject {
    Q_OBJECT
public:
    explicit Tray(Controller *controller, QObject *parent = nullptr);

private:
    void update();
    void showAbout();

    Controller *m_controller;
    QSystemTrayIcon m_tray;
    QMenu m_menu;
    QAction *m_toggleAction;
    QAction *m_flagAction;
    QAction *m_cancelAction;
    QAction *m_reviewAction;
    QAction *m_openNotesAction;
    bool m_messageOpensNotes = false; // what a click on the message in the tray does: the last one was "Brief Ready"
    int m_iconKey = -1;               // which icon is set: the badge and the taskbar's colour
    // The About dialog: its own small QML engine, created the first time it is asked for.
    QQmlEngine *m_engine = nullptr;
    QPointer<QQuickWindow> m_about;
};
