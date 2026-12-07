#pragma once
#include <QObject>
#include <QString>
#include <QVariant>

class QWindow;
class QDBusVariant;

// Desktop integration: light/dark + reduced motion from the xdg Settings portal,
// layer-shell placement for Hyprland/KDE, a frameless fallback elsewhere, and the
// Hyprland rule that hides the pill from portal screen capture.
class Platform : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool dark READ dark NOTIFY darkChanged)
    Q_PROPERTY(bool reducedMotion READ reducedMotion NOTIFY reducedMotionChanged)
public:
    explicit Platform(QObject *parent = nullptr);

    bool dark() const { return m_dark; }
    bool reducedMotion() const { return m_reducedMotion; }
    bool layerShell() const { return m_layerShell; }

    void configurePill(QWindow *window);
    void configurePanel(QWindow *window);
    void hidePillFromCapture(bool hide);

signals:
    void darkChanged();
    void reducedMotionChanged();

private slots:
    void onSettingChanged(const QString &ns, const QString &key, const QDBusVariant &value);

private:
    void readSetting(const QString &ns, const QString &key);
    void applySetting(const QString &ns, const QString &key, const QVariant &value);
    QString m_forceScheme;
    bool m_dark = true;
    bool m_reducedMotion = false;
    bool m_layerShell = false;
    bool m_hyprland = false;
};
