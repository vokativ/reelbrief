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
    private let popoverModel: PopoverViewModel
    private let settings: AppSettings
    private let recorder: ScreenRecorder
    private let mobileRecorder = MobileRecorder()
    private let recordingHUD = RecordingHUDController()
    private let notifications: NotificationHelper

    private var state: AppState = .idle {
        didSet {
            updateStatusItemTitle()
            syncPopoverModel()
        }
    }

    private var recordingTimer: Timer?
    private var cachedDisplays: [DisplayOption] = []
    private var cachedMobileDevices: [MobileDevice] = []
    private var selectedMobileDevice: MobileDevice?
    private var lastSummary: String?
    private var activeRecordingMode: RecordingMode = .feedbackOnly
    private var activeCaptureSource: CaptureSource = .desktop(displayID: nil)
    private var onboardingController: OnboardingWindowController?
    private var recordingPromptController: RecordingPromptWindowController?

    init(
        settings: AppSettings,
        recorder: ScreenRecorder,
        notifications: NotificationHelper
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        self.popoverModel = PopoverViewModel()
        self.settings = settings
        self.recorder = recorder
        self.notifications = notifications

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

        // Configure sleek native SwiftUI popover
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: MenuBarPopoverView(model: popoverModel))

        wirePopoverCallbacks()

        self.recorder.onUnexpectedError = { [weak self] error in
            guard let self else { return }
            self.stopTimer()
            self.recordingHUD.hide()
            self.state = .idle
            self.lastSummary = "Stopped: \(error.localizedDescription)"
            self.notifications.notify(
                title: "ReelBrief Error",
                body: error.localizedDescription
            )
        }

        updateStatusItemTitle()
        syncPopoverModel()
    }

    // MARK: - Public Actions (called by HotKeyManager, AppDelegate)

    func showMenuFromReopen() {
        syncPopoverModel()
        NSApp.activate(ignoringOtherApps: true)
        if let button = statusItem.button,
           let window = button.window,
           window.occlusionState.contains(.visible) {
            if !popover.isShown {
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
        } else {
            // Fallback when the menu bar icon is hidden behind a MacBook notch:
            // open onboarding/guide or show a quick menu at cursor.
            showOnboarding()
        }
    }

    func showOnboardingIfNeeded() {
        let shouldShow = settings.wasInSetupBeforeQuit
            || !settings.hasCompletedOnboarding
            || !CGPreflightScreenCaptureAccess()
        guard shouldShow else { return }
        showOnboarding()
    }

    func showOnboarding() {
        popover.performClose(nil)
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
                onDidClose: { [weak self] in
                    self?.syncPopoverModel()
                }
            )
        }
        onboardingController?.show()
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
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }

    private func showRightClickMenu(from button: NSStatusBarButton) {
        let quickMenu = NSMenu()
        let setupItem = NSMenuItem(title: "How it Works & Setup...", action: #selector(handleShowOnboarding), keyEquivalent: "")
        setupItem.target = self
        quickMenu.addItem(setupItem)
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
            self.popover.performClose(nil)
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
        popoverModel.onShowOnboarding = { [weak self] in
            self?.showOnboarding()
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
        if let mobile = selectedMobileDevice, cachedMobileDevices.contains(mobile) {
            return mobile.captureSource
        }
        return .desktop(displayID: settings.selectedDisplayID)
    }

    private func startRecording() {
        popover.performClose(nil)
        let source = currentCaptureSource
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

    private func beginRecording(mode: RecordingMode, source: CaptureSource) {
        activeRecordingMode = mode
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
        let hudWindowID = recordingHUD.show(
            onDisplayID: targetDisplayID,
            sourceLabel: source.shortLabel
        ) { [weak self] in
            self?.stopRecordingAndProcess()
        }
        let excludedIDs: Set<CGWindowID> = hudWindowID.map { [$0] } ?? []

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                switch source {
                case .desktop(let displayID):
                    _ = try await self.recorder.startRecording(
                        displayID: displayID,
                        captureMic: captureMic,
                        captureSystemAudio: captureSystemAudio,
                        excludedWindowIDs: excludedIDs
                    )
                case .android, .iosSimulator:
                    try await self.mobileRecorder.startRecording(
                        source: source,
                        captureMic: captureMic
                    )
                }
                self.state = .recording(startedAt: Date(), sourceLabel: source.shortLabel)
                self.startTimer()
            } catch {
                self.recordingHUD.hide()
                self.state = .idle
                self.lastSummary = "Start failed: \(error.localizedDescription)"
                self.notifications.notify(
                    title: "Could Not Start Recording",
                    body: error.localizedDescription
                )
            }
        }
    }

    private func stopRecordingAndProcess() {
        stopTimer()
        recordingHUD.hide()
        state = .processing(status: "Finishing video...")

        let mode = activeRecordingMode
        let source = activeCaptureSource
        let videoOnlyDir = settings.videoOnlyOutputDirectory
        let sensitivity = settings.sensitivity

        Task { @MainActor [weak self] in
            guard let self else { return }

            let videoURL: URL
            var separateAudioURL: URL?
            var deviceLogURL: URL?
            var deviceLogPlatform: DeviceLogPlatform?
            var recordingStartEpoch: Double?
            let sourceLabel = source.sourceLabel

            do {
                if source.isMobile {
                    let output = try await self.mobileRecorder.stopRecording()
                    videoURL = output.videoURL
                    separateAudioURL = output.audioURL
                    deviceLogURL = output.logURL
                    deviceLogPlatform = output.logPlatform
                    recordingStartEpoch = output.recordingStartEpoch
                } else {
                    videoURL = try await self.recorder.stopRecording()
                }
            } catch {
                self.state = .idle
                self.lastSummary = "Stop failed: \(error.localizedDescription)"
                self.notifications.notify(
                    title: "Recording Error",
                    body: error.localizedDescription
                )
                return
            }

            if mode == .videoOnly {
                self.saveVideoOnly(videoURL: videoURL, outputDir: videoOnlyDir)
                if let separateAudioURL { try? FileManager.default.removeItem(at: separateAudioURL) }
                if let deviceLogURL { try? FileManager.default.removeItem(at: deviceLogURL) }
                return
            }

            let projectURL = self.settings.effectiveProjectURL
            try? FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)

            if !ModelDownloader.isModelInstalled() {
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
                    self.notifications.notify(
                        title: "Voice Model Download Failed",
                        body: error.localizedDescription
                    )
                    return
                }
            }

            self.state = .processing(status: "Processing...")

            let config = ProcessingConfig(
                videoURL: videoURL,
                projectDirectory: projectURL,
                modelPath: nil,
                keepRawVideo: (mode == .feedbackAndVideo),
                sensitivity: sensitivity,
                separateAudioURL: separateAudioURL,
                deviceLogURL: deviceLogURL,
                deviceLogPlatform: deviceLogPlatform,
                recordingStartEpoch: recordingStartEpoch,
                sourceLabel: sourceLabel
            )

            let processingTask = Task.detached(priority: .userInitiated) { [weak self] in
                let processor = SessionProcessor()
                return try await processor.process(config: config) { [weak self] stage in
                    let label: String
                    switch stage {
                    case .extractingAudio:
                        label = "Preparing audio..."
                    case .transcribing:
                        label = "Writing notes..."
                    case .analyzingFrames(let current, let total):
                        label = "Screenshots \(current)/\(total)..."
                    case .writingReport:
                        label = "Saving brief..."
                    case .cleaningUp:
                        label = "Finishing..."
                    }
                    Task { @MainActor [weak self] in
                        self?.state = .processing(status: label)
                    }
                }
            }

            do {
                let result = try await processingTask.value
                if let separateAudioURL { try? FileManager.default.removeItem(at: separateAudioURL) }
                if let deviceLogURL { try? FileManager.default.removeItem(at: deviceLogURL) }

                let moments = result.metadata.momentCount
                let changes = result.metadata.visualChangeCount
                self.lastSummary = "Last: \(moments) note(s) · \(changes) before/after"
                self.state = .idle
                self.notifications.notify(
                    title: "Brief Ready",
                    body: "Saved \(moments) note(s) and \(changes) before/after shot(s) in \(projectURL.lastPathComponent)."
                )
            } catch {
                self.lastSummary = "Failed: \(error.localizedDescription)"
                self.state = .idle
                self.notifications.notify(
                    title: "Processing Failed",
                    body: error.localizedDescription
                )
            }
        }
    }

    private func saveVideoOnly(videoURL: URL, outputDir: URL) {
        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let filename = "Recording_\(formatter.string(from: Date())).mp4"
            let destinationURL = outputDir.appendingPathComponent(filename)
            try? FileManager.default.removeItem(at: destinationURL)
            do {
                try FileManager.default.moveItem(at: videoURL, to: destinationURL)
            } catch {
                try FileManager.default.copyItem(at: videoURL, to: destinationURL)
                try? FileManager.default.removeItem(at: videoURL)
            }

            settings.latestVideoURL = destinationURL
            lastSummary = "Saved: \(filename)"
            state = .idle
            notifications.notify(
                title: "Video Saved",
                body: "Saved \(filename) to \(abbreviateHome(outputDir.path))."
            )
        } catch {
            lastSummary = "Save failed: \(error.localizedDescription)"
            state = .idle
            notifications.notify(
                title: "Could Not Save Video",
                body: error.localizedDescription
            )
        }
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateStatusItemTitle()
                self?.syncPopoverModel()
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

    private func refreshSourcesLazily() {
        guard !popoverModel.isRefreshingSources else { return }
        popoverModel.isRefreshingSources = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            if CGPreflightScreenCaptureAccess(),
               let displays = try? await self.recorder.listDisplays() {
                self.cachedDisplays = displays
            }
            let devices = await DeviceDiscovery.discoverMobileDevices()
            self.cachedMobileDevices = devices
            if let selected = self.selectedMobileDevice, !devices.contains(selected) {
                self.selectedMobileDevice = nil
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
        panel.title = "Choose Save Folder"
        if let message {
            panel.message = message
        }
        panel.prompt = "Select"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let currentURL = settings.targetProjectURL {
            panel.directoryURL = currentURL
        }

        if panel.runModal() == .OK, let selectedURL = panel.url {
            settings.targetProjectURL = selectedURL
            return selectedURL
        }
        return nil
    }

    private func presentVideoOnlyFolderPicker() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose Videos Folder"
        panel.message = "Pick where Video Only recordings are saved."
        panel.prompt = "Select"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = settings.videoOnlyOutputDirectory

        if panel.runModal() == .OK, let selectedURL = panel.url {
            settings.videoOnlyOutputDirectory = selectedURL
        }
    }

    private func copyAgentPrompt() {
        let projectURL = settings.effectiveProjectURL
        let prompt = SessionProcessor.agentPrompt(for: projectURL)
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
        let projectURL = settings.effectiveProjectURL
        let latestURL = projectURL
            .appendingPathComponent("feedback", isDirectory: true)
            .appendingPathComponent("latest", isDirectory: true)
        popover.performClose(nil)
        NSWorkspace.shared.open(latestURL)
    }

    private func openLatestVideo() {
        guard let latestVideo = settings.latestVideoURL,
              FileManager.default.fileExists(atPath: latestVideo.path) else {
            return
        }
        popover.performClose(nil)
        NSWorkspace.shared.activateFileViewerSelecting([latestVideo])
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

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
