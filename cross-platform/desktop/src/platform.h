#pragma once
#include <QObject>
#include <QString>
#include <QVariant>
#include <QtQml/qqmlregistration.h>
#ifdef REELBRIEF_HAVE_DBUS
#include <QDBusVariant>
#endif

class QWindow;
class QQmlEngine;
class QJSEngine;

// Desktop integration, exposed to QML as the singleton `Desktop`:
//  - light/dark, reduced motion and the UI font (xdg Settings portal on Linux, QStyleHints elsewhere)
//  - placement: layer-shell where the compositor has it, a frameless always-on-top window otherwise
//  - keeping the pill out of screen capture (Hyprland layer rule, Windows display affinity)
class Platform : public QObject {
    Q_OBJECT
    QML_NAMED_ELEMENT(Desktop)
    QML_SINGLETON
    Q_PROPERTY(bool dark READ dark NOTIFY darkChanged)
    Q_PROPERTY(bool reducedMotion READ reducedMotion NOTIFY reducedMotionChanged)
    Q_PROPERTY(QString bodyFamily READ bodyFamily NOTIFY bodyFamilyChanged)
    // The panel is an ordinary window (title bar, taskbar button, stays open when it loses focus) instead of a
    // popup: Windows. Fixed for the life of the process (forcePanelFramed() before the panel is made).
    Q_PROPERTY(bool panelFramed READ panelFramed CONSTANT)
    Q_PROPERTY(bool isHyprland READ isHyprland CONSTANT)
    Q_PROPERTY(QString pillCaptureStatus READ pillCaptureStatus NOTIFY pillCaptureChanged)
    Q_PROPERTY(QString pillCaptureDetail READ pillCaptureDetail NOTIFY pillCaptureChanged)
public:
    // watchSettings=false: no D-Bus portal traffic (tests, screenshots).
    // No defaults on purpose: a default-constructible singleton would be instantiated by the QML engine
    // itself instead of going through create().
    explicit Platform(bool watchSettings, QObject *parent = nullptr);
    ~Platform() override;

    static Platform *create(QQmlEngine *, QJSEngine *);

    bool dark() const { return m_dark; }
    bool reducedMotion() const { return m_reducedMotion; }
    QString bodyFamily() const { return m_bodyFamily; }
    bool layerShell() const { return m_layerShell; }
    // "layer-shell" or "window": the surface kind the pill uses. Printed once on stderr as `pill-surface: ...`.
    QString pillSurface() const { return m_layerShell ? QStringLiteral("layer-shell") : QStringLiteral("window"); }
    bool panelFramed() const { return m_panelFramed; }
    bool isHyprland() const { return m_hyprland; }
    QString pillCaptureStatus() const;
    QString pillCaptureDetail() const;
    void setPillHiddenActive(bool active);
    void setOneWindowSelected(bool active);

    // Pin the values (screenshots, tests). Later portal/system changes no longer override them.
    void forceDark(bool dark);
    void forceReducedMotion(bool reduced);
    void forceBodyFamily(const QString &family);
    // Tests: make the panel an ordinary window (or not) whatever the platform is. Call before the panel exists.
    void forcePanelFramed(bool framed) { m_panelFramed = framed; }

    void configurePill(QWindow *window);
    void configurePanel(QWindow *window);
    // Hyprland only: add/remove the runtime layer rule that blanks the pill in screen capture.
    void hidePillFromCapture(bool hide);

signals:
    void darkChanged();
    void reducedMotionChanged();
    void bodyFamilyChanged();
    void pillCaptureChanged();

private:
    void setDark(bool dark);
    void setReducedMotion(bool reduced);
    void setBodyFamily(const QString &family);
#ifdef REELBRIEF_HAVE_DBUS
private slots:
    void onSettingChanged(const QString &ns, const QString &key, const QDBusVariant &value);
    void onKWinOwnerChanged(const QString &service, const QString &oldOwner, const QString &newOwner);

private:
    void readSetting(const QString &ns, const QString &key);
    void applySetting(const QString &ns, const QString &key, const QVariant &value);
    void applyKWinExclusion(bool hide, bool waitOnUnload);
    void loadKWinScript();
    void unloadKWinScript(bool wait);
    void setKWinExclusionActive(bool active);
#endif
    static inline Platform *s_instance = nullptr;
    bool m_dark = true;
    bool m_reducedMotion = false;
    QString m_bodyFamily;
    bool m_darkForced = false;
    bool m_motionForced = false;
    bool m_bodyForced = false;
    bool m_layerShell = false;
    bool m_hyprland = false;
    bool m_kde = false;
    bool m_panelFramed = false;
    bool m_pillHiddenActive = false;
    bool m_oneWindowSelected = false;
    bool m_kwinExclusionWanted = false;
    bool m_kwinExclusionActive = false;
    QString m_kwinScriptPath;
};
