#include "platform.h"

#include <LayerShellQt/Window>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusVariant>
#include <QDir>
#include <QFont>
#include <QGuiApplication>
#include <QProcess>
#include <QScreen>
#include <QStyleHints>
#include <QTextStream>
#include <QWindow>

using namespace Qt::StringLiterals;

namespace {
constexpr auto kPortalService = "org.freedesktop.portal.Desktop";
constexpr auto kPortalPath = "/org/freedesktop/portal/desktop";
constexpr auto kPortalSettings = "org.freedesktop.portal.Settings";
constexpr auto kAppearance = "org.freedesktop.appearance";
constexpr auto kGnomeInterface = "org.gnome.desktop.interface";

bool desktopIs(const char *name)
{
    return qEnvironmentVariable("XDG_CURRENT_DESKTOP").split(u':').contains(QLatin1String(name), Qt::CaseInsensitive);
}

void hyprctlEval(const QString &lua, bool wait)
{
    auto *p = new QProcess(qApp);
    if (!qEnvironmentVariableIsSet("HYPRLAND_INSTANCE_SIGNATURE")) {
        // Launched from outside the compositor session (ssh, tooling): use the newest instance.
        const QDir hypr(qEnvironmentVariable("XDG_RUNTIME_DIR") + u"/hypr"_s);
        const auto instances = hypr.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Time);
        if (!instances.isEmpty()) {
            auto env = QProcessEnvironment::systemEnvironment();
            env.insert(u"HYPRLAND_INSTANCE_SIGNATURE"_s, instances.first());
            p->setProcessEnvironment(env);
        }
    }
    QObject::connect(p, &QProcess::finished, p, [p] {
        QTextStream(stderr) << "hyprctl eval: " << p->readAllStandardOutput().trimmed() << '\n';
        p->deleteLater();
    });
    p->start(u"hyprctl"_s, {u"eval"_s, lua});
    if (wait)
        p->waitForFinished(2000);
}
} // namespace

Platform::Platform(QObject *parent) : QObject(parent)
{
    m_hyprland = desktopIs("Hyprland");
    // wlroots compositors and KDE speak wlr/plasma layer-shell; GNOME and X11 do not.
    // REELBRIEF_LAYER_SHELL=0|1 overrides the guess.
    const bool onWayland = QGuiApplication::platformName().startsWith(u"wayland");
    m_layerShell = onWayland && (m_hyprland || desktopIs("KDE") || desktopIs("sway") || desktopIs("niri"));
    if (qEnvironmentVariableIsSet("REELBRIEF_LAYER_SHELL"))
        m_layerShell = onWayland && qEnvironmentVariable("REELBRIEF_LAYER_SHELL") == u"1";

    m_dark = QGuiApplication::styleHints()->colorScheme() != Qt::ColorScheme::Light;
    // Test hooks (screenshots without touching the user's desktop settings).
    m_forceScheme = qEnvironmentVariable("REELBRIEF_FORCE_SCHEME");
    if (!m_forceScheme.isEmpty())
        m_dark = m_forceScheme != u"light";
    if (qEnvironmentVariableIsSet("REELBRIEF_REDUCED_MOTION"))
        m_reducedMotion = qEnvironmentVariable("REELBRIEF_REDUCED_MOTION") == u"1";

    auto bus = QDBusConnection::sessionBus();
    bus.connect(kPortalService, kPortalPath, kPortalSettings, u"SettingChanged"_s, this,
                SLOT(onSettingChanged(QString, QString, QDBusVariant)));
    readSetting(kAppearance, u"color-scheme"_s);
    readSetting(kAppearance, u"reduced-motion"_s);       // newer portals
    readSetting(kGnomeInterface, u"enable-animations"_s); // exposed by the gtk backend
    readSetting(kGnomeInterface, u"font-name"_s);         // the desktop UI font ("Adwaita Sans 11")
}

void Platform::readSetting(const QString &ns, const QString &key)
{
    auto msg = QDBusMessage::createMethodCall(kPortalService, kPortalPath, kPortalSettings, u"ReadOne"_s);
    msg << ns << key;
    auto *watcher = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, ns, key](QDBusPendingCallWatcher *w) {
        const QDBusPendingReply<QDBusVariant> reply = *w;
        if (reply.isValid())
            applySetting(ns, key, reply.value().variant());
        w->deleteLater();
    });
}

void Platform::onSettingChanged(const QString &ns, const QString &key, const QDBusVariant &value)
{
    applySetting(ns, key, value.variant());
}

void Platform::applySetting(const QString &ns, const QString &key, const QVariant &value)
{
    if (ns == kGnomeInterface && key == u"font-name") {
        // Without a Qt platform theme plugin (gtk3, qt6ct, KDE) Qt only knows fontconfig's default,
        // so take the UI font from the portal. "Family Size" -> QFont.
        const QString spec = value.toString();
        const int split = spec.lastIndexOf(u' ');
        bool ok = false;
        const double points = spec.mid(split + 1).toDouble(&ok);
        if (split > 0 && ok) {
            QFont font(spec.left(split));
            font.setPointSizeF(points);
            QGuiApplication::setFont(font);
        }
    } else if (ns == kAppearance && key == u"color-scheme" && m_forceScheme.isEmpty()) {
        // 0 no preference, 1 prefer dark, 2 prefer light. No preference keeps the Qt default.
        const bool dark = value.toUInt() == 1 || (value.toUInt() == 0 && m_dark);
        if (dark != m_dark) {
            m_dark = dark;
            emit darkChanged();
        }
    } else if (qEnvironmentVariableIsSet("REELBRIEF_REDUCED_MOTION")) {
        return;
    } else if ((ns == kAppearance && key == u"reduced-motion") || (ns == kGnomeInterface && key == u"enable-animations")) {
        // reduced-motion: 1 = reduce; enable-animations: false = reduce.
        const bool reduce = key == u"reduced-motion" ? value.toUInt() == 1 : !value.toBool();
        if (reduce != m_reducedMotion) {
            m_reducedMotion = reduce;
            emit reducedMotionChanged();
        }
    }
}

void Platform::configurePill(QWindow *window)
{
    if (m_layerShell) {
        // OVERLAY surface, bottom-centre (anchoring to one edge centres it on the other axis),
        // 16 px above the edge, never takes keyboard focus.
        auto *ls = LayerShellQt::Window::get(window);
        ls->setScope(u"reelbrief-pill"_s);
        ls->setLayer(LayerShellQt::Window::LayerOverlay);
        ls->setAnchors(LayerShellQt::Window::AnchorBottom);
        ls->setMargins(QMargins(0, 0, 0, 16));
        ls->setExclusiveZone(-1);
        ls->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
        ls->setActivateOnShow(false);
        return;
    }
    // GNOME / X11 / Windows: frameless, always on top, never activated. Tool keeps it out of the
    // taskbar; on Windows add WDA_EXCLUDEFROMCAPTURE through SetWindowDisplayAffinity.
    window->setFlags(Qt::Window | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint | Qt::Tool
                     | Qt::WindowDoesNotAcceptFocus);
    if (QScreen *screen = QGuiApplication::primaryScreen()) {
        const QRect r = screen->availableGeometry();
        window->setPosition(r.x() + (r.width() - window->width()) / 2, r.bottom() - window->height() - 16);
    }
}

void Platform::configurePanel(QWindow *window)
{
    if (m_layerShell) {
        // TOP layer, top-right. Exclusive zone 0 makes the compositor place it below the bar.
        auto *ls = LayerShellQt::Window::get(window);
        ls->setScope(u"reelbrief-panel"_s);
        ls->setLayer(LayerShellQt::Window::LayerTop);
        ls->setAnchors(LayerShellQt::Window::Anchors(LayerShellQt::Window::AnchorTop | LayerShellQt::Window::AnchorRight));
        ls->setMargins(QMargins(0, 8, 8, 0));
        ls->setExclusiveZone(0);
        ls->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityOnDemand);
        return;
    }
    window->setFlags(Qt::Window | Qt::FramelessWindowHint);
    if (QScreen *screen = QGuiApplication::primaryScreen()) {
        const QRect r = screen->availableGeometry();
        window->setPosition(r.right() - window->width() - 8, r.y() + 8);
    }
}

void Platform::hidePillFromCapture(bool hide)
{
    // REELBRIEF_NO_HIDE=1 skips the rule: grim/wlr-screencopy honours it too, so screenshots of the pill
    // (which are the point of a spike) would otherwise be a black box.
    if (!m_hyprland || qEnvironmentVariableIsSet("REELBRIEF_NO_HIDE"))
        return;
    // Runtime-only Hyprland rule: portal/PipeWire capture shows the pill as a black box.
    // KMS capture ignores it. Undone on exit so nothing outlives the app.
    const QString lua = hide
        ? u"hl.layer_rule({ name = \"reelbrief-pill\", match = { namespace = \"reelbrief-pill\" }, no_screen_share = true })"_s
        : u"hl.layer_rule({ name = \"reelbrief-pill\", enabled = false })"_s;
    hyprctlEval(lua, !hide);
}
