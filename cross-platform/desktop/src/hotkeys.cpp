#include "hotkeys.h"

#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

using namespace Qt::StringLiterals;

#ifdef Q_OS_WIN

namespace {
constexpr int kToggleId = 1;
constexpr int kFlagId = 2;
constexpr UINT kModifiers = MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT; // no repeats while the keys are held
constexpr wchar_t kClassName[] = L"ReelBriefHotkeyWindow";

QString combination(int id)
{
    return id == kToggleId ? u"Ctrl \u21E7 9"_s : u"Ctrl \u21E7 8"_s;
}

QString refusal(int id, DWORD error)
{
    if (error == ERROR_HOTKEY_ALREADY_REGISTERED)
        return combination(id) + u" is used by another app, so the shortcut won't work. Use the tray or the panel instead."_s;
    return combination(id) + u" could not be set up, so the shortcut won't work. Use the tray or the panel instead."_s;
}
} // namespace

// Global scope: it is a friend of GlobalHotkeys.
struct HotkeyWindow {
    static LRESULT CALLBACK proc(HWND window, UINT message, WPARAM wParam, LPARAM lParam)
    {
        if (message == WM_HOTKEY) {
            auto *self = reinterpret_cast<GlobalHotkeys *>(GetWindowLongPtrW(window, GWLP_USERDATA));
            if (self) {
                // A press that was queued before the key was released is dropped, not delivered late.
                const int id = static_cast<int>(wParam);
                if (id == kToggleId && self->m_toggleRegistered)
                    emit self->toggleRequested();
                else if (id == kFlagId && self->m_flagRegistered)
                    emit self->flagRequested();
            }
            return 0;
        }
        return DefWindowProcW(window, message, wParam, lParam);
    }
};

GlobalHotkeys::GlobalHotkeys(QObject *parent) : QObject(parent)
{
    const HINSTANCE instance = GetModuleHandleW(nullptr);
    WNDCLASSEXW cls{};
    cls.cbSize = sizeof(cls);
    cls.lpfnWndProc = &HotkeyWindow::proc;
    cls.hInstance = instance;
    cls.lpszClassName = kClassName;
    if (!RegisterClassExW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        m_toggleProblem = combination(kToggleId) + u" could not be set up, so the shortcut won't work. Use the tray or the panel instead."_s;
        return;
    }
    HWND window = CreateWindowExW(0, kClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, instance, nullptr);
    if (!window) {
        m_toggleProblem = combination(kToggleId) + u" could not be set up, so the shortcut won't work. Use the tray or the panel instead."_s;
        return;
    }
    SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    m_window = window;

    if (RegisterHotKey(window, kToggleId, kModifiers, '9'))
        m_toggleRegistered = true;
    else
        m_toggleProblem = refusal(kToggleId, GetLastError());
}

GlobalHotkeys::~GlobalHotkeys()
{
    auto window = static_cast<HWND>(m_window);
    if (!window)
        return;
    if (m_toggleRegistered)
        UnregisterHotKey(window, kToggleId);
    if (m_flagRegistered)
        UnregisterHotKey(window, kFlagId);
    m_toggleRegistered = m_flagRegistered = false;
    SetWindowLongPtrW(window, GWLP_USERDATA, 0);
    DestroyWindow(window);
    // Fails while another instance still has its window; the class then goes away with the process.
    UnregisterClassW(kClassName, GetModuleHandleW(nullptr));
    m_window = nullptr;
}

void GlobalHotkeys::setFlagEnabled(bool enabled)
{
    auto window = static_cast<HWND>(m_window);
    if (!window)
        return;
    if (!enabled) {
        if (m_flagRegistered)
            UnregisterHotKey(window, kFlagId);
        m_flagRegistered = false;
        setProblem(m_flagProblem, {});
        return;
    }
    if (m_flagRegistered)
        return;
    if (RegisterHotKey(window, kFlagId, kModifiers, '8')) {
        m_flagRegistered = true;
        setProblem(m_flagProblem, {});
    } else {
        setProblem(m_flagProblem, refusal(kFlagId, GetLastError()));
    }
}

#endif

#if defined(Q_OS_LINUX) && defined(REELBRIEF_HAVE_DBUS)

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusServiceWatcher>
#include <QDBusVariant>
#include <QGuiApplication>
#include <QWindow>

#include <utility>

struct PortalShortcutSpec {
    QString id;
    QVariantMap options;
};
Q_DECLARE_METATYPE(PortalShortcutSpec)

using PortalShortcutList = QList<PortalShortcutSpec>;
Q_DECLARE_METATYPE(PortalShortcutList)

QDBusArgument &operator<<(QDBusArgument &arg, const PortalShortcutSpec &spec)
{
    arg.beginStructure();
    arg << spec.id << spec.options;
    arg.endStructure();
    return arg;
}

const QDBusArgument &operator>>(const QDBusArgument &arg, PortalShortcutSpec &spec)
{
    arg.beginStructure();
    arg >> spec.id >> spec.options;
    arg.endStructure();
    return arg;
}

namespace {
constexpr auto kPortalService = "org.freedesktop.portal.Desktop";
constexpr auto kPortalPath = "/org/freedesktop/portal/desktop";
constexpr auto kPortalRegistry = "org.freedesktop.host.portal.Registry";
constexpr auto kPortalShortcuts = "org.freedesktop.portal.GlobalShortcuts";
constexpr auto kPortalRequest = "org.freedesktop.portal.Request";
constexpr auto kPortalSession = "org.freedesktop.portal.Session";
constexpr auto kBusName = "reelbrief-shortcuts";
constexpr auto kAppId = "com.reelbrief.app";

void ensureDBusTypesRegistered()
{
    static bool registered = false;
    if (registered)
        return;
    registered = true;
    qDBusRegisterMetaType<PortalShortcutSpec>();
    qDBusRegisterMetaType<PortalShortcutList>();
}

QList<QPair<QString, QVariantMap>> parseShortcutVariant(const QVariant &value)
{
    QList<QPair<QString, QVariantMap>> out;
    if (!value.canConvert<QDBusArgument>())
        return out;
    const QDBusArgument arg = value.value<QDBusArgument>();
    PortalShortcutList list;
    arg >> list;
    for (const PortalShortcutSpec &spec : std::as_const(list))
        out.append({spec.id, spec.options});
    return out;
}

QString portalStateName(PortalPhase phase)
{
    switch (phase) {
    case PortalPhase::Unavailable:     return u"unavailable"_s;
    case PortalPhase::Idle:            return u"idle"_s;
    case PortalPhase::Registering:
    case PortalPhase::CreatingSession:
    case PortalPhase::Listing:
    case PortalPhase::Binding:         return u"settingUp"_s;
    case PortalPhase::Ready:           return u"ready"_s;
    case PortalPhase::Declined:        return u"declined"_s;
    case PortalPhase::Manual:          return u"manual"_s;
    case PortalPhase::Error:           return u"error"_s;
    }
    return u"unavailable"_s;
}

bool isHyprlandSession()
{
    return qEnvironmentVariable("XDG_CURRENT_DESKTOP").split(u':').contains(u"Hyprland"_s, Qt::CaseInsensitive);
}

QString parentWindowHandle()
{
    return {};
}
} // namespace

class LinuxPortal : public QObject {
    Q_OBJECT
public:
    explicit LinuxPortal(GlobalHotkeys *owner) : QObject(owner), m_owner(owner)
    {
        ensureDBusTypesRegistered();
    }

    ~LinuxPortal() override
    {
        closeSession();
        if (m_connected) {
            QDBusConnection::disconnectFromBus(QLatin1String(kBusName));
            m_connected = false;
        }
    }

    PortalShortcutState state;

    void initialize(const QString &savedMode)
    {
        ++m_generation;
        m_savedMode = savedMode;
        if (savedMode == u"declined")
            state.phase = PortalPhase::Declined;
        else if (savedMode == u"manual")
            state.phase = PortalPhase::Manual;
        if (!ensureBus()) {
            state.portalAvailable = false;
            state.phase = PortalPhase::Unavailable;
            emit m_owner->shortcutsChanged();
            return;
        }
        registerAndProbe(savedMode == u"portal");
    }

    void setupShortcuts()
    {
        // Ignore clicks while a setup round-trip or bind dialog is already active.
        if (state.phase == PortalPhase::Registering || state.phase == PortalPhase::CreatingSession
            || state.phase == PortalPhase::Listing || state.phase == PortalPhase::Binding) {
            return;
        }
        m_savedMode = u"portal"_s;
        m_bindRequested = true;
        state.errorMessage.clear();
        if (!ensureBus()) {
            state.portalAvailable = false;
            state.phase = PortalPhase::Unavailable;
            emit m_owner->shortcutsChanged();
            return;
        }
        // Retry always starts a fresh session so bindAttemptedInSession is reset cleanly.
        if (!state.sessionHandle.isEmpty())
            closeSession(true);
        ++m_generation;
        if (!state.registryRegistered) {
            registerAndProbe(true);
            return;
        }
        if (!state.portalAvailable) {
            probeVersion(true);
            return;
        }
        callCreateSession();
    }

    void configureShortcuts()
    {
        if (!m_connected || !state.portalAvailable || state.portalVersion < 2 || state.sessionHandle.isEmpty()) {
            setupShortcuts();
            return;
        }
        auto bus = QDBusConnection(QLatin1String(kBusName));
        QDBusMessage call = QDBusMessage::createMethodCall(kPortalService, kPortalPath, kPortalShortcuts, u"ConfigureShortcuts"_s);
        call << QDBusObjectPath(state.sessionHandle) << parentWindowHandle() << QVariantMap{};
        auto *w = new QDBusPendingCallWatcher(bus.asyncCall(call), this);
        connect(w, &QDBusPendingCallWatcher::finished, w, &QObject::deleteLater);
    }

    void disable(const QString &reason)
    {
        ++m_generation;
        m_bindRequested = false;
        m_savedMode = reason;
        closeSession(true);
        state.phase = reason == u"manual" ? PortalPhase::Manual : PortalPhase::Declined;
        state.errorMessage.clear();
        emit m_owner->shortcutsChanged();
    }

    void closeSession(bool sendCloseCall = true)
    {
        ++m_generation;
        if (!m_connected)
            return;
        auto bus = QDBusConnection(QLatin1String(kBusName));
        disconnectPendingRequest();
        if (!state.sessionHandle.isEmpty()) {
            const QString handle = state.sessionHandle;
            bus.disconnect(kPortalService, kPortalPath, kPortalShortcuts, u"Activated"_s, this,
                           SLOT(onActivated(QDBusObjectPath,QString,qulonglong,QVariantMap)));
            bus.disconnect(kPortalService, kPortalPath, kPortalShortcuts, u"Deactivated"_s, this,
                           SLOT(onDeactivated(QDBusObjectPath,QString,qulonglong,QVariantMap)));
            bus.disconnect(kPortalService, kPortalPath, kPortalShortcuts, u"ShortcutsChanged"_s, this,
                           SLOT(onShortcutsChanged(QDBusObjectPath,PortalShortcutList)));
            bus.disconnect(kPortalService, handle, kPortalSession, u"Closed"_s, this,
                           SLOT(onSessionClosed(QVariantMap)));
            if (sendCloseCall) {
                QDBusMessage close = QDBusMessage::createMethodCall(kPortalService, handle, kPortalSession, u"Close"_s);
                bus.asyncCall(close);
            }
            state.sessionHandle.clear();
        }
        state.heldIds.clear();
        state.heldSinceMs.clear();
        state.bindAttemptedInSession = false;
    }

private slots:
    void onPortalOwnerChanged(const QString &, const QString &oldOwner, const QString &newOwner)
    {
        if (oldOwner == newOwner)
            return;
        if (oldOwner.isEmpty()) {
            // Ignore the initial appearance (e.g., D-Bus activation caused by our own Register call),
            // but do re-register after a real stop-then-start restart (:1.old -> "" -> :1.new).
            if (!m_sawPortalDisconnect || newOwner.isEmpty())
                return;
            m_sawPortalDisconnect = false;
            registerAndProbe(m_savedMode == u"portal");
            return;
        }
        m_sawPortalDisconnect = newOwner.isEmpty();
        closeSession(false); // old owner is already gone — never activate it with Session.Close
        state.resetForPortalRestart();
        emit m_owner->assignmentInvalidated();
        emit m_owner->shortcutsChanged();
        if (!newOwner.isEmpty())
            registerAndProbe(m_savedMode == u"portal");
    }

    void onRequestResponse(uint code, const QVariantMap &results)
    {
        if (m_pendingGeneration != m_generation) {
            disconnectPendingRequest();
            return;
        }
        const PendingOp op = std::exchange(m_pendingOp, PendingOp::None);
        disconnectPendingRequest();
        switch (op) {
        case PendingOp::CreateSession:
            if (code == 0) {
                const QString handle = results.value(u"session_handle"_s).toString();
                if (!handle.isEmpty()) {
                    state.sessionHandle = handle;
                    subscribeSessionSignals(handle);
                    callListShortcuts();
                    return;
                }
            }
            if (code == 1) {
                state.phase = PortalPhase::Declined;
                state.errorMessage.clear();
            } else {
                state.phase = PortalPhase::Error;
                state.errorMessage = u"Desktop shortcut setup didn't complete. You can try again or use the panel buttons."_s;
            }
            emit m_owner->shortcutsChanged();
            break;
        case PendingOp::ListShortcuts: {
            const auto shortcuts = parseShortcutVariant(results.value(u"shortcuts"_s));
            const bool isHyprV1 = isHyprlandSession() && state.portalVersion == 1;
            // Both Hyprland v1 and GNOME v2 return empty lists on fresh sessions, so bind once per session in portal mode.
            const bool allowBind = m_bindRequested || (m_savedMode == u"portal");
            if (state.applyListResponse(code, shortcuts, isHyprV1, allowBind)) {
                callBindShortcuts();
                return;
            }
            m_bindRequested = false;
            emit m_owner->shortcutsChanged();
            break;
        }
        case PendingOp::BindShortcuts: {
            const auto shortcuts = parseShortcutVariant(results.value(u"shortcuts"_s));
            state.applyBindResponse(code, shortcuts);
            m_bindRequested = false;
            emit m_owner->shortcutsChanged();
            break;
        }
        case PendingOp::None:
            break;
        }
    }

    void onActivated(const QDBusObjectPath &session, const QString &id, qulonglong, const QVariantMap &)
    {
        const QString fired = state.handleActivated(session.path(), id);
        if (fired == u"toggle")
            emit m_owner->toggleRequested();
        else if (fired == u"flag")
            emit m_owner->flagRequested();
    }

    void onDeactivated(const QDBusObjectPath &session, const QString &id, qulonglong, const QVariantMap &)
    {
        state.handleDeactivated(session.path(), id);
    }

    void onShortcutsChanged(const QDBusObjectPath &session, const PortalShortcutList &list)
    {
        QList<QPair<QString, QVariantMap>> parsed;
        for (const PortalShortcutSpec &spec : std::as_const(list))
            parsed.append({spec.id, spec.options});
        state.applyShortcutsChanged(session.path(), parsed);
        emit m_owner->assignmentInvalidated();
        emit m_owner->shortcutsChanged();
    }

    void onSessionClosed(const QVariantMap &)
    {
        state.sessionHandle.clear();
        state.heldIds.clear();
        state.heldSinceMs.clear();
        state.bindAttemptedInSession = false;
        state.toggleBinding = {};
        state.flagBinding = {};
        state.phase = PortalPhase::Idle;
        emit m_owner->assignmentInvalidated();
        emit m_owner->shortcutsChanged();
    }

private:
    enum class PendingOp { None, CreateSession, ListShortcuts, BindShortcuts };

    bool ensureBus()
    {
        if (m_connected)
            return QDBusConnection(QLatin1String(kBusName)).isConnected();
        QDBusConnection bus = QDBusConnection::connectToBus(QDBusConnection::SessionBus, QLatin1String(kBusName));
        if (!bus.isConnected())
            return false;
        m_connected = true;
        if (!m_watcher) {
            m_watcher = new QDBusServiceWatcher(QLatin1String(kPortalService), bus,
                                                QDBusServiceWatcher::WatchForOwnerChange, this);
            connect(m_watcher, &QDBusServiceWatcher::serviceOwnerChanged, this, &LinuxPortal::onPortalOwnerChanged);
        }
        return true;
    }

    QString nextToken(const QString &prefix)
    {
        return u"reelbrief_%1_%2"_s.arg(prefix).arg(++m_tokenCounter);
    }

    QString requestPathFor(const QString &token) const
    {
        QString sender = QDBusConnection(QLatin1String(kBusName)).baseService();
        if (sender.startsWith(u':'))
            sender.remove(0, 1);
        sender.replace(u'.', u'_');
        return u"/org/freedesktop/portal/desktop/request/%1/%2"_s.arg(sender, token);
    }

    void subscribeRequest(const QString &path, PendingOp op)
    {
        disconnectPendingRequest();
        m_pendingRequestPath = path;
        m_pendingOp = op;
        m_pendingGeneration = m_generation;
        QDBusConnection(QLatin1String(kBusName)).connect(
            kPortalService, path, kPortalRequest, u"Response"_s,
            this, SLOT(onRequestResponse(uint,QVariantMap)));
    }

    void disconnectPendingRequest()
    {
        if (m_pendingRequestPath.isEmpty())
            return;
        QDBusConnection(QLatin1String(kBusName)).disconnect(
            kPortalService, m_pendingRequestPath, kPortalRequest, u"Response"_s,
            this, SLOT(onRequestResponse(uint,QVariantMap)));
        m_pendingRequestPath.clear();
        m_pendingOp = PendingOp::None;
    }

    void subscribeSessionSignals(const QString &handle)
    {
        auto bus = QDBusConnection(QLatin1String(kBusName));
        bus.connect(kPortalService, kPortalPath, kPortalShortcuts, u"Activated"_s, this,
                    SLOT(onActivated(QDBusObjectPath,QString,qulonglong,QVariantMap)));
        bus.connect(kPortalService, kPortalPath, kPortalShortcuts, u"Deactivated"_s, this,
                    SLOT(onDeactivated(QDBusObjectPath,QString,qulonglong,QVariantMap)));
        bus.connect(kPortalService, kPortalPath, kPortalShortcuts, u"ShortcutsChanged"_s, this,
                    SLOT(onShortcutsChanged(QDBusObjectPath,PortalShortcutList)));
        bus.connect(kPortalService, handle, kPortalSession, u"Closed"_s, this,
                    SLOT(onSessionClosed(QVariantMap)));
    }

    void registerAndProbe(bool autoStartSession)
    {
        if (!m_connected)
            return;
        const quint64 gen = m_generation;
        state.phase = PortalPhase::Registering;
        auto bus = QDBusConnection(QLatin1String(kBusName));
        // Registry.Register MUST be the first portal call on this dedicated connection.
        QDBusMessage reg = QDBusMessage::createMethodCall(kPortalService, kPortalPath, kPortalRegistry, u"Register"_s);
        reg << QString::fromLatin1(kAppId) << QVariantMap{};
        auto *w = new QDBusPendingCallWatcher(bus.asyncCall(reg), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen, autoStartSession](QDBusPendingCallWatcher *watcher) {
            watcher->deleteLater();
            if (gen != m_generation)
                return;
            // Even AlreadyRegistered / UnknownMethod / UnknownInterface is fine on older portals.
            state.registryRegistered = true;
            probeVersion(autoStartSession);
        });
    }

    void probeVersion(bool autoStartSession)
    {
        const quint64 gen = m_generation;
        auto bus = QDBusConnection(QLatin1String(kBusName));
        QDBusMessage get = QDBusMessage::createMethodCall(
            kPortalService, kPortalPath, u"org.freedesktop.DBus.Properties"_s, u"Get"_s);
        get << QString::fromLatin1(kPortalShortcuts) << u"version"_s;
        auto *w = new QDBusPendingCallWatcher(bus.asyncCall(get), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen, autoStartSession](QDBusPendingCallWatcher *watcher) {
            const QDBusPendingReply<QDBusVariant> reply = *watcher;
            watcher->deleteLater();
            if (gen != m_generation)
                return;
            if (!reply.isValid()) {
                state.portalAvailable = false;
                state.portalVersion = 0;
                state.phase = PortalPhase::Unavailable;
                emit m_owner->shortcutsChanged();
                return;
            }
            state.portalAvailable = true;
            state.portalVersion = reply.value().variant().toUInt();
            if (autoStartSession) {
                callCreateSession();
            } else {
                if (m_savedMode == u"declined")
                    state.phase = PortalPhase::Declined;
                else if (m_savedMode == u"manual")
                    state.phase = PortalPhase::Manual;
                else
                    state.phase = PortalPhase::Idle;
                emit m_owner->shortcutsChanged();
            }
        });
    }

    void callCreateSession()
    {
        const quint64 gen = m_generation;
        const QString reqToken = nextToken(u"cs"_s);
        const QString sessToken = nextToken(u"sess"_s);
        subscribeRequest(requestPathFor(reqToken), PendingOp::CreateSession);
        state.phase = PortalPhase::CreatingSession;
        emit m_owner->shortcutsChanged();

        QVariantMap opts;
        opts.insert(u"handle_token"_s, reqToken);
        opts.insert(u"session_handle_token"_s, sessToken);
        QDBusMessage call = QDBusMessage::createMethodCall(kPortalService, kPortalPath, kPortalShortcuts, u"CreateSession"_s);
        call << opts;
        auto *w = new QDBusPendingCallWatcher(QDBusConnection(QLatin1String(kBusName)).asyncCall(call), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen](QDBusPendingCallWatcher *watcher) {
            const bool err = watcher->isError();
            watcher->deleteLater();
            if (gen != m_generation)
                return;
            if (err) {
                disconnectPendingRequest();
                state.phase = PortalPhase::Error;
                state.errorMessage = u"Desktop shortcut setup didn't complete. You can try again or use the panel buttons."_s;
                emit m_owner->shortcutsChanged();
            }
        });
    }

    void callListShortcuts()
    {
        const quint64 gen = m_generation;
        const QString reqToken = nextToken(u"ls"_s);
        subscribeRequest(requestPathFor(reqToken), PendingOp::ListShortcuts);
        state.phase = PortalPhase::Listing;
        QVariantMap opts;
        opts.insert(u"handle_token"_s, reqToken);
        QDBusMessage call = QDBusMessage::createMethodCall(kPortalService, kPortalPath, kPortalShortcuts, u"ListShortcuts"_s);
        call << QDBusObjectPath(state.sessionHandle) << opts;
        auto *w = new QDBusPendingCallWatcher(QDBusConnection(QLatin1String(kBusName)).asyncCall(call), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen](QDBusPendingCallWatcher *watcher) {
            const bool err = watcher->isError();
            watcher->deleteLater();
            if (gen != m_generation)
                return;
            if (err) {
                disconnectPendingRequest();
                state.phase = PortalPhase::Error;
                emit m_owner->shortcutsChanged();
            }
        });
    }

    void callBindShortcuts()
    {
        const quint64 gen = m_generation;
        const QString reqToken = nextToken(u"bs"_s);
        subscribeRequest(requestPathFor(reqToken), PendingOp::BindShortcuts);
        state.phase = PortalPhase::Binding;
        PortalShortcutList specs;
        specs.append({u"toggle"_s, {{u"description"_s, u"Start and stop recording"_s}, {u"preferred_trigger"_s, u"CTRL+SHIFT+9"_s}}});
        specs.append({u"flag"_s, {{u"description"_s, u"Flag a problem while recording"_s}, {u"preferred_trigger"_s, u"CTRL+SHIFT+8"_s}}});
        QVariantMap opts;
        opts.insert(u"handle_token"_s, reqToken);
        QDBusMessage call = QDBusMessage::createMethodCall(kPortalService, kPortalPath, kPortalShortcuts, u"BindShortcuts"_s);
        call << QDBusObjectPath(state.sessionHandle) << QVariant::fromValue(specs) << parentWindowHandle() << opts;
        auto *w = new QDBusPendingCallWatcher(QDBusConnection(QLatin1String(kBusName)).asyncCall(call), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen](QDBusPendingCallWatcher *watcher) {
            const bool err = watcher->isError();
            watcher->deleteLater();
            if (gen != m_generation)
                return;
            if (err) {
                disconnectPendingRequest();
                state.phase = PortalPhase::Error;
                emit m_owner->shortcutsChanged();
            }
        });
    }

    GlobalHotkeys *m_owner;
    QDBusServiceWatcher *m_watcher = nullptr;
    QString m_savedMode;
    QString m_pendingRequestPath;
    PendingOp m_pendingOp = PendingOp::None;
    bool m_connected = false;
    bool m_bindRequested = false;
    bool m_sawPortalDisconnect = false;
    quint64 m_tokenCounter = 0;
    quint64 m_generation = 0;
    quint64 m_pendingGeneration = 0;
};

GlobalHotkeys::GlobalHotkeys(QObject *parent) : QObject(parent), m_portal(new LinuxPortal(this)) {}
GlobalHotkeys::~GlobalHotkeys() { delete m_portal; m_portal = nullptr; }

void GlobalHotkeys::setFlagEnabled(bool) {}

bool GlobalHotkeys::portalAvailable() const { return static_cast<LinuxPortal *>(m_portal)->state.portalAvailable; }
uint GlobalHotkeys::portalVersion() const { return static_cast<LinuxPortal *>(m_portal)->state.portalVersion; }
QString GlobalHotkeys::portalState() const { return portalStateName(static_cast<LinuxPortal *>(m_portal)->state.phase); }
QString GlobalHotkeys::recordTrigger() const { return static_cast<LinuxPortal *>(m_portal)->state.toggleBinding.triggerDescription; }
QString GlobalHotkeys::flagTrigger() const { return static_cast<LinuxPortal *>(m_portal)->state.flagBinding.triggerDescription; }
QString GlobalHotkeys::recordStatus() const { return static_cast<LinuxPortal *>(m_portal)->state.toggleBinding.status; }
QString GlobalHotkeys::flagStatus() const { return static_cast<LinuxPortal *>(m_portal)->state.flagBinding.status; }
bool GlobalHotkeys::recordBound() const { return static_cast<LinuxPortal *>(m_portal)->state.toggleBinding.bound; }
bool GlobalHotkeys::flagBound() const { return static_cast<LinuxPortal *>(m_portal)->state.flagBinding.bound; }

void GlobalHotkeys::initialize(const QString &savedMode) { static_cast<LinuxPortal *>(m_portal)->initialize(savedMode); }
void GlobalHotkeys::setupShortcuts() { static_cast<LinuxPortal *>(m_portal)->setupShortcuts(); }
void GlobalHotkeys::configureShortcuts() { static_cast<LinuxPortal *>(m_portal)->configureShortcuts(); }
void GlobalHotkeys::disablePortalShortcuts(const QString &reason) { static_cast<LinuxPortal *>(m_portal)->disable(reason); }
void GlobalHotkeys::closeSession() { static_cast<LinuxPortal *>(m_portal)->closeSession(); }

#else // Windows (methods above handle Win32) or non-DBus Unix/macOS

#ifndef Q_OS_WIN
GlobalHotkeys::GlobalHotkeys(QObject *parent) : QObject(parent) {}
GlobalHotkeys::~GlobalHotkeys() = default;
void GlobalHotkeys::setFlagEnabled(bool) {}
#endif

bool GlobalHotkeys::portalAvailable() const { return false; }
uint GlobalHotkeys::portalVersion() const { return 0; }
QString GlobalHotkeys::portalState() const { return u"unavailable"_s; }
QString GlobalHotkeys::recordTrigger() const { return {}; }
QString GlobalHotkeys::flagTrigger() const { return {}; }
QString GlobalHotkeys::recordStatus() const { return {}; }
QString GlobalHotkeys::flagStatus() const { return {}; }
bool GlobalHotkeys::recordBound() const { return false; }
bool GlobalHotkeys::flagBound() const { return false; }
void GlobalHotkeys::initialize(const QString &) {}
void GlobalHotkeys::setupShortcuts() {}
void GlobalHotkeys::configureShortcuts() {}
void GlobalHotkeys::disablePortalShortcuts(const QString &) {}
void GlobalHotkeys::closeSession() {}

#endif

bool GlobalHotkeys::available() const
{
    return m_toggleRegistered;
}

QString GlobalHotkeys::problem() const
{
    return m_toggleProblem.isEmpty() ? m_flagProblem : m_toggleProblem;
}

void GlobalHotkeys::setProblem(QString &slot, const QString &text)
{
    if (slot == text)
        return;
    slot = text;
    emit problemChanged();
}

#if defined(Q_OS_LINUX) && defined(REELBRIEF_HAVE_DBUS)
#include "hotkeys.moc"
#endif
