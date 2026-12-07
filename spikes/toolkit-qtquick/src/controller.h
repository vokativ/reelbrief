#pragma once
#include <QElapsedTimer>
#include <QObject>
#include <QSystemTrayIcon>
#include <QTimer>

class QMenu;
class QAction;
class QQmlEngine;
class QQuickWindow;
class Platform;

// App state + actions. QML binds to the properties; the tray and the control socket call the slots.
class Controller : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool recording READ recording NOTIFY recordingChanged)
    Q_PROPERTY(QString elapsed READ elapsed NOTIFY elapsedChanged)
    Q_PROPERTY(int flags READ flags NOTIFY flagsChanged)
    Q_PROPERTY(int mode READ mode WRITE setMode NOTIFY modeChanged)
public:
    explicit Controller(Platform *platform, QObject *parent = nullptr);
    ~Controller() override;

    bool recording() const { return m_recording; }
    QString elapsed() const;
    int flags() const { return m_flags; }
    int mode() const { return m_mode; }
    void setMode(int mode);

    QString handleCommand(const QString &command);

public slots:
    void toggle();
    void flag();
    void copyPrompt();
    void showPanel();
    void hidePanel();
    void togglePanel();
    void quit();

signals:
    void recordingChanged();
    void elapsedChanged();
    void flagsChanged();
    void modeChanged();

private:
    void start();
    void stop();
    void tick();
    void setupTray();
    void updateTray();
    void ensureEngine();
    QQuickWindow *createWindow(const QString &type);

    Platform *m_platform;
    QSystemTrayIcon m_tray;
    QMenu *m_menu = nullptr;
    QAction *m_toggleAction = nullptr;
    QAction *m_flagAction = nullptr;
    QQmlEngine *m_engine = nullptr;
    QQuickWindow *m_pill = nullptr;
    QQuickWindow *m_panel = nullptr;
    QTimer m_ticker;
    QElapsedTimer m_clock;
    bool m_recording = false;
    int m_seconds = 0;
    int m_flags = 0;
    int m_mode = 0;
};
