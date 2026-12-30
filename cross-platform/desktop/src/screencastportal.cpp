#include "screencastportal.h"

using namespace Qt::StringLiterals;

WindowSelectionResult validateWindowSelection(const QList<ScreenCastStream> &streams)
{
    if (streams.isEmpty())
        return {false, 0, {}, u"No window was shared. Choose a window or switch to Whole screen."_s};
    if (streams.size() != 1)
        return {false, 0, {}, u"Choose one window to record, or switch to Whole screen."_s};
    const ScreenCastStream &s = streams.constFirst();
    if (s.sourceType == 0)
        return {false, 0, {}, u"Couldn't confirm that a window was shared. Choose a window or switch to Whole screen."_s};
    if (s.sourceType != 2)
        return {false, 0, {}, u"That was a screen, not a window. Choose a window or switch to Whole screen."_s};
    if (s.nodeId == 0)
        return {false, 0, {}, u"The desktop didn't provide a video stream for that window."_s};
    return {true, s.nodeId, s.size, {}};
}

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
#include <QVariantMap>

#include <utility>

struct PortalSize {
    qint32 width = 0;
    qint32 height = 0;
};
Q_DECLARE_METATYPE(PortalSize)

QDBusArgument &operator<<(QDBusArgument &arg, const PortalSize &sz)
{
    arg.beginStructure();
    arg << sz.width << sz.height;
    arg.endStructure();
    return arg;
}

const QDBusArgument &operator>>(const QDBusArgument &arg, PortalSize &sz)
{
    arg.beginStructure();
    arg >> sz.width >> sz.height;
    arg.endStructure();
    return arg;
}

struct PortalStreamEntry {
    quint32 nodeId = 0;
    QVariantMap props;
};
Q_DECLARE_METATYPE(PortalStreamEntry)

using PortalStreamList = QList<PortalStreamEntry>;
Q_DECLARE_METATYPE(PortalStreamList)

QDBusArgument &operator<<(QDBusArgument &arg, const PortalStreamEntry &entry)
{
    arg.beginStructure();
    arg << entry.nodeId << entry.props;
    arg.endStructure();
    return arg;
}

const QDBusArgument &operator>>(const QDBusArgument &arg, PortalStreamEntry &entry)
{
    arg.beginStructure();
    arg >> entry.nodeId >> entry.props;
    arg.endStructure();
    return arg;
}

namespace {
constexpr auto kPortalService = "org.freedesktop.portal.Desktop";
constexpr auto kPortalPath = "/org/freedesktop/portal/desktop";
constexpr auto kPortalRegistry = "org.freedesktop.host.portal.Registry";
constexpr auto kPortalScreenCast = "org.freedesktop.portal.ScreenCast";
constexpr auto kPortalRequest = "org.freedesktop.portal.Request";
constexpr auto kPortalSession = "org.freedesktop.portal.Session";
constexpr auto kBusName = "reelbrief-screencast";
constexpr auto kAppId = "com.reelbrief.app";
constexpr auto kPropsIface = "org.freedesktop.DBus.Properties";

void ensureScreenCastTypes()
{
    static bool done = false;
    if (done)
        return;
    done = true;
    qDBusRegisterMetaType<PortalSize>();
    qDBusRegisterMetaType<PortalStreamEntry>();
    qDBusRegisterMetaType<PortalStreamList>();
}

QList<ScreenCastStream> parseStreams(const QVariant &value)
{
    QList<ScreenCastStream> out;
    if (!value.canConvert<QDBusArgument>())
        return out;
    const QDBusArgument arg = value.value<QDBusArgument>();
    PortalStreamList entries;
    arg >> entries;
    for (const PortalStreamEntry &entry : std::as_const(entries)) {
        ScreenCastStream s;
        s.nodeId = entry.nodeId;
        s.sourceType = entry.props.value(u"source_type"_s).toUInt();
        s.mappingId = entry.props.value(u"mapping_id"_s).toString();
        const QVariant szVar = entry.props.value(u"size"_s);
        if (szVar.canConvert<QDBusArgument>()) {
            PortalSize sz;
            szVar.value<QDBusArgument>() >> sz;
            if (sz.width > 0 && sz.height > 0)
                s.size = QSize(sz.width, sz.height);
        } else if (szVar.canConvert<PortalSize>()) {
            const PortalSize sz = szVar.value<PortalSize>();
            if (sz.width > 0 && sz.height > 0)
                s.size = QSize(sz.width, sz.height);
        }
        out.append(s);
    }
    return out;
}
} // namespace

class ScreenCastPortalImpl : public QObject {
    Q_OBJECT
public:
    explicit ScreenCastPortalImpl(ScreenCastPortal *owner) : QObject(owner), m_owner(owner)
    {
        ensureScreenCastTypes();
    }

    ~ScreenCastPortalImpl() override
    {
        closeSession(true);
        if (m_connected) {
            QDBusConnection::disconnectFromBus(QLatin1String(kBusName));
            m_connected = false;
        }
    }

    bool portalAvailable = false;
    quint32 sourceTypes = 0;
    quint32 cursorModes = 0;

    void probeAvailability()
    {
        if (!ensureBus()) {
            setAvailability(false, 0, 0);
            return;
        }
        if (!m_registered) {
            registerFirst([this] { readProperties(false); });
            return;
        }
        readProperties(false);
    }

    void requestWindowStream()
    {
        closeSession(true);
        ++m_generation;
        if (!ensureBus()) {
            setAvailability(false, 0, 0);
            emit m_owner->failed(u"Window capture needs the desktop screen-sharing portal."_s);
            return;
        }
        if (!m_registered) {
            registerFirst([this] { readProperties(true); });
            return;
        }
        if (!portalAvailable || (sourceTypes & 2u) == 0) {
            readProperties(true);
            return;
        }
        callCreateSession();
    }

    void closeSession(bool sendCloseCall = true)
    {
        ++m_generation;
        if (!m_connected)
            return;
        auto bus = QDBusConnection(QLatin1String(kBusName));
        disconnectPendingRequest();
        if (!m_sessionHandle.isEmpty()) {
            const QString handle = m_sessionHandle;
            bus.disconnect(kPortalService, handle, kPortalSession, u"Closed"_s, this,
                           SLOT(onSessionClosed(QVariantMap)));
            if (sendCloseCall) {
                QDBusMessage close = QDBusMessage::createMethodCall(
                    kPortalService, handle, kPortalSession, u"Close"_s);
                bus.asyncCall(close);
            }
            m_sessionHandle.clear();
        }
    }

private slots:
    void onPortalOwnerChanged(const QString &, const QString &oldOwner, const QString &newOwner)
    {
        if (oldOwner == newOwner)
            return;
        if (oldOwner.isEmpty()) {
            if (!m_sawDisconnect || newOwner.isEmpty())
                return;
            m_sawDisconnect = false;
            m_registered = false;
            probeAvailability();
            return;
        }
        m_sawDisconnect = newOwner.isEmpty();
        const bool hadSession = !m_sessionHandle.isEmpty();
        closeSession(false);
        m_registered = false;
        setAvailability(false, 0, 0);
        if (hadSession)
            emit m_owner->sessionClosed();
        if (!newOwner.isEmpty())
            probeAvailability();
    }

    void onRequestResponse(uint code, const QVariantMap &results)
    {
        if (m_pendingGeneration != m_generation) {
            disconnectPendingRequest();
            return;
        }
        const PendingOp op = std::exchange(m_pendingOp, PendingOp::None);
        disconnectPendingRequest();
        if (code == 1) {
            closeSession(true);
            emit m_owner->cancelled();
            return;
        }
        if (code != 0) {
            closeSession(true);
            emit m_owner->failed(u"The desktop couldn't share that window."_s);
            return;
        }
        switch (op) {
        case PendingOp::CreateSession: {
            const QString handle = results.value(u"session_handle"_s).toString();
            if (handle.isEmpty()) {
                closeSession(true);
                emit m_owner->failed(u"The desktop couldn't start window sharing."_s);
                return;
            }
            m_sessionHandle = handle;
            QDBusConnection(QLatin1String(kBusName)).connect(
                kPortalService, handle, kPortalSession, u"Closed"_s, this,
                SLOT(onSessionClosed(QVariantMap)));
            callSelectSources();
            break;
        }
        case PendingOp::SelectSources:
            callStart();
            break;
        case PendingOp::Start: {
            const auto streams = parseStreams(results.value(u"streams"_s));
            const WindowSelectionResult check = validateWindowSelection(streams);
            if (!check.ok) {
                closeSession(true);
                emit m_owner->failed(check.error);
                return;
            }
            callOpenPipeWireRemote(check.nodeId, check.size);
            break;
        }
        case PendingOp::None:
            break;
        }
    }

    void onSessionClosed(const QVariantMap &)
    {
        if (m_sessionHandle.isEmpty())
            return;
        auto bus = QDBusConnection(QLatin1String(kBusName));
        bus.disconnect(kPortalService, m_sessionHandle, kPortalSession, u"Closed"_s, this,
                       SLOT(onSessionClosed(QVariantMap)));
        m_sessionHandle.clear();
        disconnectPendingRequest();
        emit m_owner->sessionClosed();
    }

private:
    enum class PendingOp { None, CreateSession, SelectSources, Start };

    bool ensureBus()
    {
        if (m_connected)
            return QDBusConnection(QLatin1String(kBusName)).isConnected();
        QDBusConnection bus = QDBusConnection::connectToBus(
            QDBusConnection::SessionBus, QLatin1String(kBusName));
        if (!bus.isConnected())
            return false;
        m_connected = true;
        if (!m_watcher) {
            m_watcher = new QDBusServiceWatcher(
                QLatin1String(kPortalService), bus,
                QDBusServiceWatcher::WatchForOwnerChange, this);
            connect(m_watcher, &QDBusServiceWatcher::serviceOwnerChanged,
                    this, &ScreenCastPortalImpl::onPortalOwnerChanged);
        }
        return true;
    }

    void setAvailability(bool avail, quint32 types, quint32 cursors)
    {
        const bool changed = (portalAvailable != avail) || (sourceTypes != types) || (cursorModes != cursors);
        portalAvailable = avail;
        sourceTypes = types;
        cursorModes = cursors;
        if (changed)
            emit m_owner->availabilityChanged();
    }

    QString nextToken(const QString &prefix)
    {
        return u"reelbrief_sc_%1_%2"_s.arg(prefix).arg(++m_tokenCounter);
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

    template <typename Next>
    void registerFirst(Next &&next)
    {
        const quint64 gen = m_generation;
        auto bus = QDBusConnection(QLatin1String(kBusName));
        // Registry.Register MUST be the first portal call on this dedicated connection.
        QDBusMessage reg = QDBusMessage::createMethodCall(
            kPortalService, kPortalPath, kPortalRegistry, u"Register"_s);
        reg << QString::fromLatin1(kAppId) << QVariantMap{};
        auto *w = new QDBusPendingCallWatcher(bus.asyncCall(reg), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen, fn = std::forward<Next>(next)](QDBusPendingCallWatcher *watcher) mutable {
            watcher->deleteLater();
            if (gen != m_generation)
                return;
            m_registered = true;
            fn();
        });
    }

    void readProperties(bool startAfter)
    {
        const quint64 gen = m_generation;
        auto bus = QDBusConnection(QLatin1String(kBusName));
        QDBusMessage getTypes = QDBusMessage::createMethodCall(
            kPortalService, kPortalPath, kPropsIface, u"Get"_s);
        getTypes << QString::fromLatin1(kPortalScreenCast) << u"AvailableSourceTypes"_s;
        auto *wt = new QDBusPendingCallWatcher(bus.asyncCall(getTypes), this);
        connect(wt, &QDBusPendingCallWatcher::finished, this, [this, gen, startAfter](QDBusPendingCallWatcher *watcher) {
            const QDBusPendingReply<QDBusVariant> typesReply = *watcher;
            watcher->deleteLater();
            if (gen != m_generation)
                return;
            if (!typesReply.isValid()) {
                setAvailability(false, 0, 0);
                if (startAfter)
                    emit m_owner->failed(u"Window capture isn't available on this desktop."_s);
                return;
            }
            const quint32 types = typesReply.value().variant().toUInt();
            auto bus2 = QDBusConnection(QLatin1String(kBusName));
            QDBusMessage getCursors = QDBusMessage::createMethodCall(
                kPortalService, kPortalPath, kPropsIface, u"Get"_s);
            getCursors << QString::fromLatin1(kPortalScreenCast) << u"AvailableCursorModes"_s;
            auto *wc = new QDBusPendingCallWatcher(bus2.asyncCall(getCursors), this);
            connect(wc, &QDBusPendingCallWatcher::finished, this, [this, gen, types, startAfter](QDBusPendingCallWatcher *cWatcher) {
                const QDBusPendingReply<QDBusVariant> curReply = *cWatcher;
                cWatcher->deleteLater();
                if (gen != m_generation)
                    return;
                const quint32 cursors = curReply.isValid() ? curReply.value().variant().toUInt() : 1u;
                setAvailability(true, types, cursors);
                if (!startAfter)
                    return;
                if ((types & 2u) == 0) {
                    emit m_owner->failed(u"This desktop doesn't offer single-window sharing."_s);
                    return;
                }
                callCreateSession();
            });
        });
    }

    void callCreateSession()
    {
        const quint64 gen = m_generation;
        const QString reqToken = nextToken(u"cs"_s);
        const QString sessToken = nextToken(u"sess"_s);
        subscribeRequest(requestPathFor(reqToken), PendingOp::CreateSession);
        QVariantMap opts;
        opts.insert(u"handle_token"_s, reqToken);
        opts.insert(u"session_handle_token"_s, sessToken);
        QDBusMessage call = QDBusMessage::createMethodCall(
            kPortalService, kPortalPath, kPortalScreenCast, u"CreateSession"_s);
        call << opts;
        auto *w = new QDBusPendingCallWatcher(QDBusConnection(QLatin1String(kBusName)).asyncCall(call), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen](QDBusPendingCallWatcher *watcher) {
            const bool err = watcher->isError();
            watcher->deleteLater();
            if (gen != m_generation || !err)
                return;
            disconnectPendingRequest();
            emit m_owner->failed(u"The desktop couldn't start window sharing."_s);
        });
    }

    void callSelectSources()
    {
        const quint64 gen = m_generation;
        const QString reqToken = nextToken(u"ss"_s);
        subscribeRequest(requestPathFor(reqToken), PendingOp::SelectSources);
        QVariantMap opts;
        opts.insert(u"handle_token"_s, reqToken);
        opts.insert(u"types"_s, quint32(2));          // WINDOW only
        opts.insert(u"multiple"_s, false);
        opts.insert(u"persist_mode"_s, quint32(0));   // never persist window picks
        opts.insert(u"cursor_mode"_s, quint32((cursorModes & 2u) ? 2u : 1u));
        QDBusMessage call = QDBusMessage::createMethodCall(
            kPortalService, kPortalPath, kPortalScreenCast, u"SelectSources"_s);
        call << QDBusObjectPath(m_sessionHandle) << opts;
        auto *w = new QDBusPendingCallWatcher(QDBusConnection(QLatin1String(kBusName)).asyncCall(call), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen](QDBusPendingCallWatcher *watcher) {
            const bool err = watcher->isError();
            watcher->deleteLater();
            if (gen != m_generation || !err)
                return;
            closeSession(true);
            emit m_owner->failed(u"The desktop couldn't configure window sharing."_s);
        });
    }

    void callStart()
    {
        const quint64 gen = m_generation;
        const QString reqToken = nextToken(u"st"_s);
        subscribeRequest(requestPathFor(reqToken), PendingOp::Start);
        QVariantMap opts;
        opts.insert(u"handle_token"_s, reqToken);
        QDBusMessage call = QDBusMessage::createMethodCall(
            kPortalService, kPortalPath, kPortalScreenCast, u"Start"_s);
        call << QDBusObjectPath(m_sessionHandle) << QString{} << opts;
        auto *w = new QDBusPendingCallWatcher(QDBusConnection(QLatin1String(kBusName)).asyncCall(call), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen](QDBusPendingCallWatcher *watcher) {
            const bool err = watcher->isError();
            watcher->deleteLater();
            if (gen != m_generation || !err)
                return;
            closeSession(true);
            emit m_owner->failed(u"The desktop couldn't open the window picker."_s);
        });
    }

    void callOpenPipeWireRemote(quint32 nodeId, const QSize &size)
    {
        const quint64 gen = m_generation;
        QDBusMessage call = QDBusMessage::createMethodCall(
            kPortalService, kPortalPath, kPortalScreenCast, u"OpenPipeWireRemote"_s);
        call << QDBusObjectPath(m_sessionHandle) << QVariantMap{};
        auto *w = new QDBusPendingCallWatcher(QDBusConnection(QLatin1String(kBusName)).asyncCall(call), this);
        connect(w, &QDBusPendingCallWatcher::finished, this, [this, gen, nodeId, size](QDBusPendingCallWatcher *watcher) {
            const QDBusPendingReply<QDBusUnixFileDescriptor> reply = *watcher;
            watcher->deleteLater();
            if (gen != m_generation)
                return;
            if (!reply.isValid() || !reply.value().isValid()) {
                closeSession(true);
                emit m_owner->failed(u"The desktop didn't grant access to the window video stream."_s);
                return;
            }
            emit m_owner->streamReady(reply.value(), nodeId, size);
        });
    }

    ScreenCastPortal *m_owner;
    QDBusServiceWatcher *m_watcher = nullptr;
    QString m_sessionHandle;
    QString m_pendingRequestPath;
    PendingOp m_pendingOp = PendingOp::None;
    bool m_connected = false;
    bool m_registered = false;
    bool m_sawDisconnect = false;
    quint64 m_tokenCounter = 0;
    quint64 m_generation = 0;
    quint64 m_pendingGeneration = 0;
};

ScreenCastPortal::ScreenCastPortal(QObject *parent)
    : QObject(parent), m_impl(new ScreenCastPortalImpl(this)) {}

ScreenCastPortal::~ScreenCastPortal()
{
    delete static_cast<ScreenCastPortalImpl *>(m_impl);
    m_impl = nullptr;
}

void ScreenCastPortal::probeAvailability() { static_cast<ScreenCastPortalImpl *>(m_impl)->probeAvailability(); }
bool ScreenCastPortal::portalAvailable() const { return static_cast<ScreenCastPortalImpl *>(m_impl)->portalAvailable; }
bool ScreenCastPortal::windowCaptureSupported() const
{
    const auto *impl = static_cast<ScreenCastPortalImpl *>(m_impl);
    return impl->portalAvailable && (impl->sourceTypes & 2u) != 0;
}
quint32 ScreenCastPortal::availableSourceTypes() const { return static_cast<ScreenCastPortalImpl *>(m_impl)->sourceTypes; }
void ScreenCastPortal::requestWindowStream() { static_cast<ScreenCastPortalImpl *>(m_impl)->requestWindowStream(); }
void ScreenCastPortal::closeSession() { static_cast<ScreenCastPortalImpl *>(m_impl)->closeSession(true); }

#include "screencastportal.moc"

#else

ScreenCastPortal::ScreenCastPortal(QObject *parent) : QObject(parent) {}
ScreenCastPortal::~ScreenCastPortal() = default;
void ScreenCastPortal::probeAvailability() {}
bool ScreenCastPortal::portalAvailable() const { return false; }
bool ScreenCastPortal::windowCaptureSupported() const { return false; }
quint32 ScreenCastPortal::availableSourceTypes() const { return 0; }
void ScreenCastPortal::requestWindowStream() { emit failed(u"Window capture isn't available on this system."_s); }
void ScreenCastPortal::closeSession() {}

#endif
