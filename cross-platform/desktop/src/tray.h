#pragma once
#include <QMenu>
#include <QObject>
#include <QSystemTrayIcon>

class Controller;

// Tray icon + menu (QSystemTrayIcon: StatusNotifierItem on Linux, Shell_NotifyIcon on Windows).
// Needs QApplication, which is why it lives outside the UI library.
class Tray : public QObject {
    Q_OBJECT
public:
    explicit Tray(Controller *controller, QObject *parent = nullptr);

private:
    void update();

    Controller *m_controller;
    QSystemTrayIcon m_tray;
    QMenu m_menu;
    QAction *m_toggleAction;
    QAction *m_flagAction;
    QAction *m_cancelAction;
};
