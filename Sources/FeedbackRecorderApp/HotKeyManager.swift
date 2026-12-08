import Carbon.HIToolbox
import Foundation

/// Global keyboard shortcuts.
/// - ⌘⇧9 starts / stops recording (always on).
/// - ⌘⇧8 flags the current moment (only registered while recording, so it never steals the key otherwise).
@MainActor
final class HotKeyManager {
    enum Action: UInt32 {
        case toggleRecording = 1
        case flag = 2
    }

    private var hotKeyRefs: [Action: EventHotKeyRef] = [:]
    private var eventHandlerRef: EventHandlerRef?
    /// Each handler gets the moment the key was actually pressed. While a menu is open (e.g. a dropdown
    /// in the ReelBrief menu) macOS holds hotkey events back until the menu closes; the press time keeps
    /// flags at the right moment anyway.
    private var handlers: [Action: @MainActor (Date) -> Void] = [:]

    static let defaultShortcutDisplay = "⌘⇧9"
    static let flagShortcutDisplay = "⌘⇧8"

    private static let signature = OSType(0x46425243) // "FBRC"

    /// Kept for existing callers: the recording toggle handler.
    var onTrigger: (@MainActor () -> Void)? {
        didSet {
            if let handler = onTrigger {
                handlers[.toggleRecording] = { @MainActor (_: Date) in handler() }
            } else {
                handlers[.toggleRecording] = nil
            }
        }
    }

    /// Called with the time the flag key was pressed.
    var onFlag: (@MainActor (Date) -> Void)? {
        didSet { handlers[.flag] = onFlag }
    }

    /// Registers the always-on ⌘⇧9 shortcut.
    func register() {
        installHandlerIfNeeded()
        register(.toggleRecording, keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey | shiftKey))
    }

    /// Turns the ⌘⇧8 flag shortcut on (while recording) or off.
    func setFlagShortcutEnabled(_ enabled: Bool) {
        if enabled {
            installHandlerIfNeeded()
            register(.flag, keyCode: UInt32(kVK_ANSI_8), modifiers: UInt32(cmdKey | shiftKey))
        } else {
            unregister(.flag)
        }
    }

    func unregister() {
        for action in Array(hotKeyRefs.keys) {
            unregister(action)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    // MARK: - Private

    private func register(_ action: Action, keyCode: UInt32, modifiers: UInt32) {
        guard hotKeyRefs[action] == nil else { return }
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            hotKeyRefs[action] = ref
        }
    }

    private func unregister(_ action: Action) {
        if let ref = hotKeyRefs.removeValue(forKey: action) {
            UnregisterEventHotKey(ref)
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, let action = Action(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }
                // GetEventTime is seconds since boot, the same clock as systemUptime
                let age = max(0, ProcessInfo.processInfo.systemUptime - GetEventTime(event))
                let pressedAt = Date(timeIntervalSinceNow: -min(age, 30))
                let mgr = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    mgr.handlers[action]?(pressedAt)
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
    }
}
