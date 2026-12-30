#pragma once
#include <QList>
#include <QObject>
#include <QSize>
#include <QString>

#ifdef REELBRIEF_HAVE_DBUS
#include <QDBusUnixFileDescriptor>
#endif

// Pure validation helpers for org.freedesktop.portal.ScreenCast window capture (#15).
// Compiled on all platforms so recorder_tests can verify strict source_type enforcement
// without needing a D-Bus bus or compositor.
struct ScreenCastStream {
    quint32 nodeId = 0;
    quint32 sourceType = 0; // 1 = MONITOR, 2 = WINDOW, 4 = VIRTUAL
    QSize size;
    QString mappingId;
    bool operator==(const ScreenCastStream &) const = default;
};

struct WindowSelectionResult {
    bool ok = false;
    quint32 nodeId = 0;
    QSize size;
    QString error;
    bool operator==(const WindowSelectionResult &) const = default;
};

WindowSelectionResult validateWindowSelection(const QList<ScreenCastStream> &streams);

// Dedicated QtDBus client for org.freedesktop.portal.ScreenCast ("One window" mode).
// Uses its own session-bus connection so Registry.Register("com.reelbrief.app", {}) is
// always the first portal call. Strictly enforces source_type == 2 (WINDOW) before
// opening the PipeWire remote, never persists window selections (persist_mode = 0),
// and never reopens the picker mid-recording.
class ScreenCastPortal : public QObject {
    Q_OBJECT
public:
    explicit ScreenCastPortal(QObject *parent = nullptr);
    ~ScreenCastPortal() override;

    void probeAvailability();
    bool portalAvailable() const;
    bool windowCaptureSupported() const;
    quint32 availableSourceTypes() const;
    void requestWindowStream();
    void closeSession();

signals:
    void availabilityChanged();
#ifdef REELBRIEF_HAVE_DBUS
    void streamReady(const QDBusUnixFileDescriptor &pwFd, quint32 nodeId, const QSize &size);
#endif
    void cancelled();
    void failed(const QString &message);
    void sessionClosed();

private:
#if defined(Q_OS_LINUX) && defined(REELBRIEF_HAVE_DBUS)
    void *m_impl = nullptr; // ScreenCastPortalImpl*
#endif
};
