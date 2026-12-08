import AppKit

/// ReelBrief lives in the menu bar. While one of its real windows is open (Setup, Check Your Notes) it also
/// shows in the Dock and ⌘-Tab, so the window can be found again after clicking elsewhere; once the last of
/// them closes it goes back to the menu bar only.
@MainActor
enum DockPresence {
    private static var openWindows: Set<ObjectIdentifier> = []

    static func opened(_ window: ObjectIdentifier) {
        openWindows.insert(window)
        NSApp.setActivationPolicy(.regular)
    }

    static func closed(_ window: ObjectIdentifier) {
        openWindows.remove(window)
        if openWindows.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }
}
