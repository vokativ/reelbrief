import AppKit
import AVFoundation
import CoreGraphics
import FeedbackCore
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class OnboardingViewModel {
    private let settings: AppSettings
    private let onChooseProjectFolder: () -> URL?
    private let onChooseVideoFolder: () -> Void
    private let onDone: () -> Void

    var screenRecordingGranted: Bool = false
    var microphoneStatus: AVAuthorizationStatus = .notDetermined
    var dependencyStatus: DependencyStatus = DependencyChecker.check()
    var justCopiedInstallPrompt: Bool = false
    var justCopiedInstallCommand: Bool = false
    var selectedMode: RecordingMode = .feedbackOnly
    var targetProjectURL: URL?
    var effectiveProjectURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/ReelBrief", isDirectory: true)
    var isUsingDefaultProjectFolder: Bool = true
    var isUsingDefaultVideoFolder: Bool = true
    var videoOnlyDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies/ReelBrief", isDirectory: true)

    var isSaveLocationReady: Bool {
        true
    }

    var isMicrophoneReady: Bool {
        !settings.captureMic || microphoneStatus == .authorized
    }

    var isToolsReady: Bool {
        selectedMode == .videoOnly || dependencyStatus.isFeedbackReady
    }

    var allReady: Bool {
        screenRecordingGranted && isMicrophoneReady && isSaveLocationReady && isToolsReady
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
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        dependencyStatus = DependencyChecker.check()
        selectedMode = settings.lastRecordingMode
        targetProjectURL = settings.targetProjectURL
        effectiveProjectURL = settings.effectiveProjectURL
        isUsingDefaultProjectFolder = settings.isUsingDefaultProjectFolder
        isUsingDefaultVideoFolder = settings.isUsingDefaultVideoFolder
        videoOnlyDirectory = settings.videoOnlyOutputDirectory
    }

    func selectMode(_ mode: RecordingMode) {
        settings.lastRecordingMode = mode
        refreshStatus()
    }

    func openSettingsAndApplications() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        let appURL = Bundle.main.bundleURL
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        }
    }

    func openScreenRecordingSettings() {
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

    func copyInstallPrompt() {
        guard let prompt = dependencyStatus.aiInstallPrompt else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(prompt, forType: .string)

        justCopiedInstallPrompt = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            self?.justCopiedInstallPrompt = false
        }
    }

    func copyInstallCommand() {
        guard let command = dependencyStatus.brewInstallCommand else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)

        justCopiedInstallCommand = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            self?.justCopiedInstallCommand = false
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
        settings.wasInSetupBeforeQuit = false
        UserDefaults.standard.synchronize()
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
                    detail: "Press \(HotKeyManager.defaultShortcutDisplay). Speak as you click."
                )
                storyCard(
                    icon: "sparkles.rectangle.stack",
                    tint: .blue,
                    title: "2. Auto notes & shots",
                    detail: "Writes your notes. Pairs before/after shots."
                )
                storyCard(
                    icon: "doc.on.doc.fill",
                    tint: .green,
                    title: "3. Paste or save",
                    detail: "Copy one AI prompt, or save a video."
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

                // Screen Recording (ONE clear button + looping drag-and-drop animation when needed)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: viewModel.screenRecordingGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(viewModel.screenRecordingGranted ? .green : .orange)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Screen Recording")
                                    .font(.subheadline.weight(.semibold))
                                Text(viewModel.screenRecordingGranted ? "Allowed" : "Needed")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((viewModel.screenRecordingGranted ? Color.green : Color.orange).opacity(0.15))
                                    .foregroundStyle(viewModel.screenRecordingGranted ? .green : .orange)
                                    .clipShape(Capsule())
                            }
                            Text(viewModel.screenRecordingGranted
                                 ? "ReelBrief can capture your screen and screenshots."
                                 : "Drag ReelBrief from Applications into Screen Recording, then flip it on.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        if viewModel.screenRecordingGranted {
                            Button("Open Settings") {
                                viewModel.openScreenRecordingSettings()
                            }
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Button("Open Settings & Applications") {
                                viewModel.openSettingsAndApplications()
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    if !viewModel.screenRecordingGranted {
                        ScreenRecordingDragAnimationView()
                    }

                    Text("Heads up: On your first recording, macOS asks to 'bypass the private window picker.' Click **Allow** — every 1-click Mac screen recorder needs this.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))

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

                // Local Tools (ffmpeg + whisper-cpp for Feedback modes)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: viewModel.dependencyStatus.isFeedbackReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(viewModel.dependencyStatus.isFeedbackReady ? .green : .orange)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Local Tools")
                                    .font(.subheadline.weight(.semibold))
                                Text(viewModel.dependencyStatus.isFeedbackReady ? "All tools ready" : "Needed")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((viewModel.dependencyStatus.isFeedbackReady ? Color.green : Color.orange).opacity(0.15))
                                    .foregroundStyle(viewModel.dependencyStatus.isFeedbackReady ? .green : .orange)
                                    .clipShape(Capsule())
                            }
                            Text(viewModel.dependencyStatus.isFeedbackReady
                                 ? "ffmpeg and whisper-cpp are ready on your Mac."
                                 : "Missing: \(viewModel.dependencyStatus.missingFeedbackPackages.joined(separator: ", ")). Needed for notes & screenshots (Video Only works without them).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        if !viewModel.dependencyStatus.isFeedbackReady {
                            Button("Re-check") {
                                viewModel.refreshStatus()
                            }
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    if !viewModel.dependencyStatus.isFeedbackReady {
                        HStack(spacing: 8) {
                            Button {
                                viewModel.copyInstallPrompt()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: viewModel.justCopiedInstallPrompt ? "checkmark" : "sparkles")
                                        .font(.caption2)
                                    Text(viewModel.justCopiedInstallPrompt ? "Copied!" : "Copy AI Prompt")
                                        .font(.caption.weight(.semibold))
                                }
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(viewModel.justCopiedInstallPrompt ? Color.green.opacity(0.18) : Color.accentColor.opacity(0.14))
                                .foregroundStyle(viewModel.justCopiedInstallPrompt ? Color.green : Color.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)

                            Button {
                                viewModel.copyInstallCommand()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: viewModel.justCopiedInstallCommand ? "checkmark" : "terminal")
                                        .font(.caption2)
                                    Text(viewModel.justCopiedInstallCommand ? "Copied!" : "Copy Command")
                                        .font(.caption.weight(.semibold))
                                }
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(viewModel.justCopiedInstallCommand ? Color.green.opacity(0.18) : Color.primary.opacity(0.08))
                                .foregroundStyle(viewModel.justCopiedInstallCommand ? Color.green : Color.primary)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.leading, 32)
                    }
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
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
                                Text(viewModel.selectedMode == .videoOnly ? "Videos Folder" : "Save Folder")
                                    .font(.subheadline.weight(.semibold))
                                Text("Ready")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.15))
                                    .foregroundStyle(.green)
                                    .clipShape(Capsule())
                            }
                            Text(saveLocationDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if isUsingDefaultForCurrentMode {
                                Text("Saves here by default. Pick your project folder anytime.")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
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
                Text("macOS may ask to reopen ReelBrief after you allow Screen Recording.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(viewModel.allReady ? "Done — Ready to Record" : "I'll Finish Later") {
                    viewModel.completeOnboarding()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(22)
        .frame(
            width: 600,
            height: (viewModel.screenRecordingGranted ? 690 : 815) + (viewModel.dependencyStatus.isFeedbackReady ? 0 : 40)
        )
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

    private var isUsingDefaultForCurrentMode: Bool {
        viewModel.selectedMode == .videoOnly
            ? viewModel.isUsingDefaultVideoFolder
            : viewModel.isUsingDefaultProjectFolder
    }

    private var saveLocationDescription: String {
        if viewModel.selectedMode == .videoOnly {
            let base = viewModel.abbreviateHome(viewModel.videoOnlyDirectory.path)
            return viewModel.isUsingDefaultVideoFolder ? "\(base) (Default)" : base
        }
        let base = viewModel.abbreviateHome(viewModel.effectiveProjectURL.path)
        return viewModel.isUsingDefaultProjectFolder ? "\(base) (Default)" : base
    }

    private var saveLocationButtonTitle: String {
        if viewModel.selectedMode == .videoOnly {
            return "Change Folder..."
        }
        return viewModel.isUsingDefaultProjectFolder ? "Choose Project Folder..." : "Change Folder..."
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

/// Native, Retina-crisp looping SwiftUI visual guide showing how to drag ReelBrief.app
/// from Applications (right) into System Settings -> Screen Recording (left) and flip it ON.
/// Automatically cancels on disappear for 0.0% idle CPU.
private struct ScreenRecordingDragAnimationView: View {
    private enum Phase {
        case idle
        case pickedUp
        case dragging
        case dropped
        case toggledOn
    }

    @State private var phase: Phase = .idle

    private var isDragging: Bool {
        phase == .pickedUp || phase == .dragging
    }

    private var showDropHighlight: Bool {
        phase == .dragging
    }

    private var showAddedRow: Bool {
        phase == .dropped || phase == .toggledOn
    }

    private var isToggleOn: Bool {
        phase == .toggledOn
    }

    // Coordinates inside the 536 x 126 animation stage
    private var iconOffset: CGSize {
        switch phase {
        case .idle:
            return CGSize(width: 126, height: 12)
        case .pickedUp:
            return CGSize(width: 126, height: 6)
        case .dragging, .dropped, .toggledOn:
            return CGSize(width: -126, height: 10)
        }
    }

    private var cursorOffset: CGSize {
        switch phase {
        case .idle:
            return CGSize(width: 150, height: 28)
        case .pickedUp:
            return CGSize(width: 136, height: 18)
        case .dragging:
            return CGSize(width: -114, height: 22)
        case .dropped:
            return CGSize(width: -58, height: 18)
        case .toggledOn:
            return CGSize(width: -52, height: 18)
        }
    }

    var body: some View {
        ZStack {
            // Subtle backdrop stage
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(0.035))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )

            // Two mini macOS windows side-by-side
            HStack(spacing: 22) {
                // LEFT: System Settings -> Screen Recording
                miniWindow(title: "Screen Recording", icon: "gearshape.fill", accent: .blue) {
                    VStack(spacing: 5) {
                        // Subtle placeholder row
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.primary.opacity(0.10))
                                .frame(width: 14, height: 14)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.primary.opacity(0.10))
                                .frame(width: 72, height: 6)
                            Spacer()
                            Capsule()
                                .fill(Color.primary.opacity(0.12))
                                .frame(width: 22, height: 12)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)

                        // ReelBrief row (appears on drop, toggles ON green)
                        HStack(spacing: 6) {
                            if showAddedRow {
                                Image(nsImage: NSApplication.shared.applicationIconImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 15, height: 15)
                                    .clipShape(RoundedRectangle(cornerRadius: 3.5))
                                Text("ReelBrief")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                // Animated mini macOS toggle switch
                                ZStack(alignment: isToggleOn ? .trailing : .leading) {
                                    Capsule()
                                        .fill(isToggleOn ? Color.green : Color.primary.opacity(0.18))
                                        .frame(width: 24, height: 13)
                                    Circle()
                                        .fill(Color.white)
                                        .frame(width: 10, height: 10)
                                        .padding(1.5)
                                        .shadow(color: .black.opacity(0.2), radius: 1, x: 0, y: 0.5)
                                }
                            } else {
                                Text(showDropHighlight ? "Drop ReelBrief here" : "Drag ReelBrief here")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(showDropHighlight ? Color.accentColor : Color.secondary)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(showDropHighlight ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(
                                    showDropHighlight ? Color.accentColor : Color.primary.opacity(0.10),
                                    style: StrokeStyle(lineWidth: showDropHighlight ? 1.5 : 1, dash: showAddedRow ? [] : [3, 2])
                                )
                        )
                    }
                    .padding(6)
                }

                // Subtle directional arrow between windows
                Image(systemName: "arrow.left")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary.opacity(0.6))

                // RIGHT: Finder -> Applications
                miniWindow(title: "Applications", icon: "folder.fill", accent: .cyan) {
                    HStack(spacing: 10) {
                        VStack(spacing: 3) {
                            Image(nsImage: NSApplication.shared.applicationIconImage)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 28, height: 28)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .opacity(isDragging ? 0.35 : 1.0)
                            Text("ReelBrief.app")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.16))
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(8)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            // Flying dragged ReelBrief icon
            if isDragging {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.28), radius: 6, x: 0, y: 4)
                    .scaleEffect(phase == .pickedUp ? 1.08 : 1.0)
                    .offset(iconOffset)
            }

            // Animated pointer cursor
            Image(systemName: isDragging ? "hand.draw.fill" : "cursorarrow")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .shadow(color: .white.opacity(0.8), radius: 1, x: 0, y: 0)
                .offset(cursorOffset)
        }
        .frame(height: 126)
        .task {
            while !Task.isCancelled {
                phase = .idle
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.25)) {
                    phase = .pickedUp
                }
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: 0.95)) {
                    phase = .dragging
                }
                try? await Task.sleep(for: .milliseconds(1000))
                guard !Task.isCancelled else { break }

                withAnimation(.easeOut(duration: 0.25)) {
                    phase = .dropped
                }
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { break }

                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                    phase = .toggledOn
                }
                try? await Task.sleep(for: .milliseconds(1350))
            }
        }
    }

    private func miniWindow<Content: View>(
        title: String,
        icon: String,
        accent: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            // Mini macOS title bar
            HStack(spacing: 4) {
                Circle().fill(Color.red.opacity(0.75)).frame(width: 6, height: 6)
                Circle().fill(Color.yellow.opacity(0.75)).frame(width: 6, height: 6)
                Circle().fill(Color.green.opacity(0.75)).frame(width: 6, height: 6)
                Spacer(minLength: 4)
                Image(systemName: icon)
                    .font(.system(size: 8.5))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05))

            Divider()

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: 102)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 1)
    }
}

@MainActor
final class OnboardingWindowController {
    private let settings: AppSettings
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
        self.settings = settings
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
                    self?.settings.wasInSetupBeforeQuit = false
                    UserDefaults.standard.synchronize()
                    self?.stopPolling()
                    NSApp.setActivationPolicy(.accessory)
                    self?.onDidClose?()
                }
            }
        }

        // Persist that the user is actively in Setup so macOS "Quit & Reopen"
        // restores the Setup window cleanly upon relaunch (even if TCC sends SIGKILL).
        settings.wasInSetupBeforeQuit = true
        UserDefaults.standard.synchronize()

        // Show ReelBrief's vintage cameraman icon in the Dock & Cmd+Tab while Setup is open
        NSApp.setActivationPolicy(.regular)
        startPolling()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
