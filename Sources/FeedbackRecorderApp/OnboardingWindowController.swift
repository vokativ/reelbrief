import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import Observation
import ScreenCaptureKit
import SwiftUI

@MainActor
@Observable
final class OnboardingViewModel {
    private let settings: AppSettings
    private let onChooseProjectFolder: () -> URL?
    private let onChooseVideoFolder: () -> Void
    private let onDone: () -> Void

    var screenRecordingGranted: Bool = false
    var screenRecordingHint: String?
    var microphoneStatus: AVAuthorizationStatus = .notDetermined
    var selectedMode: RecordingMode = .feedbackOnly
    var targetProjectURL: URL?
    var videoOnlyDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies/ReelBrief", isDirectory: true)

    var isSaveLocationReady: Bool {
        selectedMode == .videoOnly || targetProjectURL != nil
    }

    var isMicrophoneReady: Bool {
        !settings.captureMic || microphoneStatus == .authorized
    }

    var allReady: Bool {
        screenRecordingGranted && isMicrophoneReady && isSaveLocationReady
    }

    init(
        settings: AppSettings,
        onChooseProjectFolder: @escaping () -> URL?,
        onChooseVideoFolder: @escaping () -> Void,
        onDone: @escaping () -> Void
    ) {
        self.settings = settings
        self.onChooseProjectFolder = onChooseProjectFolder
        self.onChooseVideoFolder = onChooseVideoFolder
        self.onDone = onDone
        refreshStatus()
    }

    func refreshStatus() {
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        if screenRecordingGranted {
            screenRecordingHint = nil
        }
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        selectedMode = settings.lastRecordingMode
        targetProjectURL = settings.targetProjectURL
        videoOnlyDirectory = settings.videoOnlyOutputDirectory
    }

    func selectMode(_ mode: RecordingMode) {
        settings.lastRecordingMode = mode
        refreshStatus()
    }

    func requestScreenRecording() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                self.screenRecordingGranted = true
                self.screenRecordingHint = nil
            } catch {
                self.screenRecordingGranted = CGPreflightScreenCaptureAccess()
                if !self.screenRecordingGranted {
                    self.screenRecordingHint = "If ReelBrief isn't listed, click + in Settings or drag the app from Finder."
                }
            }
            self.refreshStatus()
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func revealAppInFinder() {
        let appURL = Bundle.main.bundleURL
        NSWorkspace.shared.activateFileViewerSelecting([appURL])
    }

    func requestMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            Task { @MainActor [weak self] in
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                self?.refreshStatus()
            }
        case .denied, .restricted:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        case .authorized:
            refreshStatus()
        @unknown default:
            refreshStatus()
        }
    }

    func chooseSaveFolder() {
        if selectedMode == .videoOnly {
            onChooseVideoFolder()
        } else {
            _ = onChooseProjectFolder()
        }
        refreshStatus()
    }

    func completeOnboarding() {
        settings.hasCompletedOnboarding = true
        onDone()
    }

    func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

private struct OnboardingView: View {
    @Bindable var viewModel: OnboardingViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header with vintage cameraman app icon
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to ReelBrief")
                        .font(.title2.bold())
                    Text("Show and tell for your screen. Private and free on your Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("100% local · Zero cloud uploads · Zero API fees")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            // 3 Crisp Hemingway Visual Story Cards
            HStack(spacing: 10) {
                storyCard(
                    icon: "mic.fill",
                    tint: .red,
                    title: "1. Talk, don't type",
                    detail: "Press \(HotKeyManager.defaultShortcutDisplay) and speak while clicking through your app."
                )
                storyCard(
                    icon: "sparkles.rectangle.stack",
                    tint: .blue,
                    title: "2. Auto notes & shots",
                    detail: "Writes your notes and pairs before/after changes."
                )
                storyCard(
                    icon: "doc.on.doc.fill",
                    tint: .green,
                    title: "3. Paste to any AI",
                    detail: "Copy one prompt — or just save a clean video."
                )
            }

            Divider()

            // Setup Checklist
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("1. Permissions")
                        .font(.headline)
                    Spacer()
                    Button("Refresh Status") {
                        viewModel.refreshStatus()
                    }
                    .controlSize(.small)
                }

                // Screen Recording
                VStack(alignment: .leading, spacing: 6) {
                    checklistRow(
                        title: "Screen Recording",
                        subtitle: "Lets ReelBrief capture your screen and pull out screenshots.",
                        isReady: viewModel.screenRecordingGranted,
                        statusText: viewModel.screenRecordingGranted ? "Allowed" : "Needed",
                        buttonTitle: viewModel.screenRecordingGranted ? "Open Settings" : "Grant Access"
                    ) {
                        if viewModel.screenRecordingGranted {
                            viewModel.openScreenRecordingSettings()
                        } else {
                            viewModel.requestScreenRecording()
                        }
                    }

                    if !viewModel.screenRecordingGranted {
                        HStack(spacing: 8) {
                            Text(viewModel.screenRecordingHint ?? "If ReelBrief isn't listed, click + in Settings or drag the app from Finder.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Open Settings") {
                                viewModel.openScreenRecordingSettings()
                            }
                            .controlSize(.mini)
                            Button("Show App in Finder") {
                                viewModel.revealAppInFinder()
                            }
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 8)
                    }
                }

                // Microphone
                checklistRow(
                    title: "Microphone",
                    subtitle: "Lets ReelBrief hear your voice so it can write down what you say.",
                    isReady: viewModel.microphoneStatus == .authorized,
                    statusText: microphoneStatusLabel,
                    buttonTitle: viewModel.microphoneStatus == .authorized ? "Allowed" : "Allow Access",
                    buttonDisabled: viewModel.microphoneStatus == .authorized
                ) {
                    viewModel.requestMicrophone()
                }
            }

            // 2. Unified Default Mode & Save Location Card
            VStack(alignment: .leading, spacing: 10) {
                Text("2. Default Mode & Save Location")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        setupModePill(.feedbackOnly, title: "Feedback", subtitle: "Notes + shots", icon: "doc.text.image")
                        setupModePill(.feedbackAndVideo, title: "+ Video", subtitle: "Notes, shots & .mp4", icon: "film.stack")
                        setupModePill(.videoOnly, title: "Video Only", subtitle: "Just save a video", icon: "video.fill")
                    }

                    Divider()

                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: viewModel.isSaveLocationReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(viewModel.isSaveLocationReady ? .green : .orange)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(viewModel.selectedMode == .videoOnly ? "Videos Folder" : "Project Folder")
                                    .font(.subheadline.weight(.semibold))
                                Text(viewModel.isSaveLocationReady ? "Ready" : "Not Chosen")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((viewModel.isSaveLocationReady ? Color.green : Color.orange).opacity(0.15))
                                    .foregroundStyle(viewModel.isSaveLocationReady ? .green : .orange)
                                    .clipShape(Capsule())
                            }
                            Text(saveLocationDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 8)

                        Button(saveLocationButtonTitle) {
                            viewModel.chooseSaveFolder()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Spacer(minLength: 0)

            // Footer
            HStack {
                Text("Tip: After turning on Screen Recording in System Settings, macOS may ask to reopen ReelBrief.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(viewModel.allReady ? "Done — Ready to Record" : "I'll Finish Later") {
                    viewModel.completeOnboarding()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 600, height: 660)
    }

    private var microphoneStatusLabel: String {
        switch viewModel.microphoneStatus {
        case .authorized:
            return "Allowed"
        case .denied, .restricted:
            return "Blocked"
        case .notDetermined:
            return "Not Set"
        @unknown default:
            return "Unknown"
        }
    }

    private var saveLocationDescription: String {
        if viewModel.selectedMode == .videoOnly {
            return viewModel.abbreviateHome(viewModel.videoOnlyDirectory.path)
        }
        if let url = viewModel.targetProjectURL {
            return viewModel.abbreviateHome(url.path)
        }
        return "Not chosen yet — pick the folder for your feedback notes & screenshots."
    }

    private var saveLocationButtonTitle: String {
        if viewModel.selectedMode == .videoOnly {
            return "Change Folder..."
        }
        return viewModel.targetProjectURL != nil ? "Change Folder..." : "Choose Folder..."
    }

    private func storyCard(icon: String, tint: Color, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
            Text(title)
                .font(.caption.weight(.bold))
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func setupModePill(_ mode: RecordingMode, title: String, subtitle: String, icon: String) -> some View {
        let isSelected = viewModel.selectedMode == mode
        return Button {
            viewModel.selectMode(mode)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.caption)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                }
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? Color.accentColor.opacity(0.9) : Color.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func checklistRow(
        title: String,
        subtitle: String,
        isReady: Bool,
        statusText: String,
        buttonTitle: String,
        buttonDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: isReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundStyle(isReady ? .green : .orange)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(statusText)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((isReady ? Color.green : Color.orange).opacity(0.15))
                        .foregroundStyle(isReady ? .green : .orange)
                        .clipShape(Capsule())
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button(buttonTitle, action: action)
                .controlSize(.small)
                .disabled(buttonDisabled)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

@MainActor
final class OnboardingWindowController {
    private let viewModel: OnboardingViewModel
    private let onDidClose: (() -> Void)?
    private var window: NSWindow?
    private var keyObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private var pollTimer: Timer?

    init(
        settings: AppSettings,
        onChooseProjectFolder: @escaping () -> URL?,
        onChooseVideoFolder: @escaping () -> Void,
        onDidClose: (() -> Void)? = nil
    ) {
        self.onDidClose = onDidClose
        var closeWindow: (() -> Void)?
        self.viewModel = OnboardingViewModel(
            settings: settings,
            onChooseProjectFolder: onChooseProjectFolder,
            onChooseVideoFolder: onChooseVideoFolder,
            onDone: {
                closeWindow?()
            }
        )
        closeWindow = { [weak self] in
            self?.window?.close()
        }
    }

    private func startPolling() {
        stopPolling()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.viewModel.refreshStatus()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func show() {
        viewModel.refreshStatus()

        if window == nil {
            let hostingController = NSHostingController(rootView: OnboardingView(viewModel: viewModel))
            let newWindow = NSWindow(contentViewController: hostingController)
            newWindow.title = "ReelBrief — Setup & How to Use"
            newWindow.styleMask = [.titled, .closable, .miniaturizable]
            newWindow.level = .normal
            newWindow.isReleasedWhenClosed = false
            newWindow.hidesOnDeactivate = false
            newWindow.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            newWindow.center()
            self.window = newWindow

            self.keyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: newWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.viewModel.refreshStatus()
                }
            }

            self.closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: newWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stopPolling()
                    NSApp.setActivationPolicy(.accessory)
                    self?.onDidClose?()
                }
            }
        }

        // Show ReelBrief's vintage cameraman icon in the Dock & Cmd+Tab while Setup is open
        NSApp.setActivationPolicy(.regular)
        startPolling()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
