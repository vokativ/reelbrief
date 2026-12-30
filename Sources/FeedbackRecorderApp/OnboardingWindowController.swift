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
        // `-previewSetupAsNew YES`: show Setup as a brand-new user sees it (design checks; changes no permissions)
        if UserDefaults.standard.bool(forKey: "previewSetupAsNew") {
            screenRecordingGranted = false
            microphoneStatus = .notDetermined
        }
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
        // Track that the user is heading to System Settings to grant Screen Recording
        // (macOS "Quit & Reopen" can terminate the app without bringing it back).
        OnboardingWindowController.lastOpenedScreenRecordingSettingsAt = Date()
        // Puts ReelBrief in the Screen Recording list (switched off) so it only needs flipping on.
        // macOS shows its own prompt the first time; later calls just return.
        _ = CGRequestScreenCaptureAccess()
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
        OnboardingWindowController.lastOpenedScreenRecordingSettingsAt = nil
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

struct OnboardingView: View {
    @Bindable var viewModel: OnboardingViewModel

    /// Real height of everything in the window, measured (not guessed).
    @State private var contentHeight: CGFloat = 700
    /// True while part of the content is hidden below the window's bottom edge.
    @State private var hasMoreBelow = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    content
                    Color.clear.frame(height: 1).id("setup-bottom")
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.visible)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.containerSize.height < geo.contentSize.height - 12
            } action: { _, more in
                withAnimation(.easeOut(duration: 0.2)) { hasMoreBelow = more }
            }
            // When the screen is too short for everything, say so: a fade plus a "More below" button
            .overlay(alignment: .bottom) {
                if hasMoreBelow {
                    moreBelowCue {
                        withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("setup-bottom", anchor: .bottom) }
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .frame(width: 600, height: windowHeight)
    }

    private func moreBelowCue(scroll: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color(nsColor: .windowBackgroundColor).opacity(0),
                                    Color(nsColor: .windowBackgroundColor)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 36)
                .allowsHitTesting(false)
            HStack {
                Spacer()
                Button(action: scroll) {
                    HStack(spacing: 6) {
                        Text("More below")
                            .font(.callout.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.callout.weight(.bold))
                            .symbolEffect(.bounce, options: .repeat(.periodic(delay: 2.5)))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.accentColor))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .help("Scroll down to see the rest of Setup")
                .accessibilityLabel("Scroll down to see the rest of Setup")
                Spacer()
            }
            .padding(.bottom, 12)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    /// As tall as the content, so nothing needs scrolling — unless the screen is too short for it.
    private var windowHeight: CGFloat {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let titleBar: CGFloat = 32
        var available = (screen?.visibleFrame.height ?? 900) - titleBar - 8
        // `-previewSetupMaxHeight 600`: pretend the screen is short (design checks)
        let previewMax = UserDefaults.standard.double(forKey: "previewSetupMaxHeight")
        if previewMax > 0 { available = min(available, previewMax) }
        return min(contentHeight, max(420, available))
    }

    private var content: some View {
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
                    Text("Show and tell for your screen.\nPrivate and free on your Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                // The promises sit in the header's empty right side, so they cost no height
                VStack(alignment: .leading, spacing: 4) {
                    promise("lock.fill", "100% on this Mac")
                    promise("icloud.slash", "No cloud uploads")
                    promise("creditcard", "No API fees")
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
                    icon: "flag.fill",
                    tint: .orange,
                    title: "2. Flag problems",
                    detail: "Press \(HotKeyManager.flagShortcutDisplay) or say “flag this”. Notes & shots are automatic."
                )
                storyCard(
                    icon: "doc.on.doc.fill",
                    tint: .green,
                    title: "3. Paste or save",
                    detail: "Check your notes, then copy one AI prompt."
                )
            }

            Divider()

            // Setup Checklist
            VStack(alignment: .leading, spacing: 10) {
                // Allowed permissions are small green chips on the title line (no vertical space);
                // only what still needs doing gets a full row below.
                HStack(spacing: 8) {
                    Text("1. Permissions")
                        .font(.headline)
                        .fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    if viewModel.microphoneStatus == .authorized {
                        allowedChip("mic.fill", "Microphone")
                    }
                    if viewModel.screenRecordingGranted {
                        allowedChip("rectangle.dashed.badge.record", "Screen Recording")
                    }
                    Spacer(minLength: 0)
                    if !permissionsDone {
                        Button("Refresh Status") {
                            viewModel.refreshStatus()
                        }
                        .controlSize(.small)
                    }
                }

                if viewModel.microphoneStatus != .authorized {
                    // Microphone first: a simple yes/no popup, no restart (Screen Recording needs System Settings + a restart)
                    checklistRow(
                        title: "Microphone",
                        subtitle: "Lets ReelBrief hear your voice so it can write down what you say. A quick popup — no restart.",
                        isReady: viewModel.microphoneStatus == .authorized,
                        statusText: microphoneStatusLabel,
                        buttonTitle: viewModel.microphoneStatus == .authorized ? "Allowed" : "Allow Access",
                        buttonDisabled: viewModel.microphoneStatus == .authorized
                    ) {
                        viewModel.requestMicrophone()
                    }
                }

                if !viewModel.screenRecordingGranted {
                    // Screen Recording (ONE clear button + looping drag-and-drop animation when needed)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: viewModel.screenRecordingGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(viewModel.screenRecordingGranted ? .green : .orange)
                                .accessibilityHidden(true)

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
                                if !viewModel.screenRecordingGranted {
                                    Text("Turn on ReelBrief in Screen Recording. Not in the list? Drag it in from Applications.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            Spacer(minLength: 8)

                            if !viewModel.screenRecordingGranted {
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
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, viewModel.screenRecordingGranted ? 7 : 10)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                // Speech-to-Text is not a permission: only shown when something must be installed
                if !viewModel.dependencyStatus.isFeedbackReady {
                    // Local Tools (ffmpeg + whisper-cpp for Feedback modes)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: viewModel.dependencyStatus.isFeedbackReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(viewModel.dependencyStatus.isFeedbackReady ? .green : .orange)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("Speech-to-Text")
                                        .font(.subheadline.weight(.semibold))
                                    Text(viewModel.dependencyStatus.isFeedbackReady
                                         ? (viewModel.dependencyStatus.hasAppleSpeech ? "Built in" : "Ready")
                                         : "Needed")
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background((viewModel.dependencyStatus.isFeedbackReady ? Color.green : Color.orange).opacity(0.15))
                                        .foregroundStyle(viewModel.dependencyStatus.isFeedbackReady ? .green : .orange)
                                        .clipShape(Capsule())
                                }
                                if !viewModel.dependencyStatus.isFeedbackReady {
                                    Text("Install Whisper to turn speech into notes on this Mac. On first use, ReelBrief downloads English speech files from Hugging Face (about 149 MB). Your recordings stay here. Video Only works without Whisper.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, viewModel.dependencyStatus.isFeedbackReady ? 7 : 10)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            // 2. Unified Default Mode & Save Location Card
            VStack(alignment: .leading, spacing: 10) {
                Text("2. What You Get & Where It's Saved")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 10) {
                    ModePicker(selected: viewModel.selectedMode) { mode in
                        viewModel.selectMode(mode)
                    }
                    Text("You can switch any time from the menu bar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    HStack(alignment: .center, spacing: 10) {
                        // A save folder always exists, so no status badge: just where it goes
                        Image(systemName: "folder.fill")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(viewModel.selectedMode == .videoOnly ? "Videos are saved to" : "Briefs are saved to")
                                .font(.subheadline.weight(.semibold))
                            Text(saveLocationDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(isUsingDefaultForCurrentMode && viewModel.selectedMode != .videoOnly
                                 ? "Used for every recording until you change it. Tip: pick your project folder so your AI assistant finds the brief."
                                 : "Used for every recording until you change it.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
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

            // Footer
            HStack {
                if !viewModel.screenRecordingGranted {
                    Text("After you allow Screen Recording, macOS asks to quit & reopen ReelBrief. It comes back on its own.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
        .frame(width: 600, alignment: .topLeading)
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
            return "Change…"
        }
        return viewModel.isUsingDefaultProjectFolder ? "Choose Project Folder…" : "Change…"
    }

    private func storyCard(icon: String, tint: Color, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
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
        .accessibilityElement(children: .combine)
    }

    private var permissionsDone: Bool {
        viewModel.microphoneStatus == .authorized && viewModel.screenRecordingGranted
            && viewModel.dependencyStatus.isFeedbackReady
    }

    /// A granted permission: one small green outlined chip with a check.
    private func allowedChip(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .heavy))
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
            Text(title)
                .font(.caption.weight(.semibold))
        }
        .fixedSize()
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(Color.green)
        .background(Capsule().fill(Color.green.opacity(0.10)))
        .overlay(Capsule().strokeBorder(Color.green.opacity(0.55), lineWidth: 1))
        .help("\(title) is allowed")
        .accessibilityLabel("\(title) allowed")
    }

    private func promise(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
                .frame(width: 14)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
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
                // Allowed = nothing to do: fold to one line. The explanation only shows while it's needed.
                if !isReady {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            if !isReady {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
                    .disabled(buttonDisabled)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isReady ? 7 : 10)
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Animation showing how to drag ReelBrief from Applications into Screen Recording settings and switch it on")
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
    /// Set only when the user clicks "Open Settings & Applications" so a normal Quit while
    /// Setup is open never respawns the app behind the user's back.
    static var lastOpenedScreenRecordingSettingsAt: Date?

    private let settings: AppSettings
    private let viewModel: OnboardingViewModel
    private let onDidClose: ((Bool) -> Void)?
    private var window: NSWindow?
    private var resizeObserver: (any NSObjectProtocol)?
    private var keyObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private var pollTimer: Timer?
    private var closedAsCompleted = false

    init(
        settings: AppSettings,
        onChooseProjectFolder: @escaping () -> URL?,
        onChooseVideoFolder: @escaping () -> Void,
        onDidClose: ((Bool) -> Void)? = nil
    ) {
        self.settings = settings
        self.onDidClose = onDidClose
        var closeWindow: ((Bool) -> Void)?
        self.viewModel = OnboardingViewModel(
            settings: settings,
            onChooseProjectFolder: onChooseProjectFolder,
            onChooseVideoFolder: onChooseVideoFolder,
            onDone: { [weak settings] in
                let completed = settings?.hasCompletedOnboarding == true && CGPreflightScreenCaptureAccess()
                closeWindow?(completed)
            }
        )
        closeWindow = { [weak self] completed in
            self?.closedAsCompleted = completed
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

            // When the content grows, the window grows: keep it fully on screen (below the menu bar).
            self.resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: newWindow,
                queue: .main
            ) { [weak newWindow] _ in
                MainActor.assumeIsolated {
                    guard let newWindow, let visible = (newWindow.screen ?? NSScreen.main)?.visibleFrame else { return }
                    var frame = newWindow.frame
                    if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
                    if frame.minY < visible.minY { frame.origin.y = max(visible.minY, visible.maxY - frame.height) }
                    if frame != newWindow.frame { newWindow.setFrame(frame, display: true) }
                }
            }

            self.keyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: newWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.viewModel.refreshStatus()
                }
            }

            let windowID = ObjectIdentifier(newWindow)
            self.closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: newWindow,
                queue: .main
            ) { [weak self] _ in
                // Synchronously (the observer runs on the main queue), so a quick reopen can't be undone by it
                MainActor.assumeIsolated { DockPresence.closed(windowID) }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let completed = self.closedAsCompleted
                    self.closedAsCompleted = false
                    OnboardingWindowController.lastOpenedScreenRecordingSettingsAt = nil
                    self.settings.wasInSetupBeforeQuit = false
                    UserDefaults.standard.synchronize()
                    self.stopPolling()
                    self.onDidClose?(completed)
                }
            }
        }

        // Only persist wasInSetupBeforeQuit when Screen Recording is not yet granted (the TCC Quit & Reopen case).
        settings.wasInSetupBeforeQuit = !CGPreflightScreenCaptureAccess()
        UserDefaults.standard.synchronize()

        // Show ReelBrief's vintage cameraman icon in the Dock & Cmd+Tab while Setup is open
        if let window { DockPresence.opened(ObjectIdentifier(window)) }
        startPolling()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
