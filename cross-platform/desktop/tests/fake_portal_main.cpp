// Standalone fake org.freedesktop.portal.Desktop server for private dbus-daemon integration tests.
// Implements Registry, GlobalShortcuts, ScreenCast, Session, and a private com.reelbrief.FakePortalControl
// interface so portal_dbus_tests can exercise real QtDBus wire calls without touching the user's session bus.
#include <QCoreApplication>
#include <QDBusAbstractAdaptor>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusContext>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusUnixFileDescriptor>
#include <QTextStream>
#include <QTimer>
#include <QVariantMap>

#include <sys/socket.h>
#include <unistd.h>

using namespace Qt::StringLiterals;

struct FakeShortcutSpec {
    QString id;
    QVariantMap options;
};
Q_DECLARE_METATYPE(FakeShortcutSpec)

using FakeShortcutList = QList<FakeShortcutSpec>;
Q_DECLARE_METATYPE(FakeShortcutList)

QDBusArgument &operator<<(QDBusArgument &arg, const FakeShortcutSpec &spec)
{
    arg.beginStructure();
    arg << spec.id << spec.options;
    arg.endStructure();
    return arg;
}

const QDBusArgument &operator>>(const QDBusArgument &arg, FakeShortcutSpec &spec)
{
    arg.beginStructure();
    arg >> spec.id >> spec.options;
    arg.endStructure();
    return arg;
}

struct FakePortalSize {
    qint32 width = 0;
    qint32 height = 0;
};
Q_DECLARE_METATYPE(FakePortalSize)

QDBusArgument &operator<<(QDBusArgument &arg, const FakePortalSize &sz)
{
    arg.beginStructure();
    arg << sz.width << sz.height;
    arg.endStructure();
    return arg;
}

const QDBusArgument &operator>>(const QDBusArgument &arg, FakePortalSize &sz)
{
    arg.beginStructure();
    arg >> sz.width >> sz.height;
    arg.endStructure();
    return arg;
}

struct FakeStreamSpec {
    quint32 nodeId = 0;
    QVariantMap props;
};
Q_DECLARE_METATYPE(FakeStreamSpec)

using FakeStreamList = QList<FakeStreamSpec>;
Q_DECLARE_METATYPE(FakeStreamList)

QDBusArgument &operator<<(QDBusArgument &arg, const FakeStreamSpec &stream)
{
    arg.beginStructure();
    arg << stream.nodeId << stream.props;
    arg.endStructure();
    return arg;
}

const QDBusArgument &operator>>(const QDBusArgument &arg, FakeStreamSpec &stream)
{
    arg.beginStructure();
    arg >> stream.nodeId >> stream.props;
    arg.endStructure();
    return arg;
}

namespace {
constexpr auto kPortalService = "org.freedesktop.portal.Desktop";
constexpr auto kPortalPath = "/org/freedesktop/portal/desktop";
constexpr auto kControlService = "com.reelbrief.FakePortalControl";
constexpr auto kControlPath = "/com/reelbrief/FakePortalControl";

QString senderSegment(const QString &sender)
{
    QString s = sender;
    if (s.startsWith(u':'))
        s.remove(0, 1);
    s.replace(u'.', u'_');
    return s;
}

void emitRequestResponse(const QString &requestPath, uint code, const QVariantMap &results)
{
    QTimer::singleShot(0, qApp, [requestPath, code, results] {
        QDBusMessage sig = QDBusMessage::createSignal(
            requestPath, u"org.freedesktop.portal.Request"_s, u"Response"_s);
        sig << code << results;
        QDBusConnection::sessionBus().send(sig);
    });
}
} // namespace

class FakePortalState;

class FakeSessionObject : public QObject {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.portal.Session")
public:
    FakeSessionObject(FakePortalState *state, const QString &path, const QString &kind, QObject *parent = nullptr);

public slots:
    void Close();

private:
    FakePortalState *m_state;
    QString m_path;
    QString m_kind;
};

class FakePortalState : public QObject {
    Q_OBJECT
public:
    explicit FakePortalState(QObject *parent = nullptr) : QObject(parent) {}

    QString preset = u"hyprland_v1"_s;
    bool declineBind = false;
    uint shortcutsVersion = 1;
    QString screenCastMode = u"window_ok"_s;
    uint availableSourceTypes = 7;
    QStringList calls;
    QString lastGlobalSession;
    QString lastScreenCastSession;
    quint64 sessionSeq = 0;

    void logCall(const QString &entry) { calls.append(entry); }

    QString createSession(const QString &kind)
    {
        const QString path = u"/org/freedesktop/portal/desktop/session/fake/%1_%2"_s
                                 .arg(kind)
                                 .arg(++sessionSeq);
        auto *obj = new FakeSessionObject(this, path, kind, this);
        QDBusConnection::sessionBus().registerObject(
            path, obj, QDBusConnection::ExportAllSlots | QDBusConnection::ExportAllContents);
        if (kind == u"gs")
            lastGlobalSession = path;
        else
            lastScreenCastSession = path;
        return path;
    }

    void closeSessionPath(const QString &path, bool emitSignal)
    {
        if (path.isEmpty())
            return;
        if (emitSignal) {
            QDBusMessage sig = QDBusMessage::createSignal(
                path, u"org.freedesktop.portal.Session"_s, u"Closed"_s);
            sig << QVariantMap{};
            QDBusConnection::sessionBus().send(sig);
        }
        QDBusConnection::sessionBus().unregisterObject(path);
        if (lastGlobalSession == path)
            lastGlobalSession.clear();
        if (lastScreenCastSession == path)
            lastScreenCastSession.clear();
    }
};

FakeSessionObject::FakeSessionObject(FakePortalState *state, const QString &path, const QString &kind, QObject *parent)
    : QObject(parent), m_state(state), m_path(path), m_kind(kind)
{
}

void FakeSessionObject::Close()
{
    m_state->logCall(u"Session.Close:%1"_s.arg(m_kind));
    m_state->closeSessionPath(m_path, false);
}

class RegistryAdaptor : public QDBusAbstractAdaptor {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.host.portal.Registry")
public:
    RegistryAdaptor(FakePortalState *state, QObject *parent)
        : QDBusAbstractAdaptor(parent), m_state(state) {}

public slots:
    void Register(const QString &appId, const QVariantMap &)
    {
        m_state->logCall(u"Registry.Register:%1"_s.arg(appId));
    }

private:
    FakePortalState *m_state;
};

class GlobalShortcutsAdaptor : public QDBusAbstractAdaptor {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.portal.GlobalShortcuts")
    Q_PROPERTY(uint version READ version)
public:
    GlobalShortcutsAdaptor(FakePortalState *state, QDBusContext *ctx, QObject *parent)
        : QDBusAbstractAdaptor(parent), m_state(state), m_ctx(ctx) {}

    uint version() const { return m_state->shortcutsVersion; }

public slots:
    QDBusObjectPath CreateSession(const QVariantMap &options)
    {
        m_state->logCall(u"GlobalShortcuts.CreateSession"_s);
        const QString reqToken = options.value(u"handle_token"_s).toString();
        const QString reqPath = u"/org/freedesktop/portal/desktop/request/%1/%2"_s
                                    .arg(senderSegment(m_ctx->message().service()), reqToken);
        const QString sessPath = m_state->createSession(u"gs"_s);
        emitRequestResponse(reqPath, 0, {{u"session_handle"_s, sessPath}});
        return QDBusObjectPath(reqPath);
    }

    QDBusObjectPath ListShortcuts(const QDBusObjectPath &, const QVariantMap &options)
    {
        m_state->logCall(u"GlobalShortcuts.ListShortcuts"_s);
        const QString reqToken = options.value(u"handle_token"_s).toString();
        const QString reqPath = u"/org/freedesktop/portal/desktop/request/%1/%2"_s
                                    .arg(senderSegment(m_ctx->message().service()), reqToken);
        FakeShortcutList list;
        if (m_state->preset == u"kde_v2") {
            list.append({u"toggle"_s, {{u"trigger_description"_s, u"CTRL+SHIFT+9"_s}}});
            list.append({u"flag"_s, {{u"trigger_description"_s, u"CTRL+SHIFT+8"_s}}});
        }
        emitRequestResponse(reqPath, 0, {{u"shortcuts"_s, QVariant::fromValue(list)}});
        return QDBusObjectPath(reqPath);
    }

    QDBusObjectPath BindShortcuts(const QDBusObjectPath &, const FakeShortcutList &shortcuts,
                                  const QString &, const QVariantMap &options)
    {
        m_state->logCall(u"GlobalShortcuts.BindShortcuts"_s);
        const QString reqToken = options.value(u"handle_token"_s).toString();
        const QString reqPath = u"/org/freedesktop/portal/desktop/request/%1/%2"_s
                                    .arg(senderSegment(m_ctx->message().service()), reqToken);
        if (m_state->declineBind) {
            emitRequestResponse(reqPath, 1, {});
            return QDBusObjectPath(reqPath);
        }
        FakeShortcutList bound;
        for (const FakeShortcutSpec &spec : shortcuts) {
            QString trigger;
            if (m_state->preset != u"hyprland_v1")
                trigger = spec.options.value(u"preferred_trigger"_s).toString();
            bound.append({spec.id, {{u"trigger_description"_s, trigger}}});
        }
        emitRequestResponse(reqPath, 0, {{u"shortcuts"_s, QVariant::fromValue(bound)}});
        return QDBusObjectPath(reqPath);
    }

    void ConfigureShortcuts(const QDBusObjectPath &, const QString &, const QVariantMap &)
    {
        m_state->logCall(u"GlobalShortcuts.ConfigureShortcuts"_s);
    }

signals:
    void Activated(const QDBusObjectPath &session, const QString &id, qulonglong timestamp, const QVariantMap &options);
    void Deactivated(const QDBusObjectPath &session, const QString &id, qulonglong timestamp, const QVariantMap &options);
    void ShortcutsChanged(const QDBusObjectPath &session, const FakeShortcutList &shortcuts);

private:
    FakePortalState *m_state;
    QDBusContext *m_ctx;
};

class ScreenCastAdaptor : public QDBusAbstractAdaptor {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.portal.ScreenCast")
    Q_PROPERTY(uint version READ version)
    Q_PROPERTY(uint AvailableSourceTypes READ availableSourceTypes)
    Q_PROPERTY(uint AvailableCursorModes READ availableCursorModes)
public:
    ScreenCastAdaptor(FakePortalState *state, QDBusContext *ctx, QObject *parent)
        : QDBusAbstractAdaptor(parent), m_state(state), m_ctx(ctx) {}

    uint version() const { return 4; }
    uint availableSourceTypes() const { return m_state->availableSourceTypes; }
    uint availableCursorModes() const { return 3; }

public slots:
    QDBusObjectPath CreateSession(const QVariantMap &options)
    {
        m_state->logCall(u"ScreenCast.CreateSession"_s);
        const QString reqToken = options.value(u"handle_token"_s).toString();
        const QString reqPath = u"/org/freedesktop/portal/desktop/request/%1/%2"_s
                                    .arg(senderSegment(m_ctx->message().service()), reqToken);
        const QString sessPath = m_state->createSession(u"sc"_s);
        emitRequestResponse(reqPath, 0, {{u"session_handle"_s, sessPath}});
        return QDBusObjectPath(reqPath);
    }

    QDBusObjectPath SelectSources(const QDBusObjectPath &, const QVariantMap &options)
    {
        m_state->logCall(u"ScreenCast.SelectSources:types=%1,multiple=%2,persist=%3"_s
                             .arg(options.value(u"types"_s).toUInt())
                             .arg(options.value(u"multiple"_s).toBool() ? 1 : 0)
                             .arg(options.value(u"persist_mode"_s).toUInt()));
        const QString reqToken = options.value(u"handle_token"_s).toString();
        const QString reqPath = u"/org/freedesktop/portal/desktop/request/%1/%2"_s
                                    .arg(senderSegment(m_ctx->message().service()), reqToken);
        emitRequestResponse(reqPath, 0, {});
        return QDBusObjectPath(reqPath);
    }

    QDBusObjectPath Start(const QDBusObjectPath &, const QString &, const QVariantMap &options)
    {
        m_state->logCall(u"ScreenCast.Start"_s);
        const QString reqToken = options.value(u"handle_token"_s).toString();
        const QString reqPath = u"/org/freedesktop/portal/desktop/request/%1/%2"_s
                                    .arg(senderSegment(m_ctx->message().service()), reqToken);
        if (m_state->screenCastMode == u"user_cancel") {
            emitRequestResponse(reqPath, 1, {});
            return QDBusObjectPath(reqPath);
        }
        FakeStreamList streams;
        if (m_state->screenCastMode == u"window_ok") {
            streams.append({42u, {
                {u"source_type"_s, 2u},
                {u"size"_s, QVariant::fromValue(FakePortalSize{1280, 720})},
                {u"mapping_id"_s, u"win-1"_s},
            }});
        } else if (m_state->screenCastMode == u"monitor_rejected") {
            streams.append({42u, {
                {u"source_type"_s, 1u},
                {u"size"_s, QVariant::fromValue(FakePortalSize{1920, 1080})},
            }});
        } else if (m_state->screenCastMode == u"missing_type") {
            streams.append({42u, {
                {u"size"_s, QVariant::fromValue(FakePortalSize{1280, 720})},
            }});
        }
        emitRequestResponse(reqPath, 0, {{u"streams"_s, QVariant::fromValue(streams)}});
        return QDBusObjectPath(reqPath);
    }

    QDBusUnixFileDescriptor OpenPipeWireRemote(const QDBusObjectPath &, const QVariantMap &)
    {
        m_state->logCall(u"ScreenCast.OpenPipeWireRemote"_s);
        int fds[2] = {-1, -1};
        if (::socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) != 0)
            return {};
        QDBusUnixFileDescriptor wrapped(fds[0]);
        ::close(fds[0]);
        ::close(fds[1]);
        return wrapped;
    }

private:
    FakePortalState *m_state;
    QDBusContext *m_ctx;
};

class PortalHostObject : public QObject, public QDBusContext {
    Q_OBJECT
public:
    explicit PortalHostObject(FakePortalState *state, QObject *parent = nullptr)
        : QObject(parent)
    {
        new RegistryAdaptor(state, this);
        new GlobalShortcutsAdaptor(state, this, this);
        new ScreenCastAdaptor(state, this, this);
    }
};

class ControlObject : public QObject {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "com.reelbrief.FakePortalControl")
public:
    explicit ControlObject(FakePortalState *state, QObject *parent = nullptr)
        : QObject(parent), m_state(state) {}

public slots:
    void configure(const QString &preset, bool declineBind)
    {
        m_state->preset = preset;
        m_state->declineBind = declineBind;
        m_state->shortcutsVersion = (preset == u"hyprland_v1") ? 1u : 2u;
    }

    void setScreenCastPreset(const QString &mode, uint availableSourceTypes)
    {
        m_state->screenCastMode = mode;
        m_state->availableSourceTypes = availableSourceTypes;
    }

    QStringList callLog() const { return m_state->calls; }
    void clearLog() { m_state->calls.clear(); }

    void triggerActivated(const QString &id)
    {
        if (m_state->lastGlobalSession.isEmpty())
            return;
        QDBusMessage sig = QDBusMessage::createSignal(
            QLatin1String(kPortalPath), u"org.freedesktop.portal.GlobalShortcuts"_s, u"Activated"_s);
        sig << QDBusObjectPath(m_state->lastGlobalSession) << id << qulonglong(1) << QVariantMap{};
        QDBusConnection::sessionBus().send(sig);
    }

    void triggerDeactivated(const QString &id)
    {
        if (m_state->lastGlobalSession.isEmpty())
            return;
        QDBusMessage sig = QDBusMessage::createSignal(
            QLatin1String(kPortalPath), u"org.freedesktop.portal.GlobalShortcuts"_s, u"Deactivated"_s);
        sig << QDBusObjectPath(m_state->lastGlobalSession) << id << qulonglong(2) << QVariantMap{};
        QDBusConnection::sessionBus().send(sig);
    }

    void emitShortcutsChanged(const QString &toggleTrigger, const QString &flagTrigger)
    {
        if (m_state->lastGlobalSession.isEmpty())
            return;
        FakeShortcutList list;
        list.append({u"toggle"_s, {{u"trigger_description"_s, toggleTrigger}}});
        list.append({u"flag"_s, {{u"trigger_description"_s, flagTrigger}}});
        QDBusMessage sig = QDBusMessage::createSignal(
            QLatin1String(kPortalPath), u"org.freedesktop.portal.GlobalShortcuts"_s, u"ShortcutsChanged"_s);
        sig << QDBusObjectPath(m_state->lastGlobalSession) << QVariant::fromValue(list);
        QDBusConnection::sessionBus().send(sig);
    }

    void closeLastGlobalSession()
    {
        m_state->closeSessionPath(m_state->lastGlobalSession, true);
    }

    void closeLastScreenCastSession()
    {
        m_state->closeSessionPath(m_state->lastScreenCastSession, true);
    }

    void dropAndReacquireName(int delayMs)
    {
        auto bus = QDBusConnection::sessionBus();
        bus.unregisterService(QLatin1String(kPortalService));
        QTimer::singleShot(qMax(10, delayMs), this, [] {
            QDBusConnection::sessionBus().registerService(QLatin1String(kPortalService));
        });
    }

    void quit()
    {
        QTimer::singleShot(0, qApp, &QCoreApplication::quit);
    }

private:
    FakePortalState *m_state;
};

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    qDBusRegisterMetaType<FakeShortcutSpec>();
    qDBusRegisterMetaType<FakeShortcutList>();
    qDBusRegisterMetaType<FakePortalSize>();
    qDBusRegisterMetaType<FakeStreamSpec>();
    qDBusRegisterMetaType<FakeStreamList>();

    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected())
        return 1;

    FakePortalState state;
    PortalHostObject portal(&state);
    ControlObject control(&state);

    if (!bus.registerObject(QLatin1String(kPortalPath), &portal))
        return 2;
    if (!bus.registerService(QLatin1String(kPortalService)))
        return 3;
    if (!bus.registerObject(QLatin1String(kControlPath), &control, QDBusConnection::ExportAllSlots))
        return 4;
    if (!bus.registerService(QLatin1String(kControlService)))
        return 5;

    // Signal readiness to the parent test harness.
    QTextStream(stdout) << "READY\n" << Qt::flush;
    return app.exec();
}

#include "fake_portal_main.moc"
