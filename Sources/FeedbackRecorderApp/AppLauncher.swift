import AppKit
import CoreGraphics
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private let hotKeyManager = HotKeyManager()
    private var snapshotDefaultsSuite: String?

    private var isHeadlessSnapshot: Bool {
        ProcessInfo.processInfo.environment["REELBRIEF_MENU_SNAPSHOT_DIR"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings: AppSettings
        if isHeadlessSnapshot {
            let suite = "com.reelbrief.snapshot.\(UUID().uuidString)"
            snapshotDefaultsSuite = suite
            settings = AppSettings(defaults: UserDefaults(suiteName: suite) ?? .standard)
        } else {
            settings = AppSettings()
        }
        let recorder = ScreenRecorder()
        let notifications = NotificationHelper()
        if !isHeadlessSnapshot {
            notifications.requestAuthorizationIfAvailable()
        }

        let controller = MenuBarController(
            settings: settings,
            recorder: recorder,
            notifications: notifications,
            hotKeys: hotKeyManager
        )
        self.menuBarController = controller

        if isHeadlessSnapshot {
            // Snapshot mode must stay 100% offscreen: no hotkeys, no notifications, no Setup window.
            return
        }

        hotKeyManager.onTrigger = { [weak controller] in
            controller?.toggleRecording()
        }
        hotKeyManager.onFlag = { [weak controller] pressedAt in
            controller?.flagMoment(source: .hotkey, at: pressedAt)
        }
        hotKeyManager.register()

        // `--design-preview [session folder]`: show the recording pill (with working Flag/Stop and sounds)
        // and, if a session folder is given, its review window — without recording anything.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--design-preview") {
            let session = args.indices.contains(i + 1) ? URL(fileURLWithPath: args[i + 1], isDirectory: true) : nil
            Task { @MainActor [weak controller] in
                controller?.showDesignPreview(sessionDirectory: session)
            }
            return
        }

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
        if let suite = snapshotDefaultsSuite {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            snapshotDefaultsSuite = nil
        }
        relaunchIfQuitForScreenRecordingPermission()
    }

    /// macOS "Quit & Reopen" (after allowing Screen Recording) doesn't always reopen the app.
    /// Only relaunch if the user recently clicked "Open Settings & Applications" in this session
    /// — never respawn after a normal Quit while Setup happens to be open.
    private func relaunchIfQuitForScreenRecordingPermission() {
        guard !isHeadlessSnapshot else { return }
        guard let openedAt = OnboardingWindowController.lastOpenedScreenRecordingSettingsAt,
              Date().timeIntervalSince(openedAt) < 120,
              !CGPreflightScreenCaptureAccess() else { return }
        OnboardingWindowController.lastOpenedScreenRecordingSettingsAt = nil
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1.5; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
    }
}

public enum ReelBriefApp {
    @MainActor
    public static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
