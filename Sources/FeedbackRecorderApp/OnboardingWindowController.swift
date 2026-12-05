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
                    self.screenRecordingHint = "Drag FeedbackRecorder.app from Finder into Screen Recording, then toggle it on."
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
            // Header
            HStack(spacing: 12) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to FeedbackRecorder")
                        .font(.title2.bold())
                    Text("Turn spoken screen walkthroughs into written notes and automatic screenshots — privately on your Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            // Privacy & What It Does
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Private & 100% On Your Mac", systemImage: "lock.shield")
                        .font(.headline)
                    Text("Record your screen while talking through bugs, ideas, or feedback. FeedbackRecorder automatically writes down what you said and pulls out the matching screenshots — including side-by-side before/after shots whenever something changes on screen. Everything runs privately on your Mac with no cloud uploads and no extra AI fees.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            // 3-Step Quick Guide
            VStack(alignment: .leading, spacing: 8) {
                Text("How to Use")
                    .font(.headline)
                quickStepRow(
                    number: "1",
                    title: "Start Recording (\(HotKeyManager.defaultShortcutDisplay) or Menu Bar)",
                    detail: "Show your screen and talk naturally about what looks wrong or what you want changed."
                )
                quickStepRow(
                    number: "2",
                    title: "Stop Recording (\(HotKeyManager.defaultShortcutDisplay))",
                    detail: "FeedbackRecorder writes down your notes and saves matching screenshots (including before/after pairs) into your folder."
                )
                quickStepRow(
                    number: "3",
                    title: "Share With Your AI Assistant",
                    detail: "Click \"Copy AI Assistant Prompt\" in the menu bar and paste it into your coding assistant."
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
                        subtitle: "Lets FeedbackRecorder capture your screen and pull out screenshots.",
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
                            Text(viewModel.screenRecordingHint ?? "Drag FeedbackRecorder.app from Finder into Screen Recording, then toggle it on.")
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
                    subtitle: "Lets FeedbackRecorder hear your voice so it can write down what you say.",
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
                Text("Tip: After turning on Screen Recording in System Settings, macOS may ask to reopen FeedbackRecorder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Done") {
                    viewModel.completeOnboarding()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 580, height: 675)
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

    private func quickStepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption.bold())
                .frame(width: 20, height: 20)
                .background(Color.accentColor.opacity(0.15))
                .foregroundStyle(Color.accentColor)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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

    func show() {
        viewModel.refreshStatus()

        if window == nil {
            let hostingController = NSHostingController(rootView: OnboardingView(viewModel: viewModel))
            let newWindow = NSWindow(contentViewController: hostingController)
            newWindow.title = "FeedbackRecorder — Setup & How to Use"
            newWindow.styleMask = [.titled, .closable, .miniaturizable]
            newWindow.isReleasedWhenClosed = false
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
        }

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
