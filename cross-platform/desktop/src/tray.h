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
    // The About dialog: its own small QML engine, created the first time it is asked for.
    QQmlEngine *m_engine = nullptr;
    QPointer<QQuickWindow> m_about;
};
