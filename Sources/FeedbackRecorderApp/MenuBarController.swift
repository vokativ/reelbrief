import AppKit
import CoreGraphics
import FeedbackCore
import Foundation

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private enum AppState {
        case idle
        case recording(startedAt: Date)
        case processing(status: String)
        case downloadingModel(progress: Double)
    }

    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private let settings: AppSettings
    private let recorder: ScreenRecorder
    private let notifications: NotificationHelper

    private var state: AppState = .idle {
        didSet {
            updateStatusItemTitle()
        }
    }

    private var recordingTimer: Timer?
    private var cachedDisplays: [DisplayOption] = []
    private var lastSummary: String?
    private var activeRecordingMode: RecordingMode = .feedbackOnly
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
                title: "FeedbackRecorder Error",
                body: error.localizedDescription
            )
        }

        updateStatusItemTitle()
        statusItem.autosaveName = "FeedbackRecorderStatusItem"
        if CGPreflightScreenCaptureAccess() {
            refreshDisplaysInBackground()
        }
    }

    // MARK: - Public Actions (called by HotKeyManager, AppDelegate, or menu)

    func showMenuFromReopen() {
        rebuildMenu()
        if CGPreflightScreenCaptureAccess() {
            refreshDisplaysInBackground()
        }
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
                        message: "Choose the project folder where FeedbackRecorder will save feedback sessions (feedback/latest/FEEDBACK.md)."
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
        if CGPreflightScreenCaptureAccess() {
            refreshDisplaysInBackground()
        }
    }

    // MARK: - Status Bar UI

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }
        switch state {
        case .idle:
            if let symbol = NSImage(
                systemSymbolName: "record.circle",
                accessibilityDescription: "FeedbackRecorder"
            ) {
                symbol.isTemplate = true
                button.image = symbol
                button.title = ""
            } else {
                button.image = nil
                button.title = "◉"
            }
            button.toolTip = "FeedbackRecorder — Idle (\(HotKeyManager.defaultShortcutDisplay) to record)"
        case .recording(let startedAt):
            button.image = nil
            let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
            let mins = elapsed / 60
            let secs = elapsed % 60
            button.title = String(format: "🔴 %02d:%02d", mins, secs)
            button.toolTip = "FeedbackRecorder — Recording (\(HotKeyManager.defaultShortcutDisplay) to stop)"
        case .processing(let status):
            button.image = nil
            button.title = "⏳ \(status)"
            button.toolTip = "FeedbackRecorder — \(status)"
        case .downloadingModel(let progress):
            button.image = nil
            let pct = Int((progress * 100.0).rounded())
            button.title = "⏳ Model \(pct)%"
            button.toolTip = "Downloading Whisper model (ggml-base.en.bin)..."
        }
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        if !CGPreflightScreenCaptureAccess() {
            let permItem = NSMenuItem(
                title: "⚠️ Grant Screen Recording Permission...",
                action: #selector(handleOpenScreenRecordingSettings),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
            menu.addItem(.separator())
        }

        // 1. Start / Stop Recording
        let toggleItem: NSMenuItem
        switch state {
        case .idle:
            toggleItem = NSMenuItem(
                title: "Start Recording (\(HotKeyManager.defaultShortcutDisplay))",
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
            toggleItem = NSMenuItem(title: "⏳ Downloading Whisper Model (\(pct)%)", action: nil, keyEquivalent: "")
            toggleItem.isEnabled = false
        }
        menu.addItem(toggleItem)

        if let lastSummary {
            let summaryItem = NSMenuItem(title: lastSummary, action: nil, keyEquivalent: "")
            summaryItem.isEnabled = false
            menu.addItem(summaryItem)
        }

        menu.addItem(.separator())

        // 2. Target Project Folder
        let projectURL = settings.targetProjectURL
        let projectMenu = NSMenu()
        let chooseItem = NSMenuItem(
            title: "Choose Project Folder...",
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

        let projectTitle = projectURL.map { "Project: \($0.lastPathComponent)" } ?? "Project: Not Set (Choose...)"
        let projectRootItem = NSMenuItem(
            title: projectTitle,
            action: nil,
            keyEquivalent: ""
        )
        projectRootItem.toolTip = projectURL?.path ?? "No target project folder selected yet"
        projectRootItem.submenu = projectMenu
        menu.addItem(projectRootItem)

        // 3. Display Selector
        let displayMenu = NSMenu()
        if cachedDisplays.isEmpty {
            let loadingItem = NSMenuItem(
                title: "Primary Display (auto)",
                action: #selector(handleSelectDisplay(_:)),
                keyEquivalent: ""
            )
            loadingItem.target = self
            loadingItem.representedObject = NSNumber(value: UInt32(0))
            loadingItem.state = .on
            displayMenu.addItem(loadingItem)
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
                item.state = (display.displayID == selectedID) ? .on : .off
                displayMenu.addItem(item)
            }
        }
        displayMenu.addItem(.separator())
        let refreshDisplaysItem = NSMenuItem(
            title: "Refresh Displays",
            action: #selector(handleRefreshDisplays),
            keyEquivalent: ""
        )
        refreshDisplaysItem.target = self
        displayMenu.addItem(refreshDisplaysItem)

        let activeDisplayLabel = cachedDisplays.first(where: { $0.displayID == settings.selectedDisplayID })?.label
            ?? cachedDisplays.first?.label
            ?? "Primary Display"
        let displayRootItem = NSMenuItem(
            title: "Display: \(activeDisplayLabel)",
            action: nil,
            keyEquivalent: ""
        )
        displayRootItem.submenu = displayMenu
        menu.addItem(displayRootItem)

        menu.addItem(.separator())

        // 4. Recording Mode & Processing Toggles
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
        menu.addItem(modeRootItem)

        let askBeforeItem = NSMenuItem(
            title: "Ask Before Recording",
            action: #selector(handleToggleAskBeforeRecording),
            keyEquivalent: ""
        )
        askBeforeItem.target = self
        askBeforeItem.state = settings.askBeforeRecording ? .on : .off
        menu.addItem(askBeforeItem)

        let videoDirURL = settings.videoOnlyOutputDirectory
        let videoFolderItem = NSMenuItem(
            title: "Video Only Folder: \(videoDirURL.lastPathComponent)...",
            action: #selector(handleChooseVideoOnlyFolder),
            keyEquivalent: ""
        )
        videoFolderItem.target = self
        videoFolderItem.toolTip = videoDirURL.path
        menu.addItem(videoFolderItem)

        menu.addItem(.separator())

        let micItem = NSMenuItem(
            title: "Capture Microphone",
            action: #selector(handleToggleMic),
            keyEquivalent: ""
        )
        micItem.target = self
        micItem.state = settings.captureMic ? .on : .off
        menu.addItem(micItem)

        let sysAudioItem = NSMenuItem(
            title: "Capture System Audio",
            action: #selector(handleToggleSystemAudio),
            keyEquivalent: ""
        )
        sysAudioItem.target = self
        sysAudioItem.state = settings.captureSystemAudio ? .on : .off
        menu.addItem(sysAudioItem)

        let keepVideoItem = NSMenuItem(
            title: "Keep Raw .mp4",
            action: #selector(handleToggleKeepRawVideo),
            keyEquivalent: ""
        )
        keepVideoItem.target = self
        keepVideoItem.state = settings.keepRawVideo ? .on : .off
        menu.addItem(keepVideoItem)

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
            title: "Visual Diff Sensitivity: \(settings.sensitivity.displayName)",
            action: nil,
            keyEquivalent: ""
        )
        sensitivityRootItem.submenu = sensitivityMenu
        menu.addItem(sensitivityRootItem)

        menu.addItem(.separator())

        // 5. Latest Feedback Actions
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
            title: "Open Latest Feedback Folder",
            action: #selector(handleOpenLatestFeedback),
            keyEquivalent: ""
        )
        openLatestItem.target = self
        openLatestItem.isEnabled = latestExists
        menu.addItem(openLatestItem)

        let copyPromptItem = NSMenuItem(
            title: "Copy Agent Prompt",
            action: #selector(handleCopyAgentPrompt),
            keyEquivalent: ""
        )
        copyPromptItem.target = self
        copyPromptItem.isEnabled = (projectURL != nil)
        menu.addItem(copyPromptItem)

        let latestVideoExists: Bool
        if let latestVideo = settings.latestVideoURL {
            latestVideoExists = FileManager.default.fileExists(atPath: latestVideo.path)
        } else {
            latestVideoExists = false
        }
        let openLatestVideoItem = NSMenuItem(
            title: "Open Latest Video",
            action: #selector(handleOpenLatestVideo),
            keyEquivalent: ""
        )
        openLatestVideoItem.target = self
        openLatestVideoItem.isEnabled = latestVideoExists
        menu.addItem(openLatestVideoItem)

        menu.addItem(.separator())

        // 6. Whisper Model Status / Download
        if ModelDownloader.isModelInstalled() {
            let modelReadyItem = NSMenuItem(
                title: "✓ Whisper Model Ready (\(ModelDownloader.defaultModelName))",
                action: nil,
                keyEquivalent: ""
            )
            modelReadyItem.isEnabled = false
            menu.addItem(modelReadyItem)
        } else {
            let downloadItem = NSMenuItem(
                title: "Download Whisper Model (\(ModelDownloader.defaultModelName))",
                action: #selector(handleDownloadModel),
                keyEquivalent: ""
            )
            downloadItem.target = self
            if case .downloadingModel = state {
                downloadItem.isEnabled = false
            }
            menu.addItem(downloadItem)
        }

        menu.addItem(.separator())

        // 7. How to Use & Setup + Quit
        let setupItem = NSMenuItem(
            title: "How to Use & Setup...",
            action: #selector(handleShowOnboarding),
            keyEquivalent: ""
        )
        setupItem.target = self
        menu.addItem(setupItem)

        let quitItem = NSMenuItem(
            title: "Quit FeedbackRecorder",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Recording & Processing Lifecycle

    private func startRecording() {
        if !CGPreflightScreenCaptureAccess() {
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
                self.beginRecording(mode: mode)
            }
            return
        }

        beginRecording(mode: settings.lastRecordingMode)
    }

    private func beginRecording(mode: RecordingMode) {
        if mode != .videoOnly && settings.targetProjectURL == nil {
            showOnboarding()
            return
        }

        activeRecordingMode = mode
        let displayID = settings.selectedDisplayID
        let captureMic = settings.captureMic
        let captureSystemAudio = settings.captureSystemAudio

        Task { @MainActor in
            do {
                _ = try await recorder.startRecording(
                    displayID: displayID,
                    captureMic: captureMic,
                    captureSystemAudio: captureSystemAudio
                )
                let startedAt = Date()
                self.state = .recording(startedAt: startedAt)
                self.startTimer()
            } catch {
                self.state = .idle
                self.lastSummary = "Failed to start: \(error.localizedDescription)"
                self.notifications.notify(
                    title: "Could Not Start Recording",
                    body: error.localizedDescription
                )
            }
        }
    }

    private func stopRecordingAndProcess() {
        stopTimer()
        state = .processing(status: "Finalizing video...")

        let mode = activeRecordingMode
        if mode == .videoOnly {
            let outputDir = settings.videoOnlyOutputDirectory
            Task { @MainActor [weak self] in
                guard let self else { return }
                let videoURL: URL
                do {
                    videoURL = try await recorder.stopRecording()
                } catch {
                    self.state = .idle
                    self.lastSummary = "Stop failed: \(error.localizedDescription)"
                    self.notifications.notify(
                        title: "Recording Error",
                        body: error.localizedDescription
                    )
                    return
                }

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

                    self.settings.latestVideoURL = destinationURL
                    self.state = .idle
                    self.lastSummary = "Saved: \(filename)"
                    self.notifications.notify(
                        title: "Video Saved",
                        body: "Saved \(filename) to \(self.abbreviateHome(outputDir.path))."
                    )
                } catch {
                    self.state = .idle
                    self.lastSummary = "Save failed: \(error.localizedDescription)"
                    self.notifications.notify(
                        title: "Could Not Save Video",
                        body: error.localizedDescription
                    )
                }
            }
            return
        }

        guard let projectURL = settings.targetProjectURL ?? presentProjectFolderPicker(
            message: "Choose a project folder to save this feedback session."
        ) else {
            Task { @MainActor [weak self] in
                _ = try? await self?.recorder.stopRecording()
                self?.state = .idle
                self?.lastSummary = "Cancelled: no project folder selected"
            }
            return
        }
        let keepRawVideo = (mode == .feedbackAndVideo)
        let sensitivity = settings.sensitivity

        Task { @MainActor [weak self] in
            guard let self else { return }
            let videoURL: URL
            do {
                videoURL = try await recorder.stopRecording()
            } catch {
                self.state = .idle
                self.lastSummary = "Stop failed: \(error.localizedDescription)"
                self.notifications.notify(
                    title: "Recording Error",
                    body: error.localizedDescription
                )
                return
            }

            // Ensure Whisper model is present before processing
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
                    self.lastSummary = "Model download failed: \(error.localizedDescription)"
                    self.notifications.notify(
                        title: "Whisper Model Download Failed",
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
                keepRawVideo: keepRawVideo,
                sensitivity: sensitivity
            )

            // Run SessionProcessor asynchronously off the main thread
            let processingTask = Task.detached(priority: .userInitiated) { [weak self] in
                let processor = SessionProcessor()
                return try await processor.process(config: config) { [weak self] stage in
                    let label: String
                    switch stage {
                    case .extractingAudio:
                        label = "Extracting audio..."
                    case .transcribing:
                        label = "Transcribing..."
                    case .analyzingFrames(let current, let total):
                        label = "Frames \(current)/\(total)..."
                    case .writingReport:
                        label = "Writing report..."
                    case .cleaningUp:
                        label = "Cleaning up..."
                    }
                    Task { @MainActor [weak self] in
                        self?.state = .processing(status: label)
                    }
                }
            }

            do {
                let result = try await processingTask.value
                self.state = .idle
                let moments = result.metadata.momentCount
                let changes = result.metadata.visualChangeCount
                self.lastSummary = "Last: \(moments) moment(s), \(changes) visual change(s)"
                self.notifications.notify(
                    title: "Feedback Ready",
                    body: "Captured \(moments) moment(s) (\(changes) visual change(s)) in \(projectURL.lastPathComponent)/feedback/latest."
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

    private func refreshDisplaysInBackground() {
        Task { @MainActor in
            if let displays = try? await recorder.listDisplays() {
                self.cachedDisplays = displays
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
        panel.title = "Select Target Project Folder"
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
        settings.selectedDisplayID = raw == 0 ? nil : CGDirectDisplayID(raw)
    }

    @objc private func handleRefreshDisplays() {
        refreshDisplaysInBackground()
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
        panel.title = "Select Video Only Output Folder"
        panel.message = "Choose where Video Only (.mp4) recordings will be saved."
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

    @objc private func handleToggleKeepRawVideo() {
        settings.keepRawVideo.toggle()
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
            title: "Agent Prompt Copied",
            body: "Paste into your coding agent to review feedback/latest/FEEDBACK.md."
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
                    title: "Whisper Model Ready",
                    body: "Downloaded \(ModelDownloader.defaultModelName) for local transcription."
                )
            } catch {
                self.state = .idle
                self.lastSummary = "Model download failed: \(error.localizedDescription)"
                self.notifications.notify(
                    title: "Model Download Failed",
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
