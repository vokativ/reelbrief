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
    private let onMoveWindowToSide: () -> Void
    private let onDone: () -> Void

    var screenRecordingGranted: Bool = false
    var screenRecordingHint: String?
    var microphoneStatus: AVAuthorizationStatus = .notDetermined
    var targetProjectURL: URL?

    var allReady: Bool {
        screenRecordingGranted
            && microphoneStatus == .authorized
            && targetProjectURL != nil
    }

    init(
        settings: AppSettings,
        onChooseProjectFolder: @escaping () -> URL?,
        onMoveWindowToSide: @escaping () -> Void,
        onDone: @escaping () -> Void
    ) {
        self.settings = settings
        self.onChooseProjectFolder = onChooseProjectFolder
        self.onMoveWindowToSide = onMoveWindowToSide
        self.onDone = onDone
        refreshStatus()
    }

    func refreshStatus() {
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        if screenRecordingGranted {
            screenRecordingHint = nil
        }
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        targetProjectURL = settings.targetProjectURL
    }

    func requestScreenRecording() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Call SCShareableContent cleanly without racing CGRequestScreenCaptureAccess()
                // or hijacking focus with System Settings while macOS presents the TCC prompt.
                _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                self.screenRecordingGranted = true
                self.screenRecordingHint = nil
            } catch {
                self.screenRecordingGranted = CGPreflightScreenCaptureAccess()
                if !self.screenRecordingGranted {
                    self.screenRecordingHint = "Drag ReelBrief.app from Finder into Screen Recording, then toggle it on."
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

    func openSettingsAndRevealApp() {
        // Move our own onboarding window to the right edge so it stays out of the way
        // without controlling other apps (zero Automation permissions required).
        onMoveWindowToSide()

        let appURL = Bundle.main.bundleURL
        NSWorkspace.shared.activateFileViewerSelecting([appURL])

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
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

    func chooseProjectFolder() {
        _ = onChooseProjectFolder()
        refreshStatus()
    }

    func completeOnboarding() {
        settings.hasCompletedOnboarding = true
        onDone()
    }
}

private struct OnboardingView: View {
    @Bindable var viewModel: OnboardingViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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

            // Interactive Setup Checklist
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Setup Checklist")
                        .font(.headline)
                    Spacer()
                    Button("Refresh Status") {
                        viewModel.refreshStatus()
                    }
                    .controlSize(.small)
                }

                // 1. Screen Recording
                VStack(alignment: .leading, spacing: 6) {
                    checklistRow(
                        title: "Screen Recording",
                        subtitle: "Lets ReelBrief capture your screen and pull out screenshots.",
                        isReady: viewModel.screenRecordingGranted,
                        statusText: viewModel.screenRecordingGranted ? "Allowed" : "Needed",
                        buttonTitle: viewModel.screenRecordingGranted ? "Open Settings" : "Allow Access"
                    ) {
                        if viewModel.screenRecordingGranted {
                            viewModel.openScreenRecordingSettings()
                        } else {
                            viewModel.requestScreenRecording()
                        }
                    }
                    if !viewModel.screenRecordingGranted {
                        HStack(spacing: 8) {
                            Text(viewModel.screenRecordingHint ?? "Drag ReelBrief.app from Finder into Screen Recording, then toggle it on.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Open Settings & Reveal App") {
                                viewModel.openSettingsAndRevealApp()
                            }
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 8)
                    }
                }

                // 2. Microphone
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

                // 3. Save Folder
                checklistRow(
                    title: "Save Folder",
                    subtitle: projectSubtitle,
                    isReady: viewModel.targetProjectURL != nil,
                    statusText: viewModel.targetProjectURL != nil ? "Selected" : "Not Set",
                    buttonTitle: viewModel.targetProjectURL != nil ? "Change..." : "Choose Folder..."
                ) {
                    viewModel.chooseProjectFolder()
                }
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
        .frame(width: 580, height: 590)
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
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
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

    private var projectSubtitle: String {
        if let url = viewModel.targetProjectURL {
            return "Saving feedback notes and screenshots to \(url.path)"
        }
        return "Choose the project folder where your feedback notes and screenshots should be saved."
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
    private var window: NSWindow?
    private var keyObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private var pollTimer: Timer?

    init(
        settings: AppSettings,
        onChooseProjectFolder: @escaping () -> URL?
    ) {
        var closeWindow: (() -> Void)?
        var moveWindowToSide: (() -> Void)?
        self.viewModel = OnboardingViewModel(
            settings: settings,
            onChooseProjectFolder: onChooseProjectFolder,
            onMoveWindowToSide: {
                moveWindowToSide?()
            },
            onDone: {
                closeWindow?()
            }
        )
        closeWindow = { [weak self] in
            self?.stopPolling()
            self?.window?.close()
        }
        moveWindowToSide = { [weak self] in
            self?.positionWindowToRightEdge()
        }
    }

    private func positionWindowToRightEdge() {
        guard let window, let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return
        }
        let visible = screen.visibleFrame
        let margin: CGFloat = 24
        var frame = window.frame
        frame.origin.x = max(visible.minX + margin, visible.maxX - frame.width - margin)
        frame.origin.y = max(visible.minY + margin, visible.maxY - frame.height - margin)
        window.setFrame(frame, display: true, animate: true)
    }

    private func updateWindowLevel() {
        window?.level = viewModel.allReady ? .normal : .floating
    }

    private func startPolling() {
        stopPolling()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.viewModel.refreshStatus()
                self.updateWindowLevel()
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
                    self?.updateWindowLevel()
                }
            }

            self.closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: newWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stopPolling()
                }
            }
        }

        updateWindowLevel()
        startPolling()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
