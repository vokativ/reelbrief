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
    private let onDone: () -> Void

    var screenRecordingGranted: Bool = false
    var screenRecordingHint: String?
    var microphoneStatus: AVAuthorizationStatus = .notDetermined
    var targetProjectURL: URL?

    init(
        settings: AppSettings,
        onChooseProjectFolder: @escaping () -> URL?,
        onDone: @escaping () -> Void
    ) {
        self.settings = settings
        self.onChooseProjectFolder = onChooseProjectFolder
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
                    self.screenRecordingHint = "Drag FeedbackRecorder.app from Finder (right) into Screen Recording (left), then toggle it on."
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

    func openSettingsAndAppSideBySide() {
        let appURL = Bundle.main.bundleURL
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }

        // Compute left/right halves of the main screen's visible frame in top-left AppleScript coordinates
        let screen = NSScreen.main ?? NSScreen.screens.first
        let fullFrame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875)

        let pad = 16
        let gap = 12
        let top = Int(fullFrame.maxY - visible.maxY) + pad
        let bottom = Int(fullFrame.maxY - visible.minY) - pad
        let left = Int(visible.minX) + pad
        let right = Int(visible.maxX) - pad
        let midX = (left + right) / 2

        let leftBounds = "{\(left), \(top), \(midX - gap / 2), \(bottom)}"
        let rightBounds = "{\(midX + gap / 2), \(top), \(right), \(bottom)}"
        let escapedPath = appURL.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let script = """
        delay 0.45
        tell application "System Settings"
            activate
            if (count of windows) > 0 then
                set bounds of front window to \(leftBounds)
            end if
        end tell
        tell application "Finder"
            reveal POSIX file "\(escapedPath)"
            activate
            if (count of Finder windows) > 0 then
                set bounds of front Finder window to \(rightBounds)
            end if
        end tell
        """

        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus != 0 {
                    await MainActor.run {
                        NSWorkspace.shared.activateFileViewerSelecting([appURL])
                    }
                }
            } catch {
                await MainActor.run {
                    NSWorkspace.shared.activateFileViewerSelecting([appURL])
                }
            }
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
                    Text("100% local voice & visual feedback for coding agents — zero API tokens.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            // Privacy & How It Works
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Private & 100% Local", systemImage: "lock.shield")
                        .font(.headline)
                    Text("Everything runs on your Mac: local whisper.cpp transcription on Apple Silicon and local CoreGraphics frame diffing. Nothing is uploaded to the cloud, no LLM API keys are used, and temporary .mp4 recordings are deleted automatically by default.")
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
                    detail: "Walk through your app and describe what looks wrong or what you want changed."
                )
                quickStepRow(
                    number: "2",
                    title: "Stop Recording (\(HotKeyManager.defaultShortcutDisplay))",
                    detail: "Transcribes locally and extracts static or side-by-side BEFORE | AFTER screenshots into feedback/latest/."
                )
                quickStepRow(
                    number: "3",
                    title: "Copy Agent Prompt",
                    detail: "Click \"Copy Agent Prompt\" in the menu bar and paste it into your coding agent."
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
                        title: "Screen Recording Permission",
                        subtitle: "Required to capture your selected display and extract before/after screenshots.",
                        isReady: viewModel.screenRecordingGranted,
                        statusText: viewModel.screenRecordingGranted ? "Granted" : "Needs Access",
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
                            Text(viewModel.screenRecordingHint ?? "Drag FeedbackRecorder.app from Finder (right) into Screen Recording (left), then toggle it on.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Open Settings & App Side-by-Side") {
                                viewModel.openSettingsAndAppSideBySide()
                            }
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 8)
                    }
                }

                // 2. Microphone
                checklistRow(
                    title: "Microphone Permission",
                    subtitle: "Required to record your spoken commentary for local whisper.cpp transcription.",
                    isReady: viewModel.microphoneStatus == .authorized,
                    statusText: microphoneStatusLabel,
                    buttonTitle: viewModel.microphoneStatus == .authorized ? "Granted" : "Grant Access",
                    buttonDisabled: viewModel.microphoneStatus == .authorized
                ) {
                    viewModel.requestMicrophone()
                }

                // 3. Target Project Folder
                checklistRow(
                    title: "Target Project Folder",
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
                Text("Tip: After toggling Screen Recording in System Settings, macOS may ask to reopen FeedbackRecorder.")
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
        .frame(width: 580, height: 650)
    }

    private var microphoneStatusLabel: String {
        switch viewModel.microphoneStatus {
        case .authorized:
            return "Granted"
        case .denied, .restricted:
            return "Denied"
        case .notDetermined:
            return "Not Requested"
        @unknown default:
            return "Unknown"
        }
    }

    private var projectSubtitle: String {
        if let url = viewModel.targetProjectURL {
            return "Saving sessions to \(url.path)/feedback/latest/"
        }
        return "Choose the repo or project folder where feedback/latest/FEEDBACK.md will be saved."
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
        self.viewModel = OnboardingViewModel(
            settings: settings,
            onChooseProjectFolder: onChooseProjectFolder,
            onDone: {
                closeWindow?()
            }
        )
        closeWindow = { [weak self] in
            self?.window?.close()
        }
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
