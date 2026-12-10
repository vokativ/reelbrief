#include "platform.h"

#include <QDir>
#include <QFont>
#include <QGuiApplication>
#include <QProcess>
#include <QQmlEngine>
#include <QScreen>
#include <QStyleHints>
#include <QTextStream>
#include <QWindow>

#ifdef REELBRIEF_HAVE_LAYER_SHELL
#include <LayerShellQt/Window>
#endif
#ifdef REELBRIEF_HAVE_DBUS
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusVariant>
#endif
#ifdef Q_OS_WIN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <appmodel.h>
#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011 // Windows 10 2004+; older builds ignore the call
#endif
#endif

using namespace Qt::StringLiterals;

namespace {
// The pill sits on a transparent surface with room for its soft shadow; these are the gaps between
// the surface edge and the screen edge / bar.
constexpr int kPillMargin = 8;
constexpr int kPanelMargin = 8;

#ifdef REELBRIEF_HAVE_DBUS
constexpr auto kPortalService = "org.freedesktop.portal.Desktop";
constexpr auto kPortalPath = "/org/freedesktop/portal/desktop";
constexpr auto kPortalSettings = "org.freedesktop.portal.Settings";
constexpr auto kAppearance = "org.freedesktop.appearance";
constexpr auto kGnomeInterface = "org.gnome.desktop.interface";
#endif

#ifdef Q_OS_LINUX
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
        if (qEnvironmentVariableIsSet("REELBRIEF_DEBUG"))
            QTextStream(stderr) << "hyprctl eval: " << p->readAllStandardOutput().trimmed() << '\n';
        p->deleteLater();
    });
    p->start(u"hyprctl"_s, {u"eval"_s, lua});
    if (wait)
        p->waitForFinished(2000);
}
#endif
} // namespace

Platform::Platform(bool watchSettings, QObject *parent) : QObject(parent)
{
    s_instance = this;
    m_bodyFamily = QGuiApplication::font().family();

#ifdef Q_OS_LINUX
    m_hyprland = desktopIs("Hyprland");
#ifdef REELBRIEF_HAVE_LAYER_SHELL
    // wlroots compositors and KDE speak wlr/plasma layer-shell; GNOME and X11 do not.
    // REELBRIEF_LAYER_SHELL=0|1 overrides the guess.
    const bool onWayland = QGuiApplication::platformName().startsWith(u"wayland");
    m_layerShell = onWayland && (m_hyprland || desktopIs("KDE") || desktopIs("sway") || desktopIs("niri"));
    if (qEnvironmentVariableIsSet("REELBRIEF_LAYER_SHELL"))
        m_layerShell = onWayland && qEnvironmentVariable("REELBRIEF_LAYER_SHELL") == u"1";
#endif
#endif

#ifdef Q_OS_WIN
    // An ordinary program on Windows: a title bar, a taskbar button, no closing when it loses focus.
    m_panelFramed = QGuiApplication::platformName() != u"offscreen";
#endif
    if (qEnvironmentVariableIsSet("REELBRIEF_PANEL_WINDOW"))
        m_panelFramed = !m_layerShell && qEnvironmentVariable("REELBRIEF_PANEL_WINDOW") == u"1";

    // Qt's own idea of light/dark: native on Windows 11/macOS/GNOME, "unknown" on a bare Wayland compositor.
    // QStyleHints::colorScheme is Qt 6.5+; on 6.4 (Ubuntu 24.04, Mint 22) Linux gets it from the portal below.
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    m_dark = QGuiApplication::styleHints()->colorScheme() != Qt::ColorScheme::Light;
    connect(QGuiApplication::styleHints(), &QStyleHints::colorSchemeChanged, this, [this](Qt::ColorScheme scheme) {
        if (!m_darkForced && scheme != Qt::ColorScheme::Unknown)
            setDark(scheme == Qt::ColorScheme::Dark);
    });
#endif

    // Test hooks (screenshots without touching the user's desktop settings).
    if (const QString scheme = qEnvironmentVariable("REELBRIEF_FORCE_SCHEME"); !scheme.isEmpty())
        forceDark(scheme != u"light");
    if (qEnvironmentVariableIsSet("REELBRIEF_REDUCED_MOTION"))
        forceReducedMotion(qEnvironmentVariable("REELBRIEF_REDUCED_MOTION") == u"1");

#ifdef REELBRIEF_HAVE_DBUS
    if (watchSettings) {
        auto bus = QDBusConnection::sessionBus();
        bus.connect(kPortalService, kPortalPath, kPortalSettings, u"SettingChanged"_s, this,
                    SLOT(onSettingChanged(QString, QString, QDBusVariant)));
        readSetting(kAppearance, u"color-scheme"_s);
        readSetting(kAppearance, u"reduced-motion"_s);        // newer portals
        readSetting(kGnomeInterface, u"enable-animations"_s); // exposed by the gtk backend
        readSetting(kGnomeInterface, u"font-name"_s);         // the desktop UI font ("Adwaita Sans 11")
    }
#else
    Q_UNUSED(watchSettings)
#endif
}

Platform::~Platform()
{
    if (s_instance == this)
        s_instance = nullptr;
}

Platform *Platform::create(QQmlEngine *, QJSEngine *)
{
    QJSEngine::setObjectOwnership(s_instance, QJSEngine::CppOwnership);
    return s_instance;
}

void Platform::setDark(bool dark)
{
    if (dark == m_dark)
        return;
    m_dark = dark;
    emit darkChanged();
}

void Platform::setReducedMotion(bool reduced)
{
    if (reduced == m_reducedMotion)
        return;
    m_reducedMotion = reduced;
    emit reducedMotionChanged();
}

void Platform::setBodyFamily(const QString &family)
{
    if (family == m_bodyFamily)
        return;
    m_bodyFamily = family;
    emit bodyFamilyChanged();
}

void Platform::forceDark(bool dark)
{
    m_darkForced = true;
    setDark(dark);
}

void Platform::forceReducedMotion(bool reduced)
{
    m_motionForced = true;
    setReducedMotion(reduced);
}

void Platform::forceBodyFamily(const QString &family)
{
    m_bodyForced = true;
    setBodyFamily(family);
}

#ifdef REELBRIEF_HAVE_DBUS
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
        if (m_bodyForced)
            return;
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
            setBodyFamily(font.family());
        }
    } else if (ns == kAppearance && key == u"color-scheme") {
        if (m_darkForced)
            return;
        // 0 no preference, 1 prefer dark, 2 prefer light. No preference keeps Qt's own answer.
        const uint scheme = value.toUInt();
        if (scheme != 0)
            setDark(scheme == 1);
    } else if ((ns == kAppearance && key == u"reduced-motion") || (ns == kGnomeInterface && key == u"enable-animations")) {
        if (m_motionForced)
            return;
        // reduced-motion: 1 = reduce; enable-animations: false = reduce.
        setReducedMotion(key == u"reduced-motion" ? value.toUInt() == 1 : !value.toBool());
    }
}
#endif

void Platform::configurePill(QWindow *window)
{
#ifdef REELBRIEF_HAVE_LAYER_SHELL
    if (m_layerShell) {
        // OVERLAY surface, bottom-centre (anchoring to one edge centres it on the other axis),
        // above the edge, never takes keyboard focus.
        auto *ls = LayerShellQt::Window::get(window);
        ls->setScope(u"reelbrief-pill"_s);
        ls->setLayer(LayerShellQt::Window::LayerOverlay);
        ls->setAnchors(LayerShellQt::Window::AnchorBottom);
        ls->setMargins(QMargins(0, 0, 0, kPillMargin));
        ls->setExclusiveZone(-1);
        ls->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityNone);
#ifdef REELBRIEF_HAVE_ACTIVATE_ON_SHOW
        ls->setActivateOnShow(false); // missing in LayerShellQt < 6.4; keyboard interactivity None covers the rest
#endif
        return;
    }
#endif
    // GNOME / X11 / Windows: frameless, always on top, never activated. Tool keeps it out of the taskbar.
    window->setFlags(Qt::Window | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint | Qt::Tool
                     | Qt::WindowDoesNotAcceptFocus);
    if (QScreen *screen = QGuiApplication::primaryScreen()) {
        const QRect r = screen->availableGeometry();
        window->setPosition(r.x() + (r.width() - window->width()) / 2, r.bottom() - window->height() - kPillMargin);
    }
#ifdef Q_OS_WIN
    // Keep the pill out of screen capture and recordings (including our own). REELBRIEF_NO_HIDE=1 leaves it
    // visible for screenshots of the app itself, but only in a build run outside the MSIX package: the
    // installed (Store) app always hides it.
    UINT32 packageNameLength = 0;
    const bool packaged = GetCurrentPackageFullName(&packageNameLength, nullptr) != APPMODEL_ERROR_NO_PACKAGE;
    if (packaged || !qEnvironmentVariableIsSet("REELBRIEF_NO_HIDE"))
        SetWindowDisplayAffinity(reinterpret_cast<HWND>(window->winId()), WDA_EXCLUDEFROMCAPTURE);
#endif
}

void Platform::configurePanel(QWindow *window)
{
#ifdef REELBRIEF_HAVE_LAYER_SHELL
    if (m_layerShell) {
        // TOP layer, top-right. Exclusive zone 0 makes the compositor place it below the bar.
        auto *ls = LayerShellQt::Window::get(window);
        ls->setScope(u"reelbrief-panel"_s);
        ls->setLayer(LayerShellQt::Window::LayerTop);
        ls->setAnchors(LayerShellQt::Window::Anchors(LayerShellQt::Window::AnchorTop | LayerShellQt::Window::AnchorRight));
        ls->setMargins(QMargins(0, kPanelMargin, kPanelMargin, 0));
        ls->setExclusiveZone(0);
        ls->setKeyboardInteractivity(LayerShellQt::Window::KeyboardInteractivityOnDemand);
        return;
    }
#endif
    if (m_panelFramed) {
        // An ordinary window: title bar with Minimize and Close, fixed size, a taskbar button. Closing only hides it
        // (the tray keeps the app). The first position is the controller's (it remembers where the user put it).
        window->setFlags(Qt::Window | Qt::CustomizeWindowHint | Qt::WindowTitleHint | Qt::WindowSystemMenuHint
                         | Qt::WindowMinimizeButtonHint | Qt::WindowCloseButtonHint | Qt::MSWindowsFixedSizeDialogHint);
        return;
    }
    // Tool keeps the panel out of the taskbar/window list, on top like the pill; it stays focusable (Esc, focus loss).
    window->setFlags(Qt::Window | Qt::FramelessWindowHint | Qt::Tool | Qt::WindowStaysOnTopHint);
    if (QScreen *screen = QGuiApplication::primaryScreen()) {
        const QRect r = screen->availableGeometry();
        window->setPosition(r.right() - window->width() - kPanelMargin, r.y() + kPanelMargin);
    }
}

void Platform::hidePillFromCapture(bool hide)
{
#ifdef Q_OS_LINUX
    // REELBRIEF_NO_HIDE=1 skips the rule: grim/wlr-screencopy honour it too, so screenshots of the
    // live pill would otherwise be a black box.
    if (!m_hyprland || qEnvironmentVariableIsSet("REELBRIEF_NO_HIDE"))
        return;
    // Runtime-only Hyprland rule: portal/PipeWire capture shows the pill as a black box.
    // KMS capture ignores it. Undone on exit so nothing outlives the app.
    const QString lua = hide
        ? u"hl.layer_rule({ name = \"reelbrief-pill\", match = { namespace = \"reelbrief-pill\" }, no_screen_share = true })"_s
        : u"hl.layer_rule({ name = \"reelbrief-pill\", enabled = false })"_s;
    hyprctlEval(lua, !hide);
#else
    Q_UNUSED(hide)
#endif
}
