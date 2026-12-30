#pragma once
#include <QHash>
#include <QList>
#include <QPair>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QVariantMap>

// Pure protocol, trigger-formatting, rehearsal, and pill-visibility helpers for Linux desktop
// integration (#13 XDG GlobalShortcuts and #16 safe hidden pill). Zero D-Bus/GUI dependencies so
// hotkeys_tests can verify every state transition without touching the host session bus.

struct FormattedShortcut {
    QString display;
    QStringList keycaps;
    bool known = false;
};

FormattedShortcut formatShortcutTrigger(const QString &triggerDescription, const QStringList &fallbackKeycaps);
QString shortcutBindingHint(bool isHyprland, bool portalAvailable, bool triggersUnknown);

struct PortalActionBinding {
    bool bound = false;
    QString triggerDescription;
    QString status; // "", "Key unknown — test it", "Not set", or conflict text
    bool operator==(const PortalActionBinding &) const = default;
};

enum class PortalPhase {
    Unavailable,
    Idle,
    Registering,
    CreatingSession,
    Listing,
    Binding,
    Ready,
    Declined,
    Manual,
    Error,
};

struct PortalShortcutState {
    bool portalAvailable = false;
    uint portalVersion = 0;
    bool registryRegistered = false;
    PortalPhase phase = PortalPhase::Idle;
    QString sessionHandle;
    PortalActionBinding toggleBinding;
    PortalActionBinding flagBinding;
    QSet<QString> heldIds;
    QHash<QString, qint64> heldSinceMs;
    QString errorMessage;
    bool bindAttemptedInSession = false;

    void resetForPortalRestart();
    // Returns true when BindShortcuts should be sent next for this session.
    bool applyListResponse(uint responseCode, const QList<QPair<QString, QVariantMap>> &shortcuts,
                           bool isHyprlandV1, bool allowBindIfMissing);
    void applyBindResponse(uint responseCode, const QList<QPair<QString, QVariantMap>> &shortcuts);
    void applyShortcutsChanged(const QString &session, const QList<QPair<QString, QVariantMap>> &shortcuts);
    // Returns the shortcut ID when newly activated, or "" if stale/unknown/repeated while held.
    // A held key with no Deactivated signal expires after 3000 ms so Stop can never stay blocked.
    QString handleActivated(const QString &session, const QString &shortcutId, qint64 nowMs = -1);
    void handleDeactivated(const QString &session, const QString &shortcutId);

private:
    void applyBindings(const QList<QPair<QString, QVariantMap>> &shortcuts);
};

enum class RehearsalState {
    Idle,
    Armed,
    Passed,
    TimedOut,
};

struct ShortcutRehearsal {
    RehearsalState state = RehearsalState::Idle;
    bool simulatedRecording = false;
    bool recordSeen = false;
    bool flagSeen = false;
    bool stopSeen = false;
    QStringList recordSources; // "portal", "command"
    QStringList flagSources;
    QString lastEventText;
    QString duplicateWarning;

    void arm();
    void timeout();
    void end();
    // True in Armed, Passed, and TimedOut so late presses never leak into a real recording.
    bool consumesTriggers() const { return state != RehearsalState::Idle; }
    bool recordVerified() const { return recordSeen && stopSeen && duplicateWarning.isEmpty(); }
    bool flagVerified() const { return flagSeen && duplicateWarning.isEmpty(); }
    void onAction(const QString &action, const QString &source);
};

struct PillCaptureInfo {
    QString label;
    QString detail;
    bool operator==(const PillCaptureInfo &) const = default;
};

PillCaptureInfo describePillCapture(bool isLinux, bool isWindows, bool isHyprland,
                                    bool kmsMonitorMode, bool hidePillActive,
                                    bool kwinExclusionActive = false,
                                    bool oneWindowActive = false);

struct HyprBindInspection {
    bool toggleBoundToReelBrief = false;
    bool flagBoundToReelBrief = false;
    QString toggleConflict;
    QString flagConflict;
    bool operator==(const HyprBindInspection &) const = default;
};

HyprBindInspection inspectHyprlandBinds(const QString &hyprctlBindsText);
QString formatHyprlandConflictHint(const HyprBindInspection &info);
bool kwinSupportsCaptureExclusion(const QString &supportInfo);
