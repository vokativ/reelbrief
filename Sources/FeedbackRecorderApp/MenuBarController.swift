import AppKit
import AVFoundation
import CoreGraphics
import FeedbackCore
import Foundation
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private enum AppState {
        case idle
        case recording(startedAt: Date, sourceLabel: String)
        case processing(status: String)
        case downloadingModel(progress: Double)
    }

    private let statusItem: NSStatusItem
    private let popover: NSPopover
    /// "More settings & devices": a panel attached beside the popover (closes with it).
    private var settingsPanel: NSPanel?
    private var settingsPanelContentHeight: CGFloat = 600
    private let popoverModel: PopoverViewModel
    private let settings: AppSettings
    private let recorder: ScreenRecorder
    private let mobileRecorder = MobileRecorder()
    private let recordingHUD = RecordingHUDController()
    private let notifications: NotificationHelper
    private let hotKeys: HotKeyManager
    private let eventRecorder = EventRecorder()
    private let reviewController = ReviewWindowController()
    private var cachedApps: [(bundleID: String, name: String)] = []
    private var cachedLanguages: [(id: String, name: String)] = []

    private var state: AppState = .idle {
        didSet {
            updateStatusItemTitle()
            syncPopoverModel()
            switch state {
            case .idle:
                recordingHUD.hide()
            case .downloadingModel(let progress):
                let pct = Int((progress * 100).rounded())
                recordingHUD.updateProcessing(ProcessingProgress(
                    step: 2,
                    totalSteps: 4,
                    phaseTitle: "Writing your notes",
                    detail: "Downloading voice helper (\(pct)%)…"
                ))
            case .processing, .recording:
                break
            }
        }
    }

    private var recordingTimer: Timer?
    private var popoverOutsideClickMonitors: [Any] = []
    private var appListObserver: NSObjectProtocol?
    /// session.json path + modification date → stats, so the card doesn't re-read the file every sync
    private var cachedBriefStats: (key: String, stats: LatestBriefStats?)?
    private var cachedDisplays: [DisplayOption] = []
    private var cachedMobileDevices: [MobileDevice] = []
    private var selectedMobileDevice: MobileDevice?
    private var lastSummary: String?
    private var activeRecordingMode: RecordingMode = .feedbackOnly
    private var activeCaptureSource: CaptureSource = .desktop(displayID: nil)
    private var isPreparingToStart = false
    /// Transcribes and scans the screen WHILE recording, so the brief is ready soon after Stop.
    private var liveAnalyzer: LiveSessionAnalyzer?
    /// When Record was pressed: names the brief folder and saved videos.
    private var activeRecordingStartedAt: Date?
    /// Design preview only: where flags go instead of a recording.
    private var previewFlag: ((FlagSource, Date) -> Void)?
    private var onboardingController: OnboardingWindowController?
    private var recordingPromptController: RecordingPromptWindowController?
    private var standaloneMenuWindow: NSWindow?
    private var standaloneMenuCloseObserver: NSObjectProtocol?

    init(
        settings: AppSettings,
        recorder: ScreenRecorder,
        notifications: NotificationHelper,
        hotKeys: HotKeyManager
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        self.popoverModel = PopoverViewModel()
        self.settings = settings
        self.recorder = recorder
        self.notifications = notifications
        self.hotKeys = hotKeys

        super.init()

        // Configure custom vintage camera template icon & click action
        if let button = statusItem.button {
            button.image = MenuBarIcon.cameraTemplate
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem.autosaveName = "ReelBriefStatusItem"

        // We close the popover ourselves (see showPopover): clicking the recording pill's FLAG
        // button must NOT close it, otherwise the flagged moment loses what was on screen.
        popover.behavior = .applicationDefined
        popover.delegate = self
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: MenuBarPopoverView(model: popoverModel))

        wirePopoverCallbacks()

        self.recorder.onUnexpectedError = { [weak self] error in
            guard let self else { return }
            self.stopTimer()
            self.recordingHUD.hide()
            self.hotKeys.setFlagShortcutEnabled(false)
            if self.eventRecorder.isRunning {
                _ = self.eventRecorder.stop()
            }
            if let live = self.liveAnalyzer {
                self.liveAnalyzer = nil
                Task.detached { _ = await live.finish(durationSec: 0) }   // stop listening
            }
            self.state = .idle
            if let failure = error as? ScreenRecorderError, let recovered = failure.recoveredRecording {
                // The recording stopped by itself; whatever survived is kept (never processed) and shown
                self.reportUnfinishedRecording(failure, recovered: recovered)
                return
            }
            self.lastSummary = "Stopped: \(error.localizedDescription)"
            self.notifications.notify(
                title: "ReelBrief Error",
                body: error.localizedDescription
            )
        }

        SoundPlayer.shared.isEnabled = { [weak settings] in settings?.soundsEnabled ?? true }

        self.recorder.onDidStartRecording = { [weak self] date in
            self?.activeRecordingStartedAt = date
            self?.eventRecorder.updateStartDate(date)
        }

        updateStatusItemTitle()
        syncPopoverModel()
        refreshSourcesLazily()

        // REELBRIEF_MENU_SNAPSHOT_DIR=<dir>: render the menu window and the settings panel to PNG
        // (design checks without touching the mouse)
        if let dir = ProcessInfo.processInfo.environment["REELBRIEF_MENU_SNAPSHOT_DIR"] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let self else { return }
                @MainActor func render(_ view: some View, _ name: String) {
                    let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
                    renderer.scale = 2
                    if let cg = renderer.cgImage,
                       let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                    }
                }
                if ProcessInfo.processInfo.environment["REELBRIEF_SNAPSHOT_SCENARIOS"] == "all" {
                    self.selectedMobileDevice = nil
                    self.cachedMobileDevices = []
                    self.syncPopoverModel()
                    render(MenuBarPopoverView(model: self.popoverModel), "menu-desktop.png")
                    render(MenuBarPopoverView(model: self.popoverModel, isSettingsPanel: true, flatForSnapshot: true), "settings-desktop.png")

                    let mockDisplay = DisplayOption(displayID: 1, width: 3024, height: 1964, label: "Built-in Display (3024×1964)")
                    let mockIPhone = MobileDevice(id: "mock-iphone", name: "iPhone", kind: .iosDevice, udid: "mock-udid")
                    let mockAndroid = MobileDevice(id: "mock-android", name: "Pixel Phone", kind: .android, isWireless: false)
                    self.cachedDisplays = [mockDisplay]
                    self.settings.selectedDisplayID = mockDisplay.displayID
                    self.cachedMobileDevices = [mockIPhone, mockAndroid]
                    self.selectedMobileDevice = nil
                    self.syncPopoverModel()
                    render(MenuBarPopoverView(model: self.popoverModel), "menu-multi-device.png")

                    self.selectedMobileDevice = mockIPhone
                    self.syncPopoverModel()
                    render(MenuBarPopoverView(model: self.popoverModel), "menu-mobile-iphone.png")
                    render(MenuBarPopoverView(model: self.popoverModel, isSettingsPanel: true, flatForSnapshot: true), "settings-mobile-iphone.png")

                    let step2 = ProcessingProgress(step: 2, totalSteps: 4, phaseTitle: "Writing your notes", detail: "Listening to your voice…")
                    if let png = self.recordingHUD.snapshotProcessingPNG(step2) {
                        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("processing-pill-step2.png"))
                    }
                    let step3 = ProcessingProgress(step: 3, totalSteps: 4, phaseTitle: "Picking screenshots", detail: "Capturing picture 2 of 4…")
                    if let png = self.recordingHUD.snapshotProcessingPNG(step3) {
                        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("processing-pill-step3.png"))
                    }
                } else {
                    if ProcessInfo.processInfo.environment["REELBRIEF_SNAPSHOT_RECORDING"] != nil {
                        self.popoverModel.status = .recording(elapsed: "00:42")   // design check of the recording state
                    }
                    if ProcessInfo.processInfo.environment["REELBRIEF_SNAPSHOT_PROCESSING_PILL"] == "1" {
                        let step2 = ProcessingProgress(step: 2, totalSteps: 4, phaseTitle: "Writing your notes", detail: "Listening to your voice…")
                        if let png = self.recordingHUD.snapshotProcessingPNG(step2) {
                            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("processing-pill-step2.png"))
                        }
                        let step3 = ProcessingProgress(step: 3, totalSteps: 4, phaseTitle: "Picking screenshots", detail: "Capturing picture 2 of 4…")
                        if let png = self.recordingHUD.snapshotProcessingPNG(step3) {
                            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("processing-pill-step3.png"))
                        }
                    }
                    if ProcessInfo.processInfo.environment["REELBRIEF_SNAPSHOT_SELECT_MOBILE"] == "1" {
                        if let firstMobile = self.cachedMobileDevices.first {
                            self.selectedMobileDevice = firstMobile
                        } else {
                            let mock = MobileDevice(id: "mock-iphone", name: "iPhone", kind: .iosDevice, udid: "mock-udid")
                            self.cachedMobileDevices = [mock]
                            self.selectedMobileDevice = mock
                        }
                        self.syncPopoverModel()
                        render(MenuBarPopoverView(model: self.popoverModel), "menu-mobile.png")
                        render(MenuBarPopoverView(model: self.popoverModel, isSettingsPanel: true, flatForSnapshot: true), "settings-panel-mobile.png")
                    } else {
                        render(MenuBarPopoverView(model: self.popoverModel), "menu.png")
                        render(MenuBarPopoverView(model: self.popoverModel, isSettingsPanel: true, flatForSnapshot: true), "settings-panel.png")
                    }
                }
                if ProcessInfo.processInfo.environment["REELBRIEF_SNAPSHOT_EXIT"] == "1" {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    // MARK: - Public Actions (called by HotKeyManager, AppDelegate)

    private var isStatusItemVisible: Bool {
        guard let button = statusItem.button, let window = button.window else { return false }
        return window.occlusionState.contains(.visible) && button.frame.width > 0
    }

    private func currentPresentationState() -> LaunchPresentationState {
        LaunchPresentationState(
            hasCompletedOnboarding: settings.hasCompletedOnboarding,
            wasInSetupBeforeQuit: settings.wasInSetupBeforeQuit,
            screenRecordingGranted: CGPreflightScreenCaptureAccess(),
            previewSetupAsNew: UserDefaults.standard.bool(forKey: "previewSetupAsNew"),
            statusItemVisible: isStatusItemVisible
        )
    }

    private func applyPresentation(for event: LaunchPresentationEvent) {
        let decision = LaunchPresentationRouter.decide(event: event, state: currentPresentationState())
        switch decision {
        case .showSetup:
            showOnboarding()

        case .showMenuPopover(let pulseIcon):
            standaloneMenuWindow?.close()
            syncPopoverModel()
            NSApp.activate(ignoringOtherApps: true)
            if let button = statusItem.button, !popover.isShown {
                showPopover(from: button)
            }
            if pulseIcon && popover.isShown {
                pulseStatusItemIcon()
            }

        case .showStandaloneMenuWindow:
            showStandaloneMenuWindow()

        case .doNothing:
            break
        }
    }

    private func showStandaloneMenuWindow() {
        syncPopoverModel()
        if popover.isShown {
            popover.performClose(nil)
        }
        refreshSourcesLazily()

        if standaloneMenuWindow == nil {
            let hosting = NSHostingController(rootView: MenuBarPopoverView(model: popoverModel))
            let window = NSWindow(contentViewController: hosting)
            window.title = "ReelBrief"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.moveToActiveSpace]
            self.standaloneMenuWindow = window

            let id = ObjectIdentifier(window)
            standaloneMenuCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    DockPresence.closed(id)
                    self?.closeSettingsPanel()
                }
            }
        }

        guard let window = standaloneMenuWindow else { return }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            let size = window.frame.size
            let origin = NSPoint(
                x: visible.maxX - size.width - 16,
                y: visible.maxY - size.height - 12
            )
            window.setFrameOrigin(origin)
        }
        DockPresence.opened(ObjectIdentifier(window))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func showMenuFromReopen() {
        applyPresentation(for: .appReopened)
    }

    private func pulseStatusItemIcon() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let button = statusItem.button else { return }
        button.contentTintColor = .controlAccentColor
        Task { @MainActor in
            for step in 0..<3 {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.22
                    button.animator().alphaValue = 0.45
                }, completionHandler: nil)
                try? await Task.sleep(for: .milliseconds(230))
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.22
                    button.animator().alphaValue = 1.0
                }, completionHandler: nil)
                if step < 2 {
                    try? await Task.sleep(for: .milliseconds(230))
                }
            }
            button.contentTintColor = nil
            button.alphaValue = 1.0
        }
    }

    func showOnboardingIfNeeded() {
        let state = currentPresentationState()
        // Consume wasInSetupBeforeQuit as a one-shot flag so it can never stick across later launches.
        if settings.wasInSetupBeforeQuit {
            settings.wasInSetupBeforeQuit = false
            UserDefaults.standard.synchronize()
        }
        if state.needsSetupOnLaunch {
            applyPresentation(for: .appLaunched)
            return
        }
        // Setup is already done: wait briefly for status item layout, then anchor & reveal
        // (or open the standalone menu window if hidden behind a notch / overflow manager).
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            self?.applyPresentation(for: .appLaunched)
        }
    }

    func showOnboarding() {
        popover.performClose(nil)
        standaloneMenuWindow?.close()
        if onboardingController == nil {
            onboardingController = OnboardingWindowController(
                settings: settings,
                onChooseProjectFolder: { [weak self] in
                    self?.presentProjectFolderPicker(
                        message: "Pick the folder where ReelBrief saves your notes and screenshots."
                    )
                },
                onChooseVideoFolder: { [weak self] in
                    self?.presentVideoOnlyFolderPicker()
                },
                onDidClose: { [weak self] completed in
                    guard let self else { return }
                    self.syncPopoverModel()
                    if completed {
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .milliseconds(150))
                            self?.applyPresentation(for: .setupClosed(completed: true))
                        }
                    } else {
                        self.applyPresentation(for: .setupClosed(completed: false))
                    }
                }
            )
        }
        onboardingController?.show()
    }

    /// Marks "look at this" while recording (⌘⇧8, the HUD Flag button, or the voice command).
    func flagMoment(source: FlagSource = .hotkey, at date: Date = Date()) {
        if let previewFlag {
            previewFlag(source, date)
            return
        }
        guard case .recording = state, activeRecordingMode != .videoOnly else { return }
        let count = eventRecorder.addFlag(source: source, at: date)
        recordingHUD.didFlag(count: count, viaKeys: source == .hotkey)
        SoundPlayer.shared.play(.flag)
    }

    func toggleRecording() {
        switch state {
        case .idle:
            startRecording()
        case .recording:
            stopRecordingAndProcess()
        case .processing, .downloadingModel:
            NSSound.beep()
        }
    }

    // MARK: - Status Item Click & Popover Wiring

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            popover.performClose(nil)
            showRightClickMenu(from: sender)
            return
        }

        if popover.isShown {
            popover.performClose(sender)
        } else {
            syncPopoverModel()
            NSApp.activate(ignoringOtherApps: true)
            showPopover(from: sender)
        }
    }

    /// Shows the popover and closes it on any click outside it, except on the recording pill
    /// (so flagging with the pill keeps the menu on screen) and inside its own dropdown menus.
    private func showPopover(from button: NSStatusBarButton) {
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if UserDefaults.standard.bool(forKey: "previewOpenDrawers") {
            DispatchQueue.main.async { [weak self] in self?.openSettingsPanel() }
        }
        removePopoverMonitors()
        // The app list must match what's on screen now (it used to load once, when the drawer opened)
        refreshSourcesLazily()
        appListObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshAppsOnly() }
        }
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouseDown, handler: { [weak self] _ in
            Task { @MainActor [weak self] in self?.popover.performClose(nil) }
        }) {
            popoverOutsideClickMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mouseDown, handler: { [weak self] event in
            guard let self else { return event }
            let window = event.window
            let isInside = window == nil
                || window === self.popover.contentViewController?.view.window
                || window === self.statusItem.button?.window   // the status item toggles it itself
                || window === self.settingsPanel
                || window?.windowNumber == self.recordingHUD.windowID.map(Int.init)
                || (window?.level ?? .normal) >= .popUpMenu      // the popover's own dropdown menus
            if !isInside {
                self.popover.performClose(nil)
            }
            return event
        }) {
            popoverOutsideClickMonitors.append(local)
        }
    }

    private func closePopoverImmediately() {
        removePopoverMonitors()
        closeSettingsPanel()
        let wasAnimated = popover.animates
        popover.animates = false
        popover.close()
        popover.contentViewController?.view.window?.orderOut(nil)
        popover.animates = wasAnimated
        standaloneMenuWindow?.close()
    }

    private func runFrontmostAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        closePopoverImmediately()
        recordingHUD.hide()
        NSApp.activate(ignoringOtherApps: true)
        alert.window.collectionBehavior = [.moveToActiveSpace]
        alert.window.level = .statusBar
        alert.layout()
        let targetScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? statusItem.button?.window?.screen
            ?? NSScreen.main
        if let visible = targetScreen?.visibleFrame {
            let size = alert.window.frame.size
            let origin = NSPoint(
                x: visible.midX - size.width * 0.5,
                y: visible.midY - size.height * 0.5
            )
            alert.window.setFrameOrigin(origin)
        }
        return alert.runModal()
    }

    private func removePopoverMonitors() {
        popoverOutsideClickMonitors.forEach(NSEvent.removeMonitor)
        popoverOutsideClickMonitors = []
        if let appListObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appListObserver)
            self.appListObserver = nil
        }
    }

    private func showRightClickMenu(from button: NSStatusBarButton) {
        let quickMenu = NSMenu()
        let setupItem = NSMenuItem(title: "How it Works & Setup...", action: #selector(handleShowOnboarding), keyEquivalent: "")
        setupItem.target = self
        quickMenu.addItem(setupItem)
        let aboutItem = NSMenuItem(title: "About ReelBrief", action: #selector(handleShowAbout), keyEquivalent: "")
        aboutItem.target = self
        quickMenu.addItem(aboutItem)
        quickMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit ReelBrief", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        quickMenu.addItem(quitItem)
        statusItem.menu = quickMenu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func wirePopoverCallbacks() {
        popoverModel.onToggleRecording = { [weak self] in
            self?.toggleRecording()
        }
        popoverModel.onSelectMode = { [weak self] mode in
            guard let self else { return }
            self.settings.lastRecordingMode = mode
            self.syncPopoverModel()
        }
        popoverModel.onChooseSaveFolder = { [weak self] in
            guard let self else { return }
            self.closePopoverImmediately()
            if self.settings.lastRecordingMode == .videoOnly {
                self.presentVideoOnlyFolderPicker()
            } else {
                self.presentProjectFolderPicker()
            }
            self.syncPopoverModel()
        }
        popoverModel.onToggleMic = { [weak self] in
            guard let self else { return }
            self.settings.captureMic.toggle()
            self.syncPopoverModel()
        }
        popoverModel.onToggleSystemAudio = { [weak self] in
            guard let self else { return }
            self.settings.captureSystemAudio.toggle()
            self.syncPopoverModel()
        }
        popoverModel.onCopyPrompt = { [weak self] in
            self?.copyAgentPrompt()
        }
        popoverModel.onCopyInstallPrompt = { [weak self] in
            self?.copyInstallPrompt()
        }
        popoverModel.onCopyInstallCommand = { [weak self] in
            self?.copyInstallCommand()
        }
        popoverModel.onRecheckDependencies = { [weak self] in
            self?.syncPopoverModel()
        }
        popoverModel.onOpenLatestFeedback = { [weak self] in
            self?.openLatestFeedback()
        }
        popoverModel.onOpenLatestVideo = { [weak self] in
            self?.openLatestVideo()
        }
        popoverModel.onRefreshSources = { [weak self] in
            self?.refreshSourcesLazily()
        }
        popoverModel.onSelectDisplay = { [weak self] displayID in
            guard let self else { return }
            self.selectedMobileDevice = nil
            self.settings.selectedDisplayID = displayID
            self.syncPopoverModel()
        }
        popoverModel.onSelectMobileDevice = { [weak self] device in
            guard let self else { return }
            self.selectedMobileDevice = device
            self.syncPopoverModel()
        }
        popoverModel.onSelectSensitivity = { [weak self] preset in
            guard let self else { return }
            self.settings.sensitivity = preset
            self.syncPopoverModel()
        }
        popoverModel.onToggleAskBefore = { [weak self] in
            guard let self else { return }
            self.settings.askBeforeRecording.toggle()
            self.syncPopoverModel()
        }
        popoverModel.onDownloadModel = { [weak self] in
            self?.downloadVoiceModel()
        }
        popoverModel.onDownloadAndroidTools = { [weak self] in
            self?.downloadAndroidTools()
        }
        popoverModel.onShowOnboarding = { [weak self] in
            self?.showOnboarding()
        }
        popoverModel.onShowAbout = { [weak self] in
            self?.showAbout()
        }
        popoverModel.onReviewLatest = { [weak self] in
            self?.popover.performClose(nil)
            self?.showReviewForLatest()
        }
        popoverModel.onToggleLogClicks = { [weak self] in
            guard let self else { return }
            self.settings.logClicks.toggle()
            self.syncPopoverModel()
        }
        popoverModel.onToggleNameClicks = { [weak self] in
            guard let self else { return }
            self.settings.nameClicks.toggle()
            if self.settings.nameClicks && !EventRecorder.isAccessibilityTrusted {
                EventRecorder.requestAccessibility()
            }
            self.syncPopoverModel()
        }
        popoverModel.onSelectOnlyApp = { [weak self] bundleID, name in
            guard let self else { return }
            self.settings.onlyAppBundleID = bundleID
            self.settings.onlyAppName = name
            self.syncPopoverModel()
        }
        popoverModel.onToggleSettingsPanel = { [weak self] in
            guard let self else { return }
            if self.popoverModel.settingsPanelOpen { self.closeSettingsPanel() } else { self.openSettingsPanel() }
        }
        popoverModel.onSettingsPanelContentHeight = { [weak self] height in
            guard let self, abs(height - self.settingsPanelContentHeight) > 0.5 else { return }
            self.settingsPanelContentHeight = height
            self.positionSettingsPanel()
        }
        popoverModel.onToggleSubtitles = { [weak self] in
            guard let self else { return }
            self.settings.saveSubtitles.toggle()
            self.popoverModel.saveSubtitles = self.settings.saveSubtitles
        }
        popoverModel.onToggleCompatibleVideo = { [weak self] in
            guard let self else { return }
            self.settings.compatibleVideo.toggle()
            self.popoverModel.compatibleVideo = self.settings.compatibleVideo
        }
        popoverModel.onToggleSounds = { [weak self] in
            guard let self else { return }
            self.settings.soundsEnabled.toggle()
            self.syncPopoverModel()
        }
        popoverModel.onToggleReviewAfter = { [weak self] in
            guard let self else { return }
            self.settings.reviewAfterRecording.toggle()
            self.syncPopoverModel()
        }
        popoverModel.onSelectLanguage = { [weak self] identifier in
            guard let self else { return }
            self.settings.speechLanguage = identifier
            self.syncPopoverModel()
        }
        popoverModel.onDismissMenuBarHint = { [weak self] in
            guard let self else { return }
            self.settings.hasDismissedMenuBarHint = true
            self.popoverModel.showMenuBarHint = false
        }
        popoverModel.onQuit = {
            NSApp.terminate(nil)
        }
    }

    private func syncPopoverModel() {
        switch state {
        case .idle:
            popoverModel.status = .ready
        case .recording(let startedAt, _):
            let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
            popoverModel.status = .recording(elapsed: String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
        case .processing(let label):
            popoverModel.status = .processing(label: label)
        case .downloadingModel(let progress):
            popoverModel.status = .downloading(percent: Int((progress * 100.0).rounded()))
        }

        popoverModel.selectedMode = settings.lastRecordingMode
        popoverModel.captureMic = settings.captureMic
        popoverModel.captureSystemAudio = settings.captureSystemAudio
        popoverModel.askBeforeRecording = settings.askBeforeRecording
        popoverModel.sensitivity = settings.sensitivity
        popoverModel.effectiveProjectURL = settings.effectiveProjectURL
        popoverModel.isUsingDefaultProjectFolder = settings.isUsingDefaultProjectFolder
        popoverModel.videoOnlyDirectory = settings.videoOnlyOutputDirectory
        popoverModel.isUsingDefaultVideoFolder = settings.isUsingDefaultVideoFolder
        popoverModel.lastSummary = lastSummary
        popoverModel.screenRecordingGranted = CGPreflightScreenCaptureAccess()
        popoverModel.microphoneGranted = (AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
        popoverModel.dependencyStatus = DependencyChecker.check()
        popoverModel.voiceModelInstalled = ModelDownloader.isModelInstalled()
        popoverModel.displays = cachedDisplays
        popoverModel.selectedDisplayID = settings.selectedDisplayID
        popoverModel.mobileDevices = cachedMobileDevices
        popoverModel.selectedMobileDevice = selectedMobileDevice
        popoverModel.isSelectedMobileDeviceConnected = selectedMobileDevice.map { selected in
            cachedMobileDevices.contains(where: { $0.id == selected.id && $0.kind == selected.kind })
        } ?? true
        popoverModel.hasIdeviceSyslog = DeviceDiscovery.findIdeviceSyslog() != nil
        popoverModel.reviewAfterRecording = settings.reviewAfterRecording
        popoverModel.soundsEnabled = settings.soundsEnabled
        popoverModel.compatibleVideo = settings.compatibleVideo
        popoverModel.saveSubtitles = settings.saveSubtitles
        popoverModel.showMenuBarHint = !settings.hasDismissedMenuBarHint && settings.hasCompletedOnboarding
        popoverModel.logClicks = settings.logClicks
        popoverModel.nameClicks = settings.nameClicks
        popoverModel.accessibilityGranted = EventRecorder.isAccessibilityTrusted
        popoverModel.onlyAppBundleID = settings.onlyAppBundleID
        popoverModel.onlyAppName = settings.onlyAppName
        popoverModel.recordableApps = cachedApps
        popoverModel.speechLanguage = settings.speechLanguage
        popoverModel.speechLanguages = cachedLanguages
        popoverModel.latestSessionExists = settings.latestSessionURL.map {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("session.json").path)
        } ?? false
        popoverModel.latestResult = computeLatestResult()
        popoverModel.lastError = lastSummary?.hasPrefix("Stopped") == true || lastSummary?.hasPrefix("Failed") == true
            ? lastSummary : nil

        let latestURL = settings.effectiveProjectURL
            .appendingPathComponent("feedback", isDirectory: true)
            .appendingPathComponent("latest", isDirectory: true)
        popoverModel.latestFeedbackExists = FileManager.default.fileExists(atPath: latestURL.path)

        if let latestVideo = settings.latestVideoURL {
            popoverModel.latestVideoExists = FileManager.default.fileExists(atPath: latestVideo.path)
        } else {
            popoverModel.latestVideoExists = false
        }
    }

    /// The newest brief or video ReelBrief made, wherever it was saved (not just in the current save folder).
    private func computeLatestResult() -> LatestResult? {
        let fm = FileManager.default
        func modified(_ url: URL) -> Date? {
            (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        var brief: (Date, LatestResult)?
        if let dir = settings.latestSessionURL {
            let json = dir.appendingPathComponent("session.json")
            let md = dir.appendingPathComponent("FEEDBACK.md")
            if fm.fileExists(atPath: md.path), let date = modified(json) ?? modified(md) {
                let key = "\(json.path)@\(date.timeIntervalSince1970)"
                let stats: LatestBriefStats?
                if let cached = cachedBriefStats, cached.key == key {
                    stats = cached.stats
                } else {
                    stats = (try? SessionMetadata.load(from: json)).map {
                        LatestBriefStats(notes: $0.activeNotes.count, flagged: $0.flaggedCount, images: $0.imageCount, finishedAt: date)
                    }
                    cachedBriefStats = (key, stats)
                }
                // Folder name of the project, not of the dated session: …/<project>/feedback/<date>
                let project = dir.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                brief = (date, .brief(stats: stats, folderName: project, finishedAt: date))
            }
        }
        var video: (Date, LatestResult)?
        if let url = settings.latestVideoURL, fm.fileExists(atPath: url.path),
           let date = modified(url),
           // A Brief + Video recording keeps its video inside the session folder; the brief card covers it
           settings.latestSessionURL.map({ !url.path.hasPrefix($0.path) }) ?? true {
            video = (date, .video(name: url.lastPathComponent, finishedAt: date))
        }
        switch (brief, video) {
        case let (b?, v?): return b.0 >= v.0 ? b.1 : v.1
        case let (b?, nil): return b.1
        case let (nil, v?): return v.1
        default: return nil
        }
    }

    // MARK: - Status Bar Visuals

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }
        switch state {
        case .idle:
            button.image = MenuBarIcon.cameraTemplate
            button.title = ""
            button.toolTip = "ReelBrief — Ready (\(HotKeyManager.defaultShortcutDisplay) to record)"
        case .recording(let startedAt, let sourceLabel):
            let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
            let timeStr = String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
            button.image = MenuBarIcon.cameraTemplate
            button.title = " 🔴 \(timeStr)"
            button.toolTip = "ReelBrief — Recording \(sourceLabel) (\(HotKeyManager.defaultShortcutDisplay) to stop)"
            recordingHUD.update(elapsedSeconds: elapsed)
        case .processing(let status):
            button.image = MenuBarIcon.cameraTemplate
            button.title = " ⏳"
            button.toolTip = "ReelBrief — \(status)"
        case .downloadingModel(let progress):
            let pct = Int((progress * 100.0).rounded())
            button.image = MenuBarIcon.cameraTemplate
            button.title = " \(pct)%"
            button.toolTip = "Downloading voice model..."
        }
    }

    // MARK: - Recording & Processing Lifecycle

    private var currentCaptureSource: CaptureSource {
        if let mobile = selectedMobileDevice {
            if let refreshed = cachedMobileDevices.first(where: { $0.id == mobile.id && $0.kind == mobile.kind }) {
                return refreshed.captureSource
            }
            return mobile.captureSource
        }
        return .desktop(displayID: settings.selectedDisplayID)
    }

    private func startRecording() {
        guard !isPreparingToStart else { return }
        closePopoverImmediately()
        if let selected = selectedMobileDevice {
            isPreparingToStart = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isPreparingToStart = false }
                let devices = await DeviceDiscovery.discoverMobileDevices()
                self.cachedMobileDevices = devices
                guard let connected = devices.first(where: { $0.id == selected.id && $0.kind == selected.kind }) else {
                    self.syncPopoverModel()
                    if self.confirmSwitchFromDisconnectedDevice(name: selected.name) {
                        self.selectedMobileDevice = nil
                        self.syncPopoverModel()
                        self.continueStartRecording(source: .desktop(displayID: self.settings.selectedDisplayID))
                    }
                    return
                }
                self.selectedMobileDevice = connected
                self.syncPopoverModel()

                if case .iosDevice = connected.captureSource {
                    let allowed = await self.ensureCameraAccessForIOSDevice()
                    guard allowed else { return }
                }
                self.continueStartRecording(source: connected.captureSource)
            }
            return
        }

        continueStartRecording(source: .desktop(displayID: settings.selectedDisplayID))
    }

    private func continueStartRecording(source: CaptureSource) {
        if !source.isMobile && !CGPreflightScreenCaptureAccess() {
            showOnboarding()
            return
        }

        if settings.askBeforeRecording {
            if recordingPromptController == nil {
                recordingPromptController = RecordingPromptWindowController()
            }
            recordingPromptController?.show(initialMode: settings.lastRecordingMode) { [weak self] mode, dontAskAgain in
                guard let self else { return }
                self.settings.lastRecordingMode = mode
                if dontAskAgain {
                    self.settings.askBeforeRecording = false
                }
                self.beginRecording(mode: mode, source: source)
            }
            return
        }

        beginRecording(mode: settings.lastRecordingMode, source: source)
    }

    private func confirmSwitchFromDisconnectedDevice(name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "\(name) isn't connected"
        alert.informativeText = "Plug it back in (or reconnect Wi-Fi) and try again, or switch back to recording your Mac screen."
        alert.addButton(withTitle: "Switch to Mac Screen")
        alert.addButton(withTitle: "Cancel")
        return runFrontmostAlert(alert) == .alertFirstButtonReturn
    }

    private func ensureCameraAccessForIOSDevice() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            let alert = NSAlert()
            alert.messageText = "Allow Access to Record Your iPhone Screen"
            alert.informativeText = "macOS groups a plugged-in iPhone screen under Camera permission. ReelBrief never uses your Mac’s webcam — it only reads the picture from your iPhone over the cable.\n\nClick Continue, then choose Allow on the next Apple prompt."
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Cancel")
            guard runFrontmostAlert(alert) == .alertFirstButtonReturn else { return false }
            return await AVCaptureDevice.requestAccess(for: .video)
        case .denied, .restricted:
            let alert = NSAlert()
            alert.messageText = "iPhone Screen Access Is Turned Off"
            alert.informativeText = "macOS groups a plugged-in iPhone screen under Camera in Privacy & Security. ReelBrief never turns on your Mac’s webcam.\n\nTurn on ReelBrief under Camera to record your iPhone screen."
            alert.addButton(withTitle: "Open Privacy Settings")
            alert.addButton(withTitle: "Cancel")
            if runFrontmostAlert(alert) == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                NSWorkspace.shared.open(url)
            }
            return false
        @unknown default:
            return false
        }
    }

    private func confirmScreenCaptureBypassNoticeIfNeeded() -> Bool {
        guard !settings.hasSeenScreenCaptureBypassNotice else { return true }
        let alert = NSAlert()
        alert.messageText = "Heads Up: One More Apple Prompt"
        alert.informativeText = """
        Next, macOS may show a popup saying ReelBrief is asking to “bypass the system private window picker and directly access your screen and audio.”

        That sounds scary, but it is Apple’s normal permission prompt for every 1-click Mac screen recorder (and macOS may re-ask about once a month). Everything stays private on your Mac — nothing is uploaded.

        Click Continue, then choose Allow on Apple’s popup.
        """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard runFrontmostAlert(alert) == .alertFirstButtonReturn else { return false }
        settings.hasSeenScreenCaptureBypassNotice = true
        return true
    }

    private func beginRecording(mode: RecordingMode, source: CaptureSource, wholeScreenThisTime: Bool = false) {
        if !source.isMobile && !confirmScreenCaptureBypassNoticeIfNeeded() {
            return
        }
        if !settings.hasDismissedMenuBarHint {
            settings.hasDismissedMenuBarHint = true
            popoverModel.showMenuBarHint = false
        }
        // Starting takes a moment: until it is done no second recording can be started from the menu or the shortcut
        state = .processing(status: "Starting...")
        activeRecordingMode = mode
        activeRecordingStartedAt = Date()   // refined when the first frame is written
        activeCaptureSource = source

        let captureMic = settings.captureMic
        let captureSystemAudio = settings.captureSystemAudio

        // Show sleek floating HUD pill BEFORE starting ScreenCaptureKit so its windowID
        // can be excluded from SCContentFilter (invisible in the recorded video!).
        let targetDisplayID: CGDirectDisplayID?
        if case .desktop(let displayID) = source {
            targetDisplayID = displayID
        } else {
            targetDisplayID = nil
        }
        let allowsFlags = mode != .videoOnly
        // The What to Record choice applies to desktop recordings only (phones always capture their full screen)
        let onlyApp = (source.isMobile || wholeScreenThisTime) ? nil : settings.onlyAppBundleID
        let hudWindowID = recordingHUD.show(
            onDisplayID: targetDisplayID,
            sourceLabel: onlyApp != nil ? (settings.onlyAppName ?? source.shortLabel) : source.shortLabel,
            showsFlag: allowsFlags,
            // The pill reports the moment the button went down, a beat before anything the click closes
            onFlag: { [weak self] pressedAt in self?.flagMoment(source: .button, at: pressedAt) },
            onStop: { [weak self] in self?.stopRecordingAndProcess() }
        )
        let excludedIDs: Set<CGWindowID> = hudWindowID.map { [$0] } ?? []
        let logClicks = settings.logClicks
        let nameClicks = settings.nameClicks

        // Start the slow work now instead of after Stop (desktop briefs only; phones are recorded by other tools)
        var live: LiveSessionAnalyzer?
        // Video only: listen too when subtitles are on (speech only matters; the brief isn't made)
        if !source.isMobile, allowsFlags || (settings.saveSubtitles && captureMic) {
            let analyzer = LiveSessionAnalyzer()
            if captureMic {
                analyzer.beginSpeech(languageIdentifier: settings.speechLanguage,
                                     vocabularyHints: liveVocabulary(onlyAppName: onlyApp == nil ? nil : settings.onlyAppName))
            }
            live = analyzer
        }
        liveAnalyzer = live

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                switch source {
                case .desktop(let displayID):
                    let requestedAt = Date()
                    let info = try await self.recorder.startRecording(
                        displayID: displayID,
                        captureMic: captureMic,
                        captureSystemAudio: captureSystemAudio,
                        excludedWindowIDs: excludedIDs,
                        onlyAppBundleID: onlyApp,
                        liveAnalyzer: live
                    )
                    if allowsFlags {
                        self.eventRecorder.start(
                            startDate: requestedAt,
                            mapping: .init(frame: info.displayFrame, videoSize: info.videoSize),
                            logClicks: logClicks,
                            nameClicks: nameClicks
                        )
                    }
                case .android, .iosDevice, .iosSimulator:
                    let startEpoch = try await self.mobileRecorder.startRecording(
                        source: source,
                        captureMic: captureMic
                    )
                    let startDate = Date(timeIntervalSince1970: startEpoch)
                    self.activeRecordingStartedAt = startDate
                    if allowsFlags {
                        self.eventRecorder.start(startDate: startDate, mapping: nil, logClicks: false, nameClicks: false)
                    }
                }
                if allowsFlags {
                    self.hotKeys.setFlagShortcutEnabled(true)
                }
                self.state = .recording(startedAt: Date(), sourceLabel: source.shortLabel)
                SoundPlayer.shared.play(.recStart)
                self.startTimer()
            } catch ScreenRecorderError.selectedAppNotRunning(let bundleID) {
                // Stop the listening that began with this attempt, so a retry starts clean
                let abandoned = self.liveAnalyzer
                self.liveAnalyzer = nil
                self.recordingHUD.hide()
                _ = self.eventRecorder.stop()
                self.hotKeys.setFlagShortcutEnabled(false)
                // Still "starting" until the listening has stopped and the alert is answered, so the shortcut
                // can't begin a second recording in between
                _ = await abandoned?.finish(durationSec: 0)
                let name = self.settings.onlyAppBundleID == bundleID ? (self.settings.onlyAppName ?? "The app you picked") : "The app you picked"
                self.lastSummary = "\(name) isn't open"
                if self.confirmRecordWholeScreen(appName: name) {
                    self.beginRecording(mode: mode, source: source, wholeScreenThisTime: true)
                } else {
                    self.state = .idle
                }
            } catch {
                let abandoned = self.liveAnalyzer
                self.liveAnalyzer = nil
                self.recordingHUD.hide()
                _ = self.eventRecorder.stop()
                self.hotKeys.setFlagShortcutEnabled(false)
                _ = await abandoned?.finish(durationSec: 0)
                self.state = .idle
                self.lastSummary = "Start failed: \(error.localizedDescription)"
                self.notifications.notify(
                    title: "Could Not Start Recording",
                    body: error.localizedDescription
                )
            }
        }
    }

    /// Words that help live speech recognition: the project's name and the apps that are open.
    private func liveVocabulary(onlyAppName: String?) -> [String] {
        var hints = [settings.effectiveProjectURL.lastPathComponent]
        if let onlyAppName { hints.append(onlyAppName) }
        hints += NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
            .prefix(15)
        return hints
    }

    /// The app picked in What to Record isn't open. Nothing was recorded; the user decides.
    private func confirmRecordWholeScreen(appName: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "\(appName) isn't open"
        alert.informativeText = "Open it and record again, or record the whole screen this time."
        alert.addButton(withTitle: "Record Whole Screen")
        alert.addButton(withTitle: "Cancel")
        return runFrontmostAlert(alert) == .alertFirstButtonReturn
    }

    private func stopRecordingAndProcess() {
        // Only a recording can be stopped: not one that is still starting, and not one that is already being finished
        guard case .recording = state else { return }
        SoundPlayer.shared.play(.recStop)
        stopTimer()
        hotKeys.setFlagShortcutEnabled(false)
        let eventLog: RecordingEventLog? = eventRecorder.isRunning ? eventRecorder.stop() : nil
        let mode = activeRecordingMode
        let wantsSubtitles = settings.saveSubtitles
        if mode == .videoOnly {
            let total = wantsSubtitles ? 2 : 1
            recordingHUD.showProcessing(ProcessingProgress(
                step: 1,
                totalSteps: total,
                phaseTitle: "Saving your video",
                detail: "Finishing your recording…"
            ))
        } else {
            recordingHUD.showProcessing(ProcessingProgress(
                step: 1,
                totalSteps: 4,
                phaseTitle: "Finishing video",
                detail: "Saving your recording…"
            ))
        }
        state = .processing(status: "Finishing video...")
        let source = activeCaptureSource
        let videoOnlyDir = settings.videoOnlyOutputDirectory
        let sensitivity = settings.sensitivity
        let live = liveAnalyzer
        liveAnalyzer = nil
        let startedAt = activeRecordingStartedAt

        Task { @MainActor [weak self] in
            guard let self else { return }

            let videoURL: URL
            var separateAudioURL: URL?
            var deviceLogURL: URL?
            var deviceLogPlatform: DeviceLogPlatform?
            var recordingStartEpoch: Double?
            var speechTracks: SpeechTrackSource = .labeledMicrophone
            var audioNotice: String?
            // Whether this recording was meant to have a microphone track (for telling "no speech" from "no microphone")
            var microphoneRequested = false
            let sourceLabel = source.sourceLabel

            do {
                if source.isMobile {
                    let output = try await self.mobileRecorder.stopRecording()
                    videoURL = output.videoURL
                    separateAudioURL = output.audioURL
                    deviceLogURL = output.logURL
                    deviceLogPlatform = output.logPlatform
                    recordingStartEpoch = output.recordingStartEpoch
                    microphoneRequested = output.audioURL != nil
                } else {
                    let result = try await self.recorder.stopRecording()
                    videoURL = result.videoURL
                    speechTracks = result.speechTracks
                    audioNotice = result.audio.missingNotice
                    microphoneRequested = result.audio.requestedMicrophone
                }
            } catch let error as ScreenRecorderError where error.recoveredRecording != nil {
                // The screen was recorded but the finished file couldn't be put together; whatever survived is kept
                // (never processed, never deleted) and shown: the video and its separate sound files
                if let live { Task.detached { _ = await live.finish(durationSec: 0) } }
                self.state = .idle
                if let recovered = error.recoveredRecording {
                    self.reportUnfinishedRecording(error, recovered: recovered)
                }
                return
            } catch {
                if let live { Task.detached { _ = await live.finish(durationSec: 0) } }   // stop listening
                self.state = .idle
                self.lastSummary = "Stop failed: \(error.localizedDescription)"
                let alert = NSAlert()
                alert.messageText = "Could Not Save Recording"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                _ = self.runFrontmostAlert(alert)
                self.notifications.notify(
                    title: "Recording Error",
                    body: error.localizedDescription
                )
                return
            }

            if mode == .videoOnly {
                var subtitleWords: [TranscriptWord] = []
                if let live {
                    self.recordingHUD.updateProcessing(ProcessingProgress(
                        step: wantsSubtitles ? 2 : 1,
                        totalSteps: wantsSubtitles ? 2 : 1,
                        phaseTitle: wantsSubtitles ? "Writing subtitles" : "Saving your video",
                        detail: wantsSubtitles ? "Listening to your voice…" : "Almost done…"
                    ))
                    self.state = .processing(status: "Saving subtitles...")
                    subtitleWords = await live.finish(durationSec: 0).transcript?.words ?? []
                }
                var subtitleOutcome: SubtitleOutcome = wantsSubtitles ? .noSpeech : .notRequested
                let subtitleSource: SpeechTrackSource = separateAudioURL != nil ? .importedFile : speechTracks
                if subtitleWords.isEmpty, wantsSubtitles {
                    // Live speech wasn't available (older macOS, or the language isn't installed yet):
                    // write the words from the microphone track after recording instead
                    self.recordingHUD.updateProcessing(ProcessingProgress(
                        step: 2,
                        totalSteps: 2,
                        phaseTitle: "Writing subtitles",
                        detail: "Listening to your voice…"
                    ))
                    self.state = .processing(status: "Writing subtitles...")
                    let audioSource = separateAudioURL ?? videoURL
                    switch await MediaReader.speechAudio(in: audioSource, source: subtitleSource) {
                    case .available:
                        do {
                            subtitleWords = try await self.transcribeMicrophoneForSubtitles(audioURL: audioSource, source: subtitleSource, language: self.settings.speechLanguage)
                        } catch {
                            subtitleOutcome = .failed(error.localizedDescription)
                        }
                    case .noMicrophone:
                        subtitleOutcome = .noMicrophone(requested: microphoneRequested)
                    case .unreadable(let reason):
                        // Not the same as "no microphone": the recording itself could not be read
                        subtitleOutcome = .failed("the recording could not be read (\(reason))")
                    }
                }
                let saved = await self.saveVideoOnly(
                    videoURL: videoURL, audioURL: separateAudioURL, outputDir: videoOnlyDir, startedAt: startedAt,
                    subtitleWords: subtitleWords, subtitles: subtitleOutcome
                )
                if let audioNotice {
                    self.notifications.notify(title: "Some Sound Is Missing", body: audioNotice)
                }
                // The microphone file is dealt with inside saveVideoOnly: it is only deleted once it is in the video or beside it
                if saved, let deviceLogURL { try? FileManager.default.removeItem(at: deviceLogURL) }
                return
            }

            let projectURL = self.settings.effectiveProjectURL
            try? FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)

            let language = self.settings.speechLanguage
            self.state = .processing(status: "Processing...")
            var liveResults: LiveSessionAnalyzer.Results?
            if let live, let duration = try? await MediaReader.duration(of: videoURL) {
                // What was already done while recording; anything missing is done now, as before
                liveResults = await live.finish(durationSec: duration)
            }

            // Speech tools are only needed when there is microphone audio that live listening didn't already cover
            let liveWordsMissing = liveResults?.transcript?.words.isEmpty ?? true
            let hasMicAudio = await MediaReader.hasSpeechAudio(
                separateAudioURL ?? videoURL,
                source: separateAudioURL != nil ? .importedFile : speechTracks
            )
            let needsSpeechTools = liveWordsMissing && hasMicAudio
            if needsSpeechTools {
                let appleCanTranscribe = await SpeechTranscription.appleSupports(languageIdentifier: language)
                if !appleCanTranscribe && !DependencyChecker.check().hasWhisperCLI {
                    self.state = .idle
                    self.lastSummary = "Needs speech-to-text"
                    let kept = self.keepUnprocessedRecording(
                        videoURL: videoURL, extraFiles: [separateAudioURL, deviceLogURL].compactMap { $0 }
                    )
                    SoundPlayer.shared.play(.problem)
                    self.notifications.notify(
                        title: "Speech Recognition Missing",
                        body: "This Mac has no built-in speech recognition for this language, so the recording was not processed. Install Whisper (ReelBrief › Setup), then run the recording through reelbrief-process. \(kept)"
                    )
                    return
                }
                if !appleCanTranscribe && !ModelDownloader.isModelInstalled() {
                    self.state = .downloadingModel(progress: 0)
                    do {
                        _ = try await ModelDownloader.ensureModelInstalled { [weak self] progress in
                            Task { @MainActor [weak self] in
                                self?.state = .downloadingModel(progress: progress)
                            }
                        }
                    } catch {
                        self.state = .idle
                        self.lastSummary = "Download failed: \(error.localizedDescription)"
                        let kept = self.keepUnprocessedRecording(
                            videoURL: videoURL, extraFiles: [separateAudioURL, deviceLogURL].compactMap { $0 }
                        )
                        SoundPlayer.shared.play(.problem)
                        self.notifications.notify(
                            title: "Voice Model Download Failed",
                            body: "\(error.localizedDescription) The recording was not processed. \(kept)"
                        )
                        return
                    }
                }
            }

            self.state = .processing(status: "Processing...")

            var config = ProcessingConfig(
                videoURL: videoURL,
                projectDirectory: projectURL,
                modelPath: nil,
                keepRawVideo: (mode == .feedbackAndVideo),
                sensitivity: sensitivity,
                engine: .automatic,
                languageIdentifier: language,
                separateAudioURL: separateAudioURL,
                deviceLogURL: deviceLogURL,
                deviceLogPlatform: deviceLogPlatform,
                recordingStartEpoch: recordingStartEpoch,
                sourceLabel: sourceLabel,
                eventLog: eventLog
            )
            config.writeSubtitles = self.settings.saveSubtitles
            config.speechTracks = speechTracks
            config.recordingStartedAt = startedAt
            if let results = liveResults {
                config.liveTranscript = results.transcript
                config.liveFrames = results.frames.isEmpty ? nil : results.frames
            }

            let processingTask = Task.detached(priority: .userInitiated) { [weak self] in
                let processor = SessionProcessor()
                return try await processor.process(config: config) { [weak self] stage in
                    let progress = Self.processingProgress(for: stage)
                    Task { @MainActor [weak self] in
                        self?.recordingHUD.updateProcessing(progress)
                        self?.state = .processing(status: "\(progress.phaseTitle)…")
                    }
                }
            }

            do {
                let result = try await processingTask.value
                if let separateAudioURL { try? FileManager.default.removeItem(at: separateAudioURL) }
                if let deviceLogURL { try? FileManager.default.removeItem(at: deviceLogURL) }

                let meta = result.metadata
                let notes = meta.activeNotes.count
                let flagged = meta.flaggedCount
                self.settings.latestSessionURL = result.sessionDirectory
                if mode == .feedbackAndVideo {
                    if let kept = SessionProcessor.keptVideo(in: result.sessionDirectory) {
                        self.settings.latestVideoURL = kept
                    }
                }
                self.lastSummary = "Last: \(notes) note\(notes == 1 ? "" : "s")" + (flagged > 0 ? " · \(flagged) flagged" : "") + " · \(meta.imageCount) images"
                self.state = .idle
                self.notifications.notify(
                    title: "Brief Ready",
                    body: "\(notes) note\(notes == 1 ? "" : "s")\(flagged > 0 ? " (\(flagged) flagged)" : "") and \(meta.imageCount) screenshots saved in \(projectURL.lastPathComponent)."
                )
                // After the notification's own sound, not on top of it
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    SoundPlayer.shared.play(.briefReady)
                }
                if let audioNotice {
                    self.notifications.notify(title: "Some Sound Is Missing", body: audioNotice)
                }
                if self.settings.reviewAfterRecording {
                    self.showReview(sessionDirectory: result.sessionDirectory)
                }
            } catch {
                self.lastSummary = "Failed: \(error.localizedDescription)"
                self.state = .idle
                let kept = self.keepUnprocessedRecording(
                    videoURL: videoURL, extraFiles: [separateAudioURL, deviceLogURL].compactMap { $0 }
                )
                SoundPlayer.shared.play(.problem)
                self.notifications.notify(
                    title: "Processing Failed",
                    body: "\(error.localizedDescription) \(kept)"
                )
            }
        }
    }

    private nonisolated static func processingProgress(for stage: ProcessingStage) -> ProcessingProgress {
        switch stage {
        case .preparingSpeech:
            return ProcessingProgress(step: 2, totalSteps: 4, phaseTitle: "Writing your notes", detail: "Getting speech ready (one time)…")
        case .extractingAudio:
            return ProcessingProgress(step: 2, totalSteps: 4, phaseTitle: "Writing your notes", detail: "Getting your voice ready…")
        case .transcribing:
            return ProcessingProgress(step: 2, totalSteps: 4, phaseTitle: "Writing your notes", detail: "Listening to your voice…")
        case .scanningVideo:
            return ProcessingProgress(step: 3, totalSteps: 4, phaseTitle: "Picking screenshots", detail: "Spotting what changed on screen…")
        case .analyzingFrames(let current, let total):
            return ProcessingProgress(step: 3, totalSteps: 4, phaseTitle: "Picking screenshots", detail: "Capturing picture \(current) of \(total)…")
        case .writingReport:
            return ProcessingProgress(step: 4, totalSteps: 4, phaseTitle: "Saving your brief", detail: "Putting notes & pictures together…")
        case .cleaningUp:
            return ProcessingProgress(step: 4, totalSteps: 4, phaseTitle: "Saving your brief", detail: "Almost done…")
        }
    }

    /// Subtitles for Video Only when live listening produced nothing. Never downloads a voice model:
    /// without a usable engine the video is simply saved without subtitles.
    private func transcribeMicrophoneForSubtitles(audioURL: URL, source: SpeechTrackSource, language: String?) async throws -> [TranscriptWord] {
        let appleCanTranscribe = await SpeechTranscription.appleSupports(languageIdentifier: language)
        let whisperPath = DependencyChecker.findExecutable("whisper-cli")
        if !appleCanTranscribe {
            guard whisperPath != nil else {
                throw FeedbackError.speechUnavailable("Whisper (whisper-cli) is not installed. Install it in ReelBrief › Setup.")
            }
            let modelURL = ModelDownloader.resolveModelURL()
            guard ModelDownloader.isModelInstalled() else {
                throw FeedbackError.missingModel(modelURL)
            }
        }
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("reelbrief-subtitles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        // Only the microphone track is decoded; transcribe() reuses this file
        try await MediaReader.extractAudioWAV(from: audioURL, to: workDir.appendingPathComponent("audio.wav"), source: source)
        let output = try await SpeechTranscription.transcribe(
            audioURL: audioURL,
            engine: .automatic,
            languageIdentifier: language,
            vocabularyHints: [],
            whisperPath: whisperPath ?? "",
            whisperModelURL: nil,
            workingDir: workDir
        )
        return output.words
    }

    /// A recording that could not be finished. What survived is kept (never processed) and shown, in plain words.
    /// Only a video that plays is called "saved"; partial data and sound alone are named as what they are.
    private func reportUnfinishedRecording(_ error: ScreenRecorderError, recovered: RecoveredRecording) {
        let kept = recovered.locations
        lastSummary = recovered.summary
        SoundPlayer.shared.play(.problem)
        notifications.notify(title: recovered.notificationTitle, body: error.localizedDescription)
        if !kept.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(kept) }
    }

    /// What became of the subtitles of a Video Only recording, in words for the user.
    private enum SubtitleOutcome {
        case notRequested
        case written
        /// Nothing was said (or nothing the speech engine could make out).
        case noSpeech
        /// There was no microphone track to listen to; `requested` is whether it was meant to be recorded.
        case noMicrophone(requested: Bool)
        case failed(String)

        var sentence: String? {
            switch self {
            case .notRequested: return nil
            case .written: return "Subtitles saved next to it."
            case .noSpeech: return "No speech was heard, so there are no subtitles."
            case .noMicrophone(let requested):
                return requested
                    ? "No microphone sound was recorded, so there are no subtitles."
                    : "The microphone was off, so there are no subtitles."
            case .failed(let reason): return "Subtitles could not be written: \(reason)"
            }
        }

        var isProblem: Bool {
            switch self {
            case .failed, .noMicrophone(requested: true): return true
            default: return false
            }
        }
    }

    /// Keeps a recording that could not be processed, shows it in Finder, and returns a sentence saying where it is
    /// (or that it could not be kept). The video goes to the recovery folder; a phone recording's separate sound and
    /// log files (`extraFiles`) are moved next to it with their own names. Nothing is deleted.
    private func keepUnprocessedRecording(videoURL: URL, extraFiles: [URL]) -> String {
        let fm = FileManager.default
        let extras = extraFiles.filter { fm.fileExists(atPath: $0.path) }
        var keptVideo: URL?
        var shown: [URL] = []
        var stranded = false
        if extras.isEmpty {
            // A computer recording: its sound is already inside the video
            let kept = RecordingRecovery.preserve(video: videoURL, audioFiles: [], in: RecordingRecovery.defaultFolder)
            keptVideo = kept.video
            shown = kept.locations
        } else {
            // A phone recording keeps its sound and log as separate files; they go into one folder with the video
            let root = RecordingRecovery.defaultFolder
            let stem = videoURL.deletingPathExtension().lastPathComponent
            var folder = root.appendingPathComponent(stem, isDirectory: true)
            var attempt = 2
            while fm.fileExists(atPath: folder.path) {
                folder = root.appendingPathComponent("\(stem) \(attempt)", isDirectory: true)
                attempt += 1
            }
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in [videoURL] + extras where fm.fileExists(atPath: file.path) {
                let target = folder.appendingPathComponent(file.lastPathComponent)
                try? fm.moveItem(at: file, to: target)
                if fm.fileExists(atPath: target.path) {
                    shown.append(target)
                    if file == videoURL { keptVideo = target }
                } else {
                    // The move failed: the file is still where it was
                    shown.append(file)
                    stranded = true
                    if file == videoURL { keptVideo = file }
                }
            }
        }
        guard let keptVideo else {
            if !shown.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(shown) }
            return shown.isEmpty ? "The recording could not be kept." : "Only the sound files could be kept."
        }
        NSWorkspace.shared.activateFileViewerSelecting(shown)
        var sentence = "The recording is kept at \(abbreviateHome(keptVideo.path))."
        if stranded { sentence += " Some of its files could not be moved there and are still in their first place." }
        return sentence
    }

    /// Saves a Video Only recording and its subtitles, and says what really happened. Returns whether the video was saved.
    /// A phone recording's microphone file (`audioURL`) is mixed into the saved video; if that fails, the video is saved
    /// without sound and the microphone file is kept beside it. It is deleted only once it is inside the video or beside it.
    /// When the video can't be saved where the user chose, it is kept in the recovery folder instead and shown.
    private func saveVideoOnly(
        videoURL: URL, audioURL: URL?, outputDir: URL, startedAt: Date?, subtitleWords: [TranscriptWord], subtitles: SubtitleOutcome
    ) async -> Bool {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
            // Same pattern as brief videos: ReelBrief_<when Record was pressed>.mp4
            let sessionId = SessionProcessor.makeSessionId(date: startedAt ?? Date())
            let audioURL = audioURL.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }

            var destinationURL: URL?
            var micSentence: String?
            if let audioURL {
                let movURL = SessionProcessor.uniqueFileURL(
                    outputDir.appendingPathComponent(SessionProcessor.videoFileName(sessionId: sessionId, ext: "mov"))
                )
                do {
                    try await SessionProcessor.mux(videoURL: videoURL, audioURL: audioURL, to: movURL)
                    destinationURL = movURL
                    try? fm.removeItem(at: videoURL)
                    try? fm.removeItem(at: audioURL)
                } catch {
                    try? fm.removeItem(at: movURL)   // never leave a half-written file behind
                    micSentence = "The microphone sound could not be added to the video (\(error.localizedDescription))."
                }
            }

            if destinationURL == nil {
                let mp4URL = SessionProcessor.uniqueFileURL(
                    outputDir.appendingPathComponent(SessionProcessor.videoFileName(sessionId: sessionId, ext: "mp4"))
                )
                do {
                    try fm.moveItem(at: videoURL, to: mp4URL)
                } catch {
                    try fm.copyItem(at: videoURL, to: mp4URL)
                    try? fm.removeItem(at: videoURL)
                }
                destinationURL = mp4URL
                if let audioURL {
                    // Keep the microphone recording next to the silent video
                    let stem = mp4URL.deletingPathExtension().lastPathComponent
                    let ext = audioURL.pathExtension.isEmpty ? "wav" : audioURL.pathExtension
                    let beside = SessionProcessor.uniqueFileURL(
                        outputDir.appendingPathComponent("\(stem)-microphone.\(ext)")
                    )
                    do {
                        try fm.moveItem(at: audioURL, to: beside)
                        micSentence = (micSentence ?? "") + " The video has no sound; the microphone recording is kept beside it as \(beside.lastPathComponent)."
                    } catch {
                        micSentence = (micSentence ?? "") + " The video has no sound; the microphone recording could not be moved and is still at \(abbreviateHome(audioURL.path))."
                    }
                }
            }
            guard let destinationURL else { throw FeedbackError.mediaFailed("The video was not written") }
            let filename = destinationURL.lastPathComponent

            var outcome = subtitles
            if settings.saveSubtitles, !subtitleWords.isEmpty {
                do {
                    outcome = try SubtitleWriter.write(words: subtitleWords, nextTo: destinationURL) == nil ? .noSpeech : .written
                } catch {
                    outcome = .failed(error.localizedDescription)
                }
            }
            settings.latestVideoURL = destinationURL
            lastSummary = "Saved: \(filename)"
            state = .idle
            var body = "Saved \(filename) to \(abbreviateHome(outputDir.path))."
            if let micSentence { body += " " + micSentence.trimmingCharacters(in: .whitespaces) }
            if let sentence = outcome.sentence { body += " " + sentence }
            let title: String
            if micSentence != nil {
                title = "Video Saved Without Sound"
            } else {
                title = outcome.isProblem ? "Video Saved, Subtitles Missing" : "Video Saved"
            }
            notifications.notify(title: title, body: body)
            return true
        } catch {
            // The recording is not lost: keep it (and its microphone file) where it can be found
            lastSummary = "Save failed: \(error.localizedDescription)"
            state = .idle
            SoundPlayer.shared.play(.problem)
            let kept = keepUnprocessedRecording(videoURL: videoURL, extraFiles: [audioURL].compactMap { $0 })
            notifications.notify(
                title: "Could Not Save Video",
                body: "The video was not saved: \(error.localizedDescription). \(kept)"
            )
            return false
        }
    }

    private func updateRecordingElapsedUI() {
        updateStatusItemTitle()
        if popover.isShown, case .recording(let startedAt, _) = state {
            let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
            popoverModel.status = .recording(elapsed: String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
        }
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateRecordingElapsedUI()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        recordingTimer = timer
    }

    private func stopTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }

    // MARK: - Lazy Source Discovery (Zero Background Polling)

    /// Refreshes only the list of open Mac apps on app switch, avoiding external `adb`/`simctl`/`idevice_id` calls.
    private func refreshAppsOnly() {
        guard CGPreflightScreenCaptureAccess() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let apps = try? await self.recorder.listRecordableApps() {
                self.cachedApps = apps
                self.popoverModel.recordableApps = apps
            }
        }
    }

    private func refreshSourcesLazily() {
        guard !popoverModel.isRefreshingSources else { return }
        popoverModel.isRefreshingSources = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            if CGPreflightScreenCaptureAccess(),
               let displays = try? await self.recorder.listDisplays() {
                self.cachedDisplays = displays
            }
            if CGPreflightScreenCaptureAccess(),
               let apps = try? await self.recorder.listRecordableApps() {
                self.cachedApps = apps
            }
            if self.cachedLanguages.isEmpty {
                let locales = await SpeechTranscription.appleSupportedLanguages()
                let current = Locale.current
                self.cachedLanguages = locales
                    .map { (id: $0.identifier(.bcp47), name: current.localizedString(forIdentifier: $0.identifier) ?? $0.identifier) }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            let devices = await DeviceDiscovery.discoverMobileDevices()
            self.cachedMobileDevices = devices
            if let selected = self.selectedMobileDevice,
               let refreshed = devices.first(where: { $0.id == selected.id && $0.kind == selected.kind }) {
                self.selectedMobileDevice = refreshed
            }
            self.popoverModel.isRefreshingSources = false
            self.syncPopoverModel()
        }
    }

    // MARK: - Folder Pickers & Actions

    @discardableResult
    private func presentProjectFolderPicker(message: String? = nil) -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose Where to Save"
        panel.message = message ?? "Go into the folder you want (usually your project folder), then click “Save Here”. ReelBrief keeps using it until you change it."
        panel.prompt = "Save Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        // Start in the folder in use now (it used to open wherever the last panel was, e.g. Movies)
        let current = settings.effectiveProjectURL
        try? FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        panel.directoryURL = current

        if panel.runModal() == .OK, let selectedURL = panel.url {
            settings.targetProjectURL = selectedURL
            return selectedURL
        }
        return nil
    }

    private func presentVideoOnlyFolderPicker() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose Where to Save Videos"
        panel.message = "Go into the folder you want, then click “Save Here”. ReelBrief keeps using it until you change it."
        panel.prompt = "Save Here"
        try? FileManager.default.createDirectory(at: settings.videoOnlyOutputDirectory, withIntermediateDirectories: true)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = settings.videoOnlyOutputDirectory

        if panel.runModal() == .OK, let selectedURL = panel.url {
            settings.videoOnlyOutputDirectory = selectedURL
        }
    }

    /// Design preview: a fake recording pill with a running timer, working Flag (count + sound) and Stop.
    func showDesignPreview(sessionDirectory: URL?) {
        var flags = 0
        var running = true
        // Every flag is logged with how long ago it was pressed (for UI tests): REELBRIEF_FLAG_LOG=<file>
        let logURL = ProcessInfo.processInfo.environment["REELBRIEF_FLAG_LOG"].map { URL(fileURLWithPath: $0) }
        let flag: (FlagSource, Date) -> Void = { [weak self] source, pressedAt in
            flags += 1
            self?.recordingHUD.didFlag(count: flags, viaKeys: source == .hotkey)
            SoundPlayer.shared.play(.flag)
            if let logURL {
                let line = String(format: "flag %d source=%@ pressed=%.3f handled=%.3f\n", flags, source.rawValue,
                                  pressedAt.timeIntervalSince1970, Date().timeIntervalSince1970)
                if let h = try? FileHandle(forWritingTo: logURL) {
                    h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
                } else {
                    try? Data(line.utf8).write(to: logURL)
                }
            }
        }
        previewFlag = flag
        hotKeys.setFlagShortcutEnabled(true)
        SoundPlayer.shared.play(.recStart)
        _ = recordingHUD.show(
            onDisplayID: nil,
            sourceLabel: "Desktop",
            showsFlag: true,
            onFlag: { pressedAt in flag(.button, pressedAt) },
            onStop: { [weak self] in
                running = false
                self?.previewFlag = nil
                self?.hotKeys.setFlagShortcutEnabled(false)
                self?.recordingHUD.hide()
                SoundPlayer.shared.play(.recStop)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(900))
                    SoundPlayer.shared.play(.briefReady)
                    self?.syncPopoverModel()
                }
            }
        )
        Task { @MainActor [weak self] in
            var seconds = 0
            while running {
                self?.recordingHUD.update(elapsedSeconds: seconds)
                try? await Task.sleep(for: .seconds(1))
                seconds += 1
            }
        }
        if let sessionDirectory {
            showReview(sessionDirectory: sessionDirectory)
        }
        // REELBRIEF_SNAPSHOT_DIR=<dir>: save the pill as it looks idle, after a click flag, and after a key flag
        if let dir = ProcessInfo.processInfo.environment["REELBRIEF_SNAPSHOT_DIR"] {
            Task { @MainActor [weak self] in
                @MainActor func save(_ name: String) {
                    try? self?.recordingHUD.snapshotPNG()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                }
                try? await Task.sleep(for: .seconds(1.5)); save("pill-idle.png")
                self?.recordingHUD.didFlag(count: 1)
                try? await Task.sleep(for: .milliseconds(120)); save("pill-click-flag.png")
                try? await Task.sleep(for: .seconds(1))
                self?.recordingHUD.didFlag(count: 2, viaKeys: true)
                try? await Task.sleep(for: .milliseconds(120)); save("pill-key-flag.png")
                try? await Task.sleep(for: .seconds(1)); save("pill-after.png")
            }
        }
    }

    private func showReviewForLatest() {
        if let dir = settings.latestSessionURL {
            showReview(sessionDirectory: dir)
            return
        }
        let latest = settings.effectiveProjectURL.appendingPathComponent("feedback/latest", isDirectory: true)
        showReview(sessionDirectory: latest.resolvingSymlinksInPath())
    }

    private func showReview(sessionDirectory: URL) {
        recordingHUD.hide()
        do {
            try reviewController.show(
                sessionDirectory: sessionDirectory,
                reviewAfterRecording: settings.reviewAfterRecording,
                sortIntoTypes: settings.sortNotesIntoTypes,
                // The prompt for THIS brief (not whatever was recorded last)
                onCopyPrompt: { [weak self] in self?.copyAgentPrompt(sessionDirectory: sessionDirectory) },
                onToggleReviewAfter: { [weak self] value in
                    self?.settings.reviewAfterRecording = value
                },
                onToggleSortIntoTypes: { [weak self] value in
                    self?.settings.sortNotesIntoTypes = value
                }
            )
        } catch {
            notifications.notify(title: "Could Not Open Notes", body: error.localizedDescription)
        }
    }

    private func copyAgentPrompt(sessionDirectory: URL? = nil) {
        let prompt = (sessionDirectory ?? settings.latestSessionURL).map { SessionProcessor.agentPrompt(sessionDirectory: $0) }
            ?? SessionProcessor.agentPrompt(for: settings.effectiveProjectURL)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(prompt, forType: .string)

        popoverModel.justCopiedPrompt = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            self?.popoverModel.justCopiedPrompt = false
        }
    }

    private func copyInstallPrompt() {
        guard let prompt = popoverModel.dependencyStatus.aiInstallPrompt else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(prompt, forType: .string)

        popoverModel.justCopiedInstallPrompt = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            self?.popoverModel.justCopiedInstallPrompt = false
        }
    }

    private func copyInstallCommand() {
        guard let command = popoverModel.dependencyStatus.brewInstallCommand else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)

        popoverModel.justCopiedInstallCommand = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            self?.popoverModel.justCopiedInstallCommand = false
        }
    }

    private func openLatestFeedback() {
        popover.performClose(nil)
        if let dir = settings.latestSessionURL {
            NSWorkspace.shared.activateFileViewerSelecting([dir.appendingPathComponent("FEEDBACK.md")])
        } else {
            NSWorkspace.shared.open(settings.effectiveProjectURL.appendingPathComponent("feedback/latest", isDirectory: true))
        }
    }

    private func openLatestVideo() {
        guard let latestVideo = settings.latestVideoURL,
              FileManager.default.fileExists(atPath: latestVideo.path) else {
            return
        }
        popover.performClose(nil)
        NSWorkspace.shared.activateFileViewerSelecting([latestVideo])
    }

    private func downloadAndroidTools() {
        guard !popoverModel.isDownloadingAndroidTools else { return }
        popoverModel.isDownloadingAndroidTools = true
        popoverModel.androidToolsDownloadProgress = 0
        popoverModel.androidToolsError = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await AndroidToolsDownloader.downloadAndInstall { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.popoverModel.androidToolsDownloadProgress = progress
                    }
                }
                self.popoverModel.isDownloadingAndroidTools = false
                self.popoverModel.androidToolsDownloadProgress = 1
                self.popoverModel.androidToolsError = nil
                self.syncPopoverModel()
                self.refreshSourcesLazily()
            } catch {
                self.popoverModel.isDownloadingAndroidTools = false
                self.popoverModel.androidToolsError = error.localizedDescription
                self.syncPopoverModel()
            }
        }
    }

    private func downloadVoiceModel() {
        guard case .idle = state else { return }
        state = .downloadingModel(progress: 0)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await ModelDownloader.ensureModelInstalled { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.state = .downloadingModel(progress: progress)
                    }
                }
                self.state = .idle
                self.notifications.notify(
                    title: "Voice Model Ready",
                    body: "Offline speech-to-text is ready on your Mac."
                )
            } catch {
                self.lastSummary = "Download failed: \(error.localizedDescription)"
                self.state = .idle
                self.notifications.notify(
                    title: "Download Failed",
                    body: error.localizedDescription
                )
            }
        }
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    @objc private func handleShowOnboarding() {
        showOnboarding()
    }

    @objc private func handleShowAbout() {
        showAbout()
    }

    /// The standard About panel, plus the licence line and links to the LICENSE and NOTICE files.
    /// The app has no Dock icon, so it has to be brought forward first or the panel opens behind other windows.
    private func showAbout() {
        popover.performClose(nil)

        let repoURL = URL(string: "https://github.com/vokativ/reelbrief")!
        // Inside the built app the files sit in Contents/Resources; under `swift run` they don't, so link to GitHub instead.
        func licenseFileURL(_ name: String) -> URL {
            Bundle.main.url(forResource: name, withExtension: nil)
                ?? repoURL.appendingPathComponent("blob/main/\(name)")
        }

        let credits = NSMutableAttributedString()
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
        ]
        func append(_ text: String, link: URL? = nil) {
            var attributes = baseAttributes
            if let link { attributes[.link] = link }
            credits.append(NSAttributedString(string: text, attributes: attributes))
        }

        append("See ")
        append("LICENSE", link: licenseFileURL("LICENSE"))
        append(" and ")
        append("NOTICE", link: licenseFileURL("NOTICE"))
        append(".\n")
        append("github.com/vokativ/reelbrief", link: repoURL)

        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        credits.addAttribute(.paragraphStyle, value: centered, range: NSRange(location: 0, length: credits.length))

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}


// MARK: - Settings panel beside the popover

private final class SettingsSidePanel: NSPanel {
    override var canBecomeKey: Bool { true }   // Esc and the dropdowns need key focus
}

extension MenuBarController {
    private var activeMenuHostWindow: NSWindow? {
        if popover.isShown, let window = popover.contentViewController?.view.window {
            return window
        }
        if let window = standaloneMenuWindow, window.isVisible {
            return window
        }
        return nil
    }

    func openSettingsPanel() {
        guard let hostWindow = activeMenuHostWindow else { return }
        onRefreshSourcesForPanel()
        if settingsPanel == nil {
            let panel = SettingsSidePanel(
                contentRect: NSRect(x: 0, y: 0, width: 348, height: 400),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.animationBehavior = .utilityWindow
            panel.contentViewController = NSHostingController(
                rootView: MenuBarPopoverView(model: popoverModel, isSettingsPanel: true)
            )
            settingsPanel = panel
        }
        guard let panel = settingsPanel else { return }
        panel.level = hostWindow.level
        popoverModel.settingsPanelOpen = true
        positionSettingsPanel()
        if panel.parent == nil { hostWindow.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        panel.makeKey()
    }

    func closeSettingsPanel() {
        popoverModel.settingsPanelOpen = false
        guard let panel = settingsPanel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Right of the menu window/popover, top edges level, as tall as its content but never past the screen bottom.
    /// No room on the right → left of the host window.
    func positionSettingsPanel() {
        guard let panel = settingsPanel, let hostWindow = activeMenuHostWindow,
              let screen = hostWindow.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let card: NSRect
        if popover.isShown, let contentView = popover.contentViewController?.view {
            // the popover window has a transparent margin + arrow; align with the visible card
            card = hostWindow.convertToScreen(contentView.convert(contentView.bounds, to: nil))
        } else {
            card = hostWindow.frame
        }
        let gap: CGFloat = 8
        let width: CGFloat = 348
        let top = card.maxY
        let height = min(settingsPanelContentHeight, top - visible.minY - 8)
        var x = card.maxX + gap
        if x + width > visible.maxX - 4 { x = card.minX - gap - width }
        panel.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true, animate: false)
    }

    private func onRefreshSourcesForPanel() {
        popoverModel.onRefreshSources?()
    }
}

extension MenuBarController: NSPopoverDelegate {
    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            self.removePopoverMonitors()
            self.closeSettingsPanel()
        }
    }
}
