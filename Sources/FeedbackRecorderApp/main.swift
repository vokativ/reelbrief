import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private let hotKeyManager = HotKeyManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = AppSettings()
        let recorder = ScreenRecorder()
        let notifications = NotificationHelper()
        notifications.requestAuthorizationIfAvailable()

        let controller = MenuBarController(
            settings: settings,
            recorder: recorder,
            notifications: notifications
        )
        self.menuBarController = controller

        hotKeyManager.onTrigger = { [weak controller] in
            controller?.toggleRecording()
        }
        hotKeyManager.register()

        // Show the Welcome & Setup guide on first launch once the run loop is active
        Task { @MainActor [weak controller] in
            controller?.showOnboardingIfNeeded()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        menuBarController?.showMenuFromReopen()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregister()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
