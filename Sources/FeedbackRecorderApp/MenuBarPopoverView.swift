import AppKit
import CoreGraphics
import FeedbackCore
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class PopoverViewModel {
    enum StatusKind: Equatable {
        case ready
        case recording(elapsed: String)
        case processing(label: String)
        case downloading(percent: Int)
    }

    var status: StatusKind = .ready
    var selectedMode: RecordingMode = .feedbackOnly
    var captureMic: Bool = true
    var captureSystemAudio: Bool = true
    var askBeforeRecording: Bool = false
    var sensitivity: DiffSensitivity = .medium
    var effectiveProjectURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/ReelBrief", isDirectory: true)
    var isUsingDefaultProjectFolder: Bool = true
    var videoOnlyDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies/ReelBrief", isDirectory: true)
    var isUsingDefaultVideoFolder: Bool = true
    var latestFeedbackExists: Bool = false
    var latestVideoExists: Bool = false
    var lastSummary: String?
    var screenRecordingGranted: Bool = true
    var microphoneGranted: Bool = true
    var dependencyStatus: DependencyStatus = DependencyChecker.check()
    var voiceModelInstalled: Bool = true
    var justCopiedPrompt: Bool = false
    var justCopiedInstallPrompt: Bool = false
    var justCopiedInstallCommand: Bool = false

    // Lazy-loaded when "More & Devices" opens
    var displays: [DisplayOption] = []
    var selectedDisplayID: CGDirectDisplayID?
    var mobileDevices: [MobileDevice] = []
    var selectedMobileDevice: MobileDevice?
    var isRefreshingSources: Bool = false

    // Callbacks into MenuBarController
    var onToggleRecording: (() -> Void)?
    var onSelectMode: ((RecordingMode) -> Void)?
    var onChooseSaveFolder: (() -> Void)?
    var onToggleMic: (() -> Void)?
    var onToggleSystemAudio: (() -> Void)?
    var onCopyPrompt: (() -> Void)?
    var onCopyInstallPrompt: (() -> Void)?
    var onCopyInstallCommand: (() -> Void)?
    var onRecheckDependencies: (() -> Void)?
    var onOpenLatestFeedback: (() -> Void)?
    var onOpenLatestVideo: (() -> Void)?
    var onRefreshSources: (() -> Void)?
    var onSelectDisplay: ((CGDirectDisplayID?) -> Void)?
    var onSelectMobileDevice: ((MobileDevice) -> Void)?
    var onSelectSensitivity: ((DiffSensitivity) -> Void)?
    var onToggleAskBefore: (() -> Void)?
    var onDownloadModel: (() -> Void)?
    var onShowOnboarding: (() -> Void)?
    var onQuit: (() -> Void)?

    var isBusy: Bool {
        switch status {
        case .processing, .downloading:
            return true
        case .ready, .recording:
            return false
        }
    }

    var isRecording: Bool {
        if case .recording = status { return true }
        return false
    }

    var needsScreenRecording: Bool {
        !screenRecordingGranted && selectedMobileDevice == nil
    }

    var needsMicPermission: Bool {
        captureMic && !microphoneGranted
    }

    var missingPermissionsText: String? {
        switch (needsScreenRecording, needsMicPermission) {
        case (true, true):
            return "Needs Screen Recording & Microphone"
        case (true, false):
            return "Needs Screen Recording access"
        case (false, true):
            return "Needs Microphone access"
        case (false, false):
            return nil
        }
    }

    var needsFeedbackTools: Bool {
        selectedMode != .videoOnly && !dependencyStatus.isFeedbackReady
    }

    var needsAnySetup: Bool {
        missingPermissionsText != nil || needsFeedbackTools
    }

    var activeSaveFolderName: String {
        if selectedMode == .videoOnly {
            return isUsingDefaultVideoFolder
                ? "Movies/ReelBrief"
                : videoOnlyDirectory.lastPathComponent
        }
        return isUsingDefaultProjectFolder
            ? "Documents/ReelBrief"
            : effectiveProjectURL.lastPathComponent
    }

    var activeSaveFolderPath: String {
        if selectedMode == .videoOnly {
            return videoOnlyDirectory.path
        }
        return effectiveProjectURL.path
    }

    var showLatestCard: Bool {
        latestFeedbackExists || latestVideoExists || lastSummary != nil
    }
}

struct MenuBarPopoverView: View {
    @Bindable var model: PopoverViewModel
    @State private var showMoreDrawer: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. Header
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                Text("ReelBrief")
                    .font(.headline)

                Spacer()

                statusBadge
            }

            // 2. Three Clean Inline Mode Pills
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    modePill(.feedbackOnly, label: "Feedback", icon: "doc.text.image")
                    modePill(.feedbackAndVideo, label: "+ Video", icon: "film.stack")
                    modePill(.videoOnly, label: "Video Only", icon: "video.fill")
                }

                Text(shortModeSubtitle(model.selectedMode))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }

            // Missing-Setup Banner (clickable right above Start Recording)
            if let missing = model.missingPermissionsText {
                Button {
                    model.onShowOnboarding?()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("\(missing) — Open Setup")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            // Missing Local Tools Banner (hidden immediately in Video Only mode)
            if model.needsFeedbackTools {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("Missing tools: \(model.dependencyStatus.missingFeedbackPackages.joined(separator: ", "))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Re-check") {
                            model.onRecheckDependencies?()
                        }
                        .font(.caption2.weight(.medium))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    Text("Needed for notes and screenshots. Video Only works without them.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Button {
                            model.onCopyInstallPrompt?()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: model.justCopiedInstallPrompt ? "checkmark" : "sparkles")
                                    .font(.caption2)
                                Text(model.justCopiedInstallPrompt ? "Copied!" : "Copy AI Prompt")
                                    .font(.caption2.weight(.semibold))
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(model.justCopiedInstallPrompt ? Color.green.opacity(0.18) : Color.accentColor.opacity(0.14))
                            .foregroundStyle(model.justCopiedInstallPrompt ? Color.green : Color.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)

                        Button {
                            model.onCopyInstallCommand?()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: model.justCopiedInstallCommand ? "checkmark" : "terminal")
                                    .font(.caption2)
                                Text(model.justCopiedInstallCommand ? "Copied!" : "Copy Command")
                                    .font(.caption2.weight(.semibold))
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(model.justCopiedInstallCommand ? Color.green.opacity(0.18) : Color.primary.opacity(0.08))
                            .foregroundStyle(model.justCopiedInstallCommand ? Color.green : Color.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.32), lineWidth: 1)
                )
            }

            // 3. Big Hero CTA Button
            heroButton

            // 4. Quick Row (Save Folder + Mic/System Audio chips)
            HStack(spacing: 6) {
                Button {
                    model.onChooseSaveFolder?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(model.activeSaveFolderName)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(model.activeSaveFolderPath)

                Spacer(minLength: 4)

                audioChip(
                    title: "Mic",
                    icon: model.needsMicPermission
                        ? "exclamationmark.triangle.fill"
                        : (model.captureMic ? "mic.fill" : "mic.slash.fill"),
                    isOn: model.captureMic,
                    isWarning: model.needsMicPermission
                ) {
                    model.onToggleMic?()
                }
                .layoutPriority(1)
                .help(model.needsMicPermission ? "Microphone permission needed — click Open Setup" : "Toggle microphone")

                audioChip(
                    title: "System",
                    icon: model.captureSystemAudio ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    isOn: model.captureSystemAudio,
                    isWarning: false
                ) {
                    model.onToggleSystemAudio?()
                }
                .layoutPriority(1)
            }

            // 5. Latest Result Card
            if model.showLatestCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.lastSummary ?? (model.latestFeedbackExists ? "Latest feedback ready" : "Latest video ready"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Button {
                            model.onCopyPrompt?()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: model.justCopiedPrompt ? "checkmark" : "doc.on.doc")
                                    .font(.caption2)
                                Text(model.justCopiedPrompt ? "Copied!" : "Copy AI Prompt")
                                    .font(.caption.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(model.justCopiedPrompt ? Color.green.opacity(0.18) : Color.accentColor.opacity(0.14))
                            .foregroundStyle(model.justCopiedPrompt ? Color.green : Color.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)

                        if model.latestFeedbackExists {
                            Button {
                                model.onOpenLatestFeedback?()
                            } label: {
                                Text("Open Folder")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(0.07))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        } else if model.latestVideoExists {
                            Button {
                                model.onOpenLatestVideo?()
                            } label: {
                                Text("Open Video")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(0.07))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }

            // 6. Collapsible "More & Devices" Drawer (closed by default)
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showMoreDrawer.toggle()
                    }
                    if showMoreDrawer {
                        model.onRefreshSources?()
                    }
                } label: {
                    HStack {
                        Image(systemName: showMoreDrawer ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 10)
                        Text("More & Devices")
                            .font(.caption.weight(.semibold))
                        if let mobile = model.selectedMobileDevice {
                            Text("· \(mobile.name)")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                        }
                        Spacer()
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showMoreDrawer {
                    VStack(alignment: .leading, spacing: 10) {
                        // Capture Source (Desktop + Phones & Simulators)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Capture Source")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(model.isRefreshingSources ? "Scanning..." : "Refresh") {
                                    model.onRefreshSources?()
                                }
                                .font(.caption2)
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.accentColor)
                                .disabled(model.isRefreshingSources)
                            }

                            if model.displays.isEmpty {
                                sourceRow(
                                    title: "Desktop (Main Screen)",
                                    icon: "display",
                                    isSelected: model.selectedMobileDevice == nil
                                ) {
                                    model.onSelectDisplay?(nil)
                                }
                            } else {
                                ForEach(model.displays, id: \.displayID) { display in
                                    let isSelected = model.selectedMobileDevice == nil
                                        && (model.selectedDisplayID == display.displayID
                                            || (model.selectedDisplayID == nil && display.displayID == model.displays.first?.displayID))
                                    sourceRow(
                                        title: display.label,
                                        icon: "display",
                                        isSelected: isSelected
                                    ) {
                                        model.onSelectDisplay?(display.displayID)
                                    }
                                }
                            }

                            if !model.mobileDevices.isEmpty {
                                ForEach(model.mobileDevices, id: \.id) { device in
                                    sourceRow(
                                        title: device.menuTitle,
                                        icon: "iphone",
                                        isSelected: model.selectedMobileDevice == device
                                    ) {
                                        model.onSelectMobileDevice?(device)
                                    }
                                }
                            } else {
                                Text("Connect Android or boot iOS Simulator.")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.top, 2)
                            }
                        }

                        Divider()

                        // Screenshot Sensitivity (short segment titles — zero overflow!)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Screenshot Sensitivity")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)

                            Picker("Screenshot Sensitivity", selection: Binding(
                                get: { model.sensitivity },
                                set: { model.onSelectSensitivity?($0) }
                            )) {
                                ForEach(DiffSensitivity.allCases, id: \.self) { preset in
                                    Text(shortSensitivityTitle(preset)).tag(preset)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: .infinity)

                            Text(shortSensitivityHint(model.sensitivity))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        // Ask before recording
                        Toggle("Ask mode before recording", isOn: Binding(
                            get: { model.askBeforeRecording },
                            set: { _ in model.onToggleAskBefore?() }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.caption)

                        // Voice Model status
                        HStack {
                            Image(systemName: model.voiceModelInstalled ? "checkmark.circle.fill" : "arrow.down.circle")
                                .foregroundStyle(model.voiceModelInstalled ? .green : .orange)
                                .font(.caption)
                            Text(model.voiceModelInstalled ? "Offline voice model ready" : "Voice model needed (~148 MB)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !model.voiceModelInstalled {
                                Button("Download") {
                                    model.onDownloadModel?()
                                }
                                .controlSize(.mini)
                                .disabled(model.isBusy)
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            Divider()

            // 7. Clean Footer
            HStack {
                Button("Setup & Guide") {
                    model.onShowOnboarding?()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)

                Spacer()

                Button("Quit") {
                    model.onQuit?()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(14)
        .frame(width: 336)
    }

    // MARK: - Subviews

    @ViewBuilder
    private var statusBadge: some View {
        switch model.status {
        case .ready:
            if model.needsAnySetup {
                badgePill("Setup Needed", color: .orange)
            } else {
                badgePill("Ready", color: .green)
            }
        case .recording(let elapsed):
            badgePill("REC \(elapsed)", color: .red)
        case .processing:
            badgePill("Working", color: .orange)
        case .downloading(let pct):
            badgePill("Model \(pct)%", color: .blue)
        }
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    @ViewBuilder
    private var heroButton: some View {
        switch model.status {
        case .ready:
            Button {
                model.onToggleRecording?()
            } label: {
                HStack {
                    Image(systemName: "record.circle.fill")
                    Text("Start Recording")
                        .fontWeight(.semibold)
                    Spacer()
                    Text(HotKeyManager.defaultShortcutDisplay)
                        .font(.caption.monospaced())
                        .opacity(0.85)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity)
                .background(Color.accentColor)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)

        case .recording(let elapsed):
            Button {
                model.onToggleRecording?()
            } label: {
                HStack {
                    Image(systemName: "stop.circle.fill")
                    Text("Stop Recording")
                        .fontWeight(.semibold)
                    Spacer()
                    Text(elapsed)
                        .font(.callout.monospacedDigit().weight(.semibold))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity)
                .background(Color.red)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)

        case .processing(let label):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(label)
                    .font(.callout.weight(.medium))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 9))

        case .downloading(let pct):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Downloading voice model (\(pct)%)...")
                    .font(.callout.weight(.medium))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
    }

    private func modePill(_ mode: RecordingMode, label: String, icon: String) -> some View {
        let isSelected = model.selectedMode == mode
        return Button {
            model.onSelectMode?(mode)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(label)
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isSelected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(model.isRecording || model.isBusy)
    }

    private func audioChip(title: String, icon: String, isOn: Bool, isWarning: Bool, action: @escaping () -> Void) -> some View {
        let fg: Color = isWarning ? .orange : (isOn ? .accentColor : .secondary)
        let bg: Color = isWarning ? Color.orange.opacity(0.16) : (isOn ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
        return Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(title)
                    .font(.caption2.weight(.medium))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(bg)
            .foregroundStyle(fg)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(model.isRecording || model.isBusy)
    }

    private func sourceRow(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption2)
                    .frame(width: 14)
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func shortSensitivityTitle(_ preset: DiffSensitivity) -> String {
        switch preset {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    private func shortSensitivityHint(_ preset: DiffSensitivity) -> String {
        switch preset {
        case .low: return "Big changes only."
        case .medium: return "Popups and layout shifts."
        case .high: return "Small visual tweaks."
        }
    }

    private func shortModeSubtitle(_ mode: RecordingMode) -> String {
        switch mode {
        case .feedbackOnly:
            return "Notes and before/after shots. Deletes video."
        case .feedbackAndVideo:
            return "Notes, shots, and full .mp4 video."
        case .videoOnly:
            return "Clean .mp4 screen recording."
        }
    }
}
