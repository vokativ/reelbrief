import AppKit
import CoreGraphics
import FeedbackCore
import Foundation

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private enum AppState {
        case idle
        case recording(startedAt: Date, sourceLabel: String)
        case processing(status: String)
        case downloadingModel(progress: Double)
    }

    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private let settings: AppSettings
    private let recorder: ScreenRecorder
    private let mobileRecorder = MobileRecorder()
    private let notifications: NotificationHelper

    private var state: AppState = .idle {
        didSet {
            updateStatusItemTitle()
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
        self.menu = NSMenu()
        self.settings = settings
        self.recorder = recorder
        self.notifications = notifications

        super.init()

        self.menu.delegate = self
        self.statusItem.menu = self.menu

        self.recorder.onUnexpectedError = { [weak self] error in
            guard let self else { return }
            self.stopTimer()
            self.state = .idle
            self.lastSummary = "Recording stopped: \(error.localizedDescription)"
            self.notifications.notify(
                title: "ReelBrief Error",
                body: error.localizedDescription
            )
        }

        updateStatusItemTitle()
        statusItem.autosaveName = "ReelBriefStatusItem"
        refreshSourcesInBackground()
    }

    // MARK: - Public Actions (called by HotKeyManager, AppDelegate, or menu)

    func showMenuFromReopen() {
        rebuildMenu()
        refreshSourcesInBackground()
        NSApp.activate(ignoringOtherApps: true)
        if let button = statusItem.button,
           let window = button.window,
           window.occlusionState.contains(.visible) {
            button.performClick(nil)
        } else {
            // Fallback when the menu bar icon is hidden behind a MacBook notch
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    func showOnboardingIfNeeded() {
        guard !settings.hasCompletedOnboarding else { return }
        showOnboarding()
    }

    func showOnboarding() {
        if onboardingController == nil {
            onboardingController = OnboardingWindowController(
                settings: settings,
                onChooseProjectFolder: { [weak self] in
                    self?.presentProjectFolderPicker(
                        message: "Pick the folder where ReelBrief saves your notes and screenshots."
                    )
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

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
        refreshSourcesInBackground()
    }

    // MARK: - Status Bar UI

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }
        switch state {
        case .idle:
            if let symbol = NSImage(
                systemSymbolName: "record.circle",
                accessibilityDescription: "ReelBrief"
            ) {
                symbol.isTemplate = true
                button.image = symbol
                button.title = ""
            } else {
                button.image = nil
                button.title = "◉"
            }
            button.toolTip = "ReelBrief — Ready (\(HotKeyManager.defaultShortcutDisplay) to record)"
        case .recording(let startedAt, let sourceLabel):
            button.image = nil
            let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
            let mins = elapsed / 60
            let secs = elapsed % 60
            button.title = String(format: "🔴 %02d:%02d", mins, secs)
            button.toolTip = "ReelBrief — Recording \(sourceLabel) (\(HotKeyManager.defaultShortcutDisplay) to stop)"
        case .processing(let status):
            button.image = nil
            button.title = "⏳ \(status)"
            button.toolTip = "ReelBrief — \(status)"
        case .downloadingModel(let progress):
            button.image = nil
            let pct = Int((progress * 100.0).rounded())
            button.title = "⏳ Model \(pct)%"
            button.toolTip = "Downloading voice model..."
        }
    }

    // MARK: - 8-Item Progressive-Disclosure Menu (Act -> Share -> Configure -> Help)

    private var currentCaptureSource: CaptureSource {
        if let mobile = selectedMobileDevice, cachedMobileDevices.contains(mobile) {
            return mobile.captureSource
        }
        return .desktop(displayID: settings.selectedDisplayID)
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        if !currentCaptureSource.isMobile && !CGPreflightScreenCaptureAccess() {
            let permItem = NSMenuItem(
                title: "⚠️ Allow Screen Recording...",
                action: #selector(handleOpenScreenRecordingSettings),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
            menu.addItem(.separator())
        }

        // --- ACT ---
        // 1. Start / Stop Recording
        let toggleItem: NSMenuItem
        switch state {
        case .idle:
            let suffix = currentCaptureSource.isMobile ? " · \(currentCaptureSource.shortLabel)" : ""
            toggleItem = NSMenuItem(
                title: "Start Recording\(suffix) (\(HotKeyManager.defaultShortcutDisplay))",
                action: #selector(handleToggleRecording),
                keyEquivalent: ""
            )
            toggleItem.target = self
        case .recording:
            toggleItem = NSMenuItem(
                title: "Stop Recording (\(HotKeyManager.defaultShortcutDisplay))",
                action: #selector(handleToggleRecording),
                keyEquivalent: ""
            )
            toggleItem.target = self
        case .processing(let status):
            toggleItem = NSMenuItem(title: "⏳ \(status)", action: nil, keyEquivalent: "")
            toggleItem.isEnabled = false
        case .downloadingModel(let progress):
            let pct = Int((progress * 100.0).rounded())
            toggleItem = NSMenuItem(title: "⏳ Downloading Voice Model (\(pct)%)", action: nil, keyEquivalent: "")
            toggleItem.isEnabled = false
        }
        menu.addItem(toggleItem)

        if let lastSummary {
            let summaryItem = NSMenuItem(title: lastSummary, action: nil, keyEquivalent: "")
            summaryItem.isEnabled = false
            menu.addItem(summaryItem)
        }

        // --- SHARE ---
        let projectURL = settings.targetProjectURL

        // 2. Copy AI Prompt
        let copyPromptItem = NSMenuItem(
            title: "Copy AI Prompt",
            action: #selector(handleCopyAgentPrompt),
            keyEquivalent: ""
        )
        copyPromptItem.target = self
        copyPromptItem.isEnabled = (projectURL != nil)
        menu.addItem(copyPromptItem)

        // 3. Open Latest Feedback (+ Open Latest Video if one exists)
        let latestExists: Bool
        if let projectURL {
            let latestURL = projectURL
                .appendingPathComponent("feedback", isDirectory: true)
                .appendingPathComponent("latest", isDirectory: true)
            latestExists = FileManager.default.fileExists(atPath: latestURL.path)
        } else {
            latestExists = false
        }

        let openLatestItem = NSMenuItem(
            title: "Open Latest Feedback",
            action: #selector(handleOpenLatestFeedback),
            keyEquivalent: ""
        )
        openLatestItem.target = self
        openLatestItem.isEnabled = latestExists
        menu.addItem(openLatestItem)

        if let latestVideo = settings.latestVideoURL,
           FileManager.default.fileExists(atPath: latestVideo.path) {
            let openLatestVideoItem = NSMenuItem(
                title: "Open Latest Video",
                action: #selector(handleOpenLatestVideo),
                keyEquivalent: ""
            )
            openLatestVideoItem.target = self
            menu.addItem(openLatestVideoItem)
        }

        menu.addItem(.separator())

        // --- CONFIGURE ---
        // 4. Capture Source (Desktop default + connected Phones & Simulators)
        let sourceMenu = NSMenu()
        let desktopHeader = NSMenuItem(title: "Desktop (Default)", action: nil, keyEquivalent: "")
        desktopHeader.isEnabled = false
        sourceMenu.addItem(desktopHeader)

        if cachedDisplays.isEmpty {
            let item = NSMenuItem(
                title: "Main Screen",
                action: #selector(handleSelectDisplay(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = NSNumber(value: UInt32(0))
            item.state = currentCaptureSource.isMobile ? .off : .on
            sourceMenu.addItem(item)
        } else {
            let selectedID = settings.selectedDisplayID ?? cachedDisplays.first?.displayID
            for display in cachedDisplays {
                let item = NSMenuItem(
                    title: display.label,
                    action: #selector(handleSelectDisplay(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = NSNumber(value: display.displayID)
                item.state = (!currentCaptureSource.isMobile && display.displayID == selectedID) ? .on : .off
                sourceMenu.addItem(item)
            }
        }

        sourceMenu.addItem(.separator())
        let mobileHeader = NSMenuItem(title: "Phones & Simulators", action: nil, keyEquivalent: "")
        mobileHeader.isEnabled = false
        sourceMenu.addItem(mobileHeader)

        if cachedMobileDevices.isEmpty {
            let noneItem = NSMenuItem(title: "No phone or simulator detected", action: nil, keyEquivalent: "")
            noneItem.isEnabled = false
            sourceMenu.addItem(noneItem)
        } else {
            for device in cachedMobileDevices {
                let item = NSMenuItem(
                    title: device.menuTitle,
                    action: #selector(handleSelectMobileDevice(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = device
                item.state = (selectedMobileDevice == device) ? .on : .off
                sourceMenu.addItem(item)
            }
        }

        sourceMenu.addItem(.separator())
        let refreshSourcesItem = NSMenuItem(
            title: "Refresh Sources",
            action: #selector(handleRefreshSources),
            keyEquivalent: ""
        )
        refreshSourcesItem.target = self
        sourceMenu.addItem(refreshSourcesItem)

        let sourceLabel: String
        if let mobile = selectedMobileDevice, cachedMobileDevices.contains(mobile) {
            sourceLabel = mobile.menuTitle
        } else {
            sourceLabel = cachedDisplays.first(where: { $0.displayID == settings.selectedDisplayID })?.label
                ?? "Desktop"
        }
        let sourceRootItem = NSMenuItem(
            title: "Capture Source: \(sourceLabel)",
            action: nil,
            keyEquivalent: ""
        )
        sourceRootItem.submenu = sourceMenu
        menu.addItem(sourceRootItem)

        // 5. Save Folder
        let projectMenu = NSMenu()
        let chooseItem = NSMenuItem(
            title: "Choose Folder...",
            action: #selector(handleChooseProjectFolder),
            keyEquivalent: ""
        )
        chooseItem.target = self
        projectMenu.addItem(chooseItem)

        let recents = settings.recentProjectPaths
        if !recents.isEmpty {
            projectMenu.addItem(.separator())
            for path in recents {
                let url = URL(fileURLWithPath: path, isDirectory: true)
                let item = NSMenuItem(
                    title: "\(url.lastPathComponent) — \(abbreviateHome(path))",
                    action: #selector(handleSelectRecentProject(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = path
                item.state = (path == projectURL?.path) ? .on : .off
                projectMenu.addItem(item)
            }
        }

        let projectTitle = projectURL.map { "Save Folder: \($0.lastPathComponent)" } ?? "Save Folder: Not Set..."
        let projectRootItem = NSMenuItem(
            title: projectTitle,
            action: nil,
            keyEquivalent: ""
        )
        projectRootItem.toolTip = projectURL?.path ?? "Pick where notes and screenshots are saved"
        projectRootItem.submenu = projectMenu
        menu.addItem(projectRootItem)

        // 6. Audio
        let audioMenu = NSMenu()
        let micItem = NSMenuItem(
            title: "Record Microphone",
            action: #selector(handleToggleMic),
            keyEquivalent: ""
        )
        micItem.target = self
        micItem.state = settings.captureMic ? .on : .off
        audioMenu.addItem(micItem)

        let sysAudioItem = NSMenuItem(
            title: "Record Computer Audio",
            action: #selector(handleToggleSystemAudio),
            keyEquivalent: ""
        )
        sysAudioItem.target = self
        sysAudioItem.state = settings.captureSystemAudio ? .on : .off
        audioMenu.addItem(sysAudioItem)

        let audioRootItem = NSMenuItem(title: "Audio", action: nil, keyEquivalent: "")
        audioRootItem.submenu = audioMenu
        menu.addItem(audioRootItem)

        // 7. Advanced (Modes, Ask Before Recording, Videos Folder, Sensitivity, Voice Model)
        let advancedMenu = NSMenu()

        let modeMenu = NSMenu()
        for mode in RecordingMode.allCases {
            let item = NSMenuItem(
                title: mode.title,
                action: #selector(handleSelectRecordingMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == settings.lastRecordingMode) ? .on : .off
            modeMenu.addItem(item)
        }
        let modeRootItem = NSMenuItem(
            title: "Mode: \(settings.lastRecordingMode.title)",
            action: nil,
            keyEquivalent: ""
        )
        modeRootItem.submenu = modeMenu
        advancedMenu.addItem(modeRootItem)

        let askBeforeItem = NSMenuItem(
            title: "Ask Before Recording",
            action: #selector(handleToggleAskBeforeRecording),
            keyEquivalent: ""
        )
        askBeforeItem.target = self
        askBeforeItem.state = settings.askBeforeRecording ? .on : .off
        advancedMenu.addItem(askBeforeItem)

        let videoDirURL = settings.videoOnlyOutputDirectory
        let videoFolderItem = NSMenuItem(
            title: "Videos Folder: \(videoDirURL.lastPathComponent)...",
            action: #selector(handleChooseVideoOnlyFolder),
            keyEquivalent: ""
        )
        videoFolderItem.target = self
        videoFolderItem.toolTip = videoDirURL.path
        advancedMenu.addItem(videoFolderItem)

        advancedMenu.addItem(.separator())

        let sensitivityMenu = NSMenu()
        for preset in DiffSensitivity.allCases {
            let item = NSMenuItem(
                title: preset.displayName,
                action: #selector(handleSelectSensitivity(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = preset.rawValue
            item.state = (preset == settings.sensitivity) ? .on : .off
            sensitivityMenu.addItem(item)
        }
        let sensitivityRootItem = NSMenuItem(
            title: "Screenshot Sensitivity: \(settings.sensitivity.displayName)",
            action: nil,
            keyEquivalent: ""
        )
        sensitivityRootItem.submenu = sensitivityMenu
        advancedMenu.addItem(sensitivityRootItem)

        advancedMenu.addItem(.separator())

        if ModelDownloader.isModelInstalled() {
            let modelReadyItem = NSMenuItem(
                title: "✓ Voice Model Ready",
                action: nil,
                keyEquivalent: ""
            )
            modelReadyItem.isEnabled = false
            advancedMenu.addItem(modelReadyItem)
        } else {
            let downloadItem = NSMenuItem(
                title: "Download Voice Model (~148 MB)",
                action: #selector(handleDownloadModel),
                keyEquivalent: ""
            )
            downloadItem.target = self
            if case .downloadingModel = state {
                downloadItem.isEnabled = false
            }
            advancedMenu.addItem(downloadItem)
        }

        let advancedRootItem = NSMenuItem(title: "Advanced", action: nil, keyEquivalent: "")
        advancedRootItem.submenu = advancedMenu
        menu.addItem(advancedRootItem)

        menu.addItem(.separator())

        // --- HELP ---
        // 8. How to Use & Setup + Quit
        let setupItem = NSMenuItem(
            title: "How to Use & Setup...",
            action: #selector(handleShowOnboarding),
            keyEquivalent: ""
        )
        setupItem.target = self
        menu.addItem(setupItem)

        let quitItem = NSMenuItem(
            title: "Quit ReelBrief",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Recording & Processing Lifecycle

    private func startRecording() {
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
        if mode != .videoOnly && settings.targetProjectURL == nil {
            showOnboarding()
            return
        }

        activeRecordingMode = mode
        activeCaptureSource = source

        let captureMic = settings.captureMic
        let captureSystemAudio = settings.captureSystemAudio

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                switch source {
                case .desktop(let displayID):
                    _ = try await self.recorder.startRecording(
                        displayID: displayID,
                        captureMic: captureMic,
                        captureSystemAudio: captureSystemAudio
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

            guard let projectURL = self.settings.targetProjectURL ?? self.presentProjectFolderPicker(
                message: "Pick a folder to save this feedback session."
            ) else {
                self.state = .idle
                self.lastSummary = "Canceled: no folder picked"
                return
            }

            // Ensure voice model is ready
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

                self.state = .idle
                let moments = result.metadata.momentCount
                let changes = result.metadata.visualChangeCount
                self.lastSummary = "Last: \(moments) note(s), \(changes) before/after"
                self.notifications.notify(
                    title: "Brief Ready",
                    body: "Saved \(moments) note(s) and \(changes) before/after shot(s) in \(projectURL.lastPathComponent)."
                )
            } catch {
                self.state = .idle
                self.lastSummary = "Processing failed: \(error.localizedDescription)"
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
            state = .idle
            lastSummary = "Saved: \(filename)"
            notifications.notify(
                title: "Video Saved",
                body: "Saved \(filename) to \(abbreviateHome(outputDir.path))."
            )
        } catch {
            state = .idle
            lastSummary = "Save failed: \(error.localizedDescription)"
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
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        recordingTimer = timer
    }

    private func stopTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }

    private func refreshSourcesInBackground() {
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
        }
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    // MARK: - Menu Action Handlers

    @objc private func handleToggleRecording() {
        toggleRecording()
    }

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

    @objc private func handleChooseProjectFolder() {
        presentProjectFolderPicker()
    }

    @objc private func handleSelectRecentProject(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        settings.targetProjectURL = URL(fileURLWithPath: path, isDirectory: true)
    }

    @objc private func handleSelectDisplay(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        let raw = num.uint32Value
        selectedMobileDevice = nil
        settings.selectedDisplayID = raw == 0 ? nil : CGDirectDisplayID(raw)
    }

    @objc private func handleSelectMobileDevice(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? MobileDevice else { return }
        selectedMobileDevice = device
    }

    @objc private func handleRefreshSources() {
        refreshSourcesInBackground()
    }

    @objc private func handleSelectRecordingMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = RecordingMode(rawValue: raw) else {
            return
        }
        settings.lastRecordingMode = mode
    }

    @objc private func handleToggleAskBeforeRecording() {
        settings.askBeforeRecording.toggle()
    }

    @objc private func handleChooseVideoOnlyFolder() {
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

    @objc private func handleOpenLatestVideo() {
        guard let latestVideo = settings.latestVideoURL,
              FileManager.default.fileExists(atPath: latestVideo.path) else {
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([latestVideo])
    }

    @objc private func handleToggleMic() {
        settings.captureMic.toggle()
    }

    @objc private func handleToggleSystemAudio() {
        settings.captureSystemAudio.toggle()
    }

    @objc private func handleSelectSensitivity(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = DiffSensitivity(rawValue: raw) else {
            return
        }
        settings.sensitivity = preset
    }

    @objc private func handleOpenLatestFeedback() {
        guard let projectURL = settings.targetProjectURL else { return }
        let latestURL = projectURL
            .appendingPathComponent("feedback", isDirectory: true)
            .appendingPathComponent("latest", isDirectory: true)
        NSWorkspace.shared.open(latestURL)
    }

    @objc private func handleCopyAgentPrompt() {
        guard let projectURL = settings.targetProjectURL else { return }
        let prompt = SessionProcessor.agentPrompt(for: projectURL)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(prompt, forType: .string)
        notifications.notify(
            title: "Prompt Copied",
            body: "Paste it into your AI assistant."
        )
    }

    @objc private func handleDownloadModel() {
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
                self.state = .idle
                self.lastSummary = "Download failed: \(error.localizedDescription)"
                self.notifications.notify(
                    title: "Download Failed",
                    body: error.localizedDescription
                )
            }
        }
    }

    @objc private func handleOpenScreenRecordingSettings() {
        showOnboarding()
    }

    @objc private func handleShowOnboarding() {
        showOnboarding()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
