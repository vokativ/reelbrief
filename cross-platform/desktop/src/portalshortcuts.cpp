#include "portalshortcuts.h"

#include <QDateTime>
#include <QRegularExpression>

using namespace Qt::StringLiterals;

namespace {
QString normalizeKeyToken(const QString &raw)
{
    const QString t = raw.trimmed();
    const QString upper = t.toUpper();
    if (upper == u"CTRL" || upper == u"CONTROL" || upper == u"PRIMARY")
        return u"Ctrl"_s;
    if (upper == u"SHIFT")
        return u"\u21E7"_s;
    if (upper == u"ALT" || upper == u"MOD1")
        return u"Alt"_s;
    if (upper == u"SUPER" || upper == u"META" || upper == u"LOGO" || upper == u"WIN" || upper == u"MOD4")
        return u"Super"_s;
    if (t.size() == 1)
        return t.toUpper();
    if (upper == u"SPACE")
        return u"Space"_s;
    if (upper == u"RETURN" || upper == u"ENTER")
        return u"Enter"_s;
    if (upper == u"ESCAPE" || upper == u"ESC")
        return u"Esc"_s;
    return t;
}

QString friendlySource(const QString &source)
{
    if (source == u"portal")
        return u"desktop shortcut"_s;
    if (source == u"command")
        return u"command"_s;
    return source;
}

PortalActionBinding bindingFromMap(bool found, const QVariantMap &props)
{
    if (!found)
        return {false, {}, u"Not set"_s};
    const QString trigger = props.value(u"trigger_description"_s).toString().trimmed();
    if (trigger.isEmpty())
        return {true, {}, u"Key unknown \u2014 test it"_s};
    return {true, trigger, {}};
}
} // namespace

FormattedShortcut formatShortcutTrigger(const QString &triggerDescription, const QStringList &fallbackKeycaps)
{
    const QString trimmed = triggerDescription.trimmed();
    if (trimmed.isEmpty())
        return {fallbackKeycaps.join(u' '), fallbackKeycaps, false};

    QStringList tokens;
    if (trimmed.contains(u'<') && trimmed.contains(u'>')) {
        // GTK/GNOME accelerator syntax such as "<Control><Shift>8".
        static const QRegularExpression kAngle(u"<([^>]+)>"_s);
        qsizetype lastEnd = 0;
        auto it = kAngle.globalMatch(trimmed);
        while (it.hasNext()) {
            const auto m = it.next();
            tokens.append(m.captured(1));
            lastEnd = m.capturedEnd(0);
        }
        const QString tail = trimmed.mid(lastEnd).trimmed();
        if (!tail.isEmpty())
            tokens.append(tail);
    } else {
        static const QRegularExpression kSep(u"\\s*\\+\\s*"_s);
        tokens = trimmed.split(kSep, Qt::SkipEmptyParts);
    }

    QStringList keycaps;
    for (const QString &tok : std::as_const(tokens)) {
        const QString norm = normalizeKeyToken(tok);
        if (!norm.isEmpty())
            keycaps.append(norm);
    }
    if (keycaps.isEmpty())
        return {fallbackKeycaps.join(u' '), fallbackKeycaps, false};
    return {keycaps.join(u' '), keycaps, true};
}

QString shortcutBindingHint(bool isHyprland, bool portalAvailable, bool triggersUnknown)
{
    if (isHyprland && portalAvailable && triggersUnknown) {
        return u"bind = CTRL SHIFT, 9, global, com.reelbrief.app:toggle\n"
               "bind = CTRL SHIFT, 8, global, com.reelbrief.app:flag"_s;
    }
    return u"reelbrief-desktop --toggle\nreelbrief-desktop --flag"_s;
}

void PortalShortcutState::resetForPortalRestart()
{
    registryRegistered = false;
    sessionHandle.clear();
    heldIds.clear();
    heldSinceMs.clear();
    bindAttemptedInSession = false;
    errorMessage.clear();
    if (phase != PortalPhase::Declined && phase != PortalPhase::Manual)
        phase = PortalPhase::Idle;
}

void PortalShortcutState::applyBindings(const QList<QPair<QString, QVariantMap>> &shortcuts)
{
    bool foundToggle = false;
    bool foundFlag = false;
    QVariantMap toggleProps;
    QVariantMap flagProps;
    for (const auto &entry : shortcuts) {
        if (entry.first == u"toggle") {
            foundToggle = true;
            toggleProps = entry.second;
        } else if (entry.first == u"flag") {
            foundFlag = true;
            flagProps = entry.second;
        }
    }
    toggleBinding = bindingFromMap(foundToggle, toggleProps);
    flagBinding = bindingFromMap(foundFlag, flagProps);
}

bool PortalShortcutState::applyListResponse(uint responseCode,
                                            const QList<QPair<QString, QVariantMap>> &shortcuts,
                                            bool isHyprlandV1,
                                            bool allowBindIfMissing)
{
    if (responseCode == 0)
        applyBindings(shortcuts);
    const bool missing = !toggleBinding.bound || !flagBinding.bound;
    if (allowBindIfMissing && !bindAttemptedInSession && (isHyprlandV1 || missing)) {
        bindAttemptedInSession = true;
        phase = PortalPhase::Binding;
        return true;
    }
    if (responseCode == 0) {
        errorMessage.clear();
        // Never report Ready when Record ("toggle") is unbound.
        phase = toggleBinding.bound ? PortalPhase::Ready : PortalPhase::Idle;
    } else if (responseCode == 1) {
        errorMessage.clear();
        phase = PortalPhase::Declined;
    } else {
        phase = PortalPhase::Error;
        errorMessage = u"Desktop shortcut setup didn't complete. You can try again or use the panel buttons."_s;
    }
    return false;
}

void PortalShortcutState::applyBindResponse(uint responseCode,
                                            const QList<QPair<QString, QVariantMap>> &shortcuts)
{
    if (responseCode == 1) {
        errorMessage.clear();
        phase = PortalPhase::Declined;
        return;
    }
    if (responseCode != 0) {
        phase = PortalPhase::Error;
        errorMessage = u"Desktop shortcut setup didn't complete. You can try again or use the panel buttons."_s;
        return;
    }
    applyBindings(shortcuts);
    errorMessage.clear();
    phase = toggleBinding.bound ? PortalPhase::Ready : PortalPhase::Idle;
}

void PortalShortcutState::applyShortcutsChanged(const QString &session,
                                                  const QList<QPair<QString, QVariantMap>> &shortcuts)
{
    if (session.isEmpty() || session != sessionHandle)
        return;
    applyBindings(shortcuts);
}

QString PortalShortcutState::handleActivated(const QString &session, const QString &shortcutId, qint64 nowMs)
{
    if (session.isEmpty() || session != sessionHandle)
        return {};
    if (shortcutId != u"toggle" && shortcutId != u"flag")
        return {};
    const qint64 ts = nowMs < 0 ? QDateTime::currentMSecsSinceEpoch() : nowMs;
    if (heldIds.contains(shortcutId) && ts - heldSinceMs.value(shortcutId, ts) < 3000)
        return {}; // suppress repeats while held (expire stale holds after 3s)
    heldIds.insert(shortcutId);
    heldSinceMs.insert(shortcutId, ts);
    return shortcutId;
}

void PortalShortcutState::handleDeactivated(const QString &session, const QString &shortcutId)
{
    if (session.isEmpty() || session != sessionHandle)
        return;
    heldIds.remove(shortcutId);
    heldSinceMs.remove(shortcutId);
}

void ShortcutRehearsal::arm()
{
    state = RehearsalState::Armed;
    simulatedRecording = false;
    recordSeen = false;
    flagSeen = false;
    stopSeen = false;
    recordSources.clear();
    flagSources.clear();
    lastEventText = u"Switch to another app and press Record, Flag, then Stop. Nothing is recorded."_s;
    duplicateWarning.clear();
}

void ShortcutRehearsal::timeout()
{
    if (state != RehearsalState::Armed)
        return;
    state = RehearsalState::TimedOut;
    simulatedRecording = false;
    lastEventText = u"Test ended. Press Done before starting a recording."_s;
}

void ShortcutRehearsal::end()
{
    state = RehearsalState::Idle;
    simulatedRecording = false;
    lastEventText.clear();
    duplicateWarning.clear();
}

void ShortcutRehearsal::onAction(const QString &action, const QString &source)
{
    if (state != RehearsalState::Armed)
        return;
    const QString srcLabel = friendlySource(source);
    if (action == u"toggle") {
        if (!source.isEmpty() && !recordSources.contains(source))
            recordSources.append(source);
        if (!recordSeen) {
            recordSeen = true;
            simulatedRecording = true;
            lastEventText = u"Record heard (%1) \u2014 now press Flag, then Stop."_s.arg(srcLabel);
        } else {
            stopSeen = true;
            simulatedRecording = false;
            lastEventText = u"Stop heard (%1)."_s.arg(srcLabel);
        }
    } else if (action == u"flag") {
        if (!source.isEmpty() && !flagSources.contains(source))
            flagSources.append(source);
        flagSeen = true;
        lastEventText = u"Flag heard (%1)."_s.arg(srcLabel);
    }

    const bool dupRecord = recordSources.contains(u"portal") && recordSources.contains(u"command");
    const bool dupFlag = flagSources.contains(u"portal") && flagSources.contains(u"command");
    if (dupRecord || dupFlag) {
        duplicateWarning = u"Both the desktop shortcut and the command triggered for the same key. "
                           "Keep only one binding so one press doesn't fire twice."_s;
    } else if (recordSeen && flagSeen && stopSeen) {
        state = RehearsalState::Passed;
        lastEventText = u"All three shortcuts worked! Press Done to finish."_s;
    }
}

PillCaptureInfo describePillCapture(bool isLinux, bool isWindows, bool isHyprland,
                                    bool kmsMonitorMode, bool hidePillActive,
                                    bool kwinExclusionActive,
                                    bool oneWindowActive)
{
    if (hidePillActive) {
        return {u"Left out"_s,
                u"The recording pill stays hidden while recording, so your footage stays completely clean."_s};
    }
    if (oneWindowActive) {
        return {u"Left out"_s,
                u"Sharing one window keeps the recording pill out of the video."_s};
    }
    if (isWindows) {
        return {u"Left out"_s,
                u"Windows keeps the recording pill out of captured video."_s};
    }
    if (isLinux && kwinExclusionActive && !kmsMonitorMode) {
        return {u"Left out"_s,
                u"KDE Plasma keeps the recording pill out of captured video."_s};
    }
    if (isLinux && isHyprland && !kmsMonitorMode) {
        return {u"Covered by a black box"_s,
                u"Hyprland hides the pill from screen sharing by drawing a black box where it sits. "
                "Enable Hide pill while recording for clean footage."_s};
    }
    if (isLinux && isHyprland && kmsMonitorMode) {
        return {u"Appears in the video"_s,
                u"Direct monitor capture records everything on screen, including the pill."_s};
    }
    return {u"Appears in the video"_s,
            u"This desktop includes the pill when recording the whole screen. "
            "Enable Hide pill while recording for clean footage."_s};
}

HyprBindInspection inspectHyprlandBinds(const QString &hyprctlBindsText)
{
    HyprBindInspection result;
    const QStringList lines = hyprctlBindsText.split(u'\n');
    bool inBind = false;
    int modmask = -1;
    QString submap;
    QString key;
    QString description;
    QString dispatcher;
    QString arg;

    auto flush = [&] {
        if (!inBind)
            return;
        // Root submap only; Hyprland modmask SHIFT=1 | CTRL=4 => 5.
        if (submap.isEmpty() && modmask == 5 && (key == u"9" || key == u"8")) {
            const QString conflict = !description.isEmpty()
                ? description
                : (dispatcher + (arg.isEmpty() ? QString() : u" "_s + arg)).trimmed();
            if (key == u"9") {
                if (arg.contains(u"com.reelbrief.app:toggle"_s) || arg.contains(u"--toggle"_s))
                    result.toggleBoundToReelBrief = true;
                else if (result.toggleConflict.isEmpty())
                    result.toggleConflict = conflict.isEmpty() ? u"another binding"_s : conflict;
            } else {
                if (arg.contains(u"com.reelbrief.app:flag"_s) || arg.contains(u"--flag"_s))
                    result.flagBoundToReelBrief = true;
                else if (result.flagConflict.isEmpty())
                    result.flagConflict = conflict.isEmpty() ? u"another binding"_s : conflict;
            }
        }
        inBind = false;
        modmask = -1;
        submap.clear();
        key.clear();
        description.clear();
        dispatcher.clear();
        arg.clear();
    };

    for (const QString &rawLine : lines) {
        const QString line = rawLine.trimmed();
        if (line == u"bind" || line.startsWith(u"bind "_s) || line == u"bindd" || line.startsWith(u"bindd "_s)) {
            flush();
            inBind = true;
            continue;
        }
        if (!inBind || line.isEmpty())
            continue;
        const qsizetype colon = line.indexOf(u':');
        if (colon <= 0)
            continue;
        const QString field = line.left(colon).trimmed();
        const QString value = line.mid(colon + 1).trimmed();
        if (field == u"modmask") {
            bool ok = false;
            const int parsed = value.toInt(&ok);
            modmask = ok ? parsed : -1;
        } else if (field == u"submap") {
            submap = value;
        } else if (field == u"key") {
            key = value;
        } else if (field == u"description") {
            description = value;
        } else if (field == u"dispatcher") {
            dispatcher = value;
        } else if (field == u"arg") {
            arg = value;
        }
    }
    flush();
    return result;
}

QString formatHyprlandConflictHint(const HyprBindInspection &info)
{
    QStringList lines;
    if (!info.toggleConflict.isEmpty())
        lines << u"Ctrl+Shift+9 is already bound to %1."_s.arg(info.toggleConflict);
    if (!info.flagConflict.isEmpty())
        lines << u"Ctrl+Shift+8 is already bound to %1."_s.arg(info.flagConflict);
    return lines.join(u' ');
}

bool kwinSupportsCaptureExclusion(const QString &supportInfo)
{
    static const QRegularExpression kVersion(uR"(KWin version:\s*(\d+)\.(\d+))"_s);
    const auto match = kVersion.match(supportInfo);
    if (!match.hasMatch())
        return false;
    const int major = match.captured(1).toInt();
    const int minor = match.captured(2).toInt();
    return major > 6 || (major == 6 && minor >= 6);
}
