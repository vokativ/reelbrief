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
    var isSelectedMobileDeviceConnected: Bool = true
    var hasIdeviceSyslog: Bool = false
    var isRefreshingSources: Bool = false
    var isDownloadingAndroidTools: Bool = false
    var androidToolsDownloadProgress: Double = 0
    var androidToolsError: String? = nil

    // Clicks, scope, speech, review
    var logClicks: Bool = false
    var nameClicks: Bool = false
    var accessibilityGranted: Bool = false
    var onlyAppBundleID: String?
    var onlyAppName: String?
    var recordableApps: [(bundleID: String, name: String)] = []
    var speechLanguage: String?
    var speechLanguages: [(id: String, name: String)] = []
    var latestSessionExists: Bool = false
    var reviewAfterRecording: Bool = true
    /// The most recent thing ReelBrief made, wherever it was saved.
    var latestResult: LatestResult?
    var lastError: String?
    var soundsEnabled: Bool = true
    var compatibleVideo: Bool = false
    var settingsPanelOpen = false
    var saveSubtitles = true
    var showMenuBarHint: Bool = false
    var onDismissMenuBarHint: (() -> Void)?
    var onToggleSubtitles: (() -> Void)?
    var onToggleSettingsPanel: (() -> Void)?
    var onSettingsPanelContentHeight: ((CGFloat) -> Void)?
    var onToggleCompatibleVideo: (() -> Void)?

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
    var onDownloadAndroidTools: (() -> Void)?
    var onShowOnboarding: (() -> Void)?
    var onShowAbout: (() -> Void)?
    var onQuit: (() -> Void)?
    var onReviewLatest: (() -> Void)?
    var onToggleLogClicks: (() -> Void)?
    var onToggleNameClicks: (() -> Void)?
    var onSelectOnlyApp: ((String?, String?) -> Void)?
    var onSelectLanguage: ((String?) -> Void)?
    var onToggleReviewAfter: (() -> Void)?
    var onToggleSounds: (() -> Void)?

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

    var hasMultipleCaptureSources: Bool {
        displays.count > 1 || !mobileDevices.isEmpty || selectedMobileDevice != nil
    }

    var captureSourceCount: Int {
        max(1, displays.count)
            + mobileDevices.count
            + ((selectedMobileDevice != nil && !isSelectedMobileDeviceConnected) ? 1 : 0)
    }

    var activeCaptureSourceSummary: String {
        if let selected = selectedMobileDevice {
            if !isSelectedMobileDeviceConnected {
                return "Reconnect \(selected.name) to record it, or pick your Mac screen above."
            }
            switch selected.kind {
            case .iosDevice:
                if hasIdeviceSyslog && selected.udid != nil {
                    return "Records your iPhone screen over the cable, your voice, and behind-the-scenes app logs."
                } else if !hasIdeviceSyslog {
                    return "Records your iPhone screen over the cable and your voice — nothing extra to install."
                } else {
                    return "Records your iPhone screen over the cable and your voice (app logs skipped while multiple iPhones are plugged in)."
                }
            case .android:
                let via = selected.isWireless ? "Wi-Fi" : "the cable"
                return "Records your Android screen over \(via), your voice, and behind-the-scenes app logs."
            case .iosSimulator:
                return "Records your iOS Simulator screen, your voice, and behind-the-scenes app logs."
            }
        }
        if let appName = onlyAppName, onlyAppBundleID != nil {
            return "Records only \(appName) on this screen, your voice, and Mac sound."
        }
        return "Records this Mac screen, your voice, and Mac sound."
    }

    var activeCaptureSourceTitle: String {
        if let mobile = selectedMobileDevice {
            return mobile.menuTitle
        }
        if let selectedID = selectedDisplayID,
           let match = displays.first(where: { $0.displayID == selectedID }) {
            return match.label
        }
        return displays.first?.label ?? "Built-in Display"
    }

    var activeCaptureSourceIcon: String {
        if selectedMobileDevice != nil {
            return isSelectedMobileDeviceConnected ? "iphone" : "iphone.slash"
        }
        return "display"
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
        // Hidden while recording: the previous brief is noise then (and its buttons were easy to mistake)
        !isRecording && latestResult != nil
    }

    var macLanguageName: String {
        let id = Locale.preferredLanguages.first ?? Locale.current.identifier
        return Locale.current.localizedString(forIdentifier: id) ?? id
    }
}

struct MenuBarPopoverView: View {
    @Bindable var model: PopoverViewModel
    // `-previewOpenDrawers YES` on the command line opens both sections (for design screenshots)
    @State private var showAdvanced: Bool = UserDefaults.standard.bool(forKey: "previewOpenDrawers")
    @State private var showAndroidSetup: Bool = UserDefaults.standard.bool(forKey: "previewOpenDrawers")

    private var needsAndroidSetupControl: Bool {
        !model.dependencyStatus.isAndroidReady || model.isDownloadingAndroidTools || model.androidToolsError != nil
    }

    private var androidSetupExpanded: Bool {
        showAndroidSetup || model.isDownloadingAndroidTools || model.androidToolsError != nil
    }
    /// The same view type draws the side panel, so it can share the setting helpers.
    var isSettingsPanel = false
    /// Design snapshots only: ImageRenderer can't draw a ScrollView, so lay the panel out flat.
    var flatForSnapshot = false

    var body: some View {
        if isSettingsPanel { settingsPanelBody } else { mainBody }
    }

    // MARK: - Settings panel (beside the menu-bar window)

    private var settingsPanelBody: some View {
        VStack(spacing: 0) {
            // Mac style: a small round close button on the left, like Notification Center panels
            // (Windows/Linux builds put an × on the right instead)
            HStack(spacing: 10) {
                Button {
                    model.onToggleSettingsPanel?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.primary.opacity(0.10)))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
                .accessibilityLabel("Close settings")
                .accessibilityHint("Press Escape to close")
                Text("Settings & Devices")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if flatForSnapshot {
                VStack(alignment: .leading, spacing: 10) { settingsContent }.padding(14)
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    settingsContent
                }
                .padding(14)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    model.onSettingsPanelContentHeight?(height + 45)
                }
            }
            .scrollIndicators(.automatic)
            }
        }
        .frame(width: 348)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }

    @ViewBuilder
    private var settingsContent: some View {
            if model.isRecording {
                HStack(alignment: .top, spacing: 8) {
                    Circle().fill(Color.red).frame(width: 8, height: 8).padding(.top, 3)
                    Text("Recording in progress. Most changes take effect from your next recording.")
                        .font(.caption.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.25)))
            }
            // Capture Source (Desktop + Phones & Simulators)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    drawerTitle("Screen or Device")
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

                if let selected = model.selectedMobileDevice, !model.isSelectedMobileDeviceConnected {
                    sourceRow(
                        title: "\(selected.menuTitle) · Disconnected",
                        icon: "iphone.slash",
                        isSelected: true
                    ) {
                        model.onSelectMobileDevice?(selected)
                    }
                    Text("Reconnect \(selected.name) to record it, or pick your Mac screen above.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }

                if !model.mobileDevices.isEmpty {
                    ForEach(model.mobileDevices, id: \.self) { device in
                        sourceRow(
                            title: device.menuTitle,
                            icon: "iphone",
                            isSelected: model.selectedMobileDevice?.id == device.id
                                && model.selectedMobileDevice?.kind == device.kind
                        ) {
                            model.onSelectMobileDevice?(device)
                        }
                    }
                    if let selected = model.selectedMobileDevice,
                       model.isSelectedMobileDeviceConnected,
                       selected.kind == .iosDevice {
                        if model.hasIdeviceSyslog && selected.udid != nil {
                            Text("Records your iPhone screen over the cable, your voice, and behind-the-scenes app logs.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        } else if !model.hasIdeviceSyslog {
                            Text("Records your iPhone screen and your voice — nothing extra to install.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                            DisclosureGroup("Optional: add app logs") {
                                Text("App logs capture behind-the-scenes error messages from your phone alongside your screenshots, which helps developers and AI spot crashes faster. Your video and spoken notes work great without them.\n\nIf you want app logs on this Mac, install the free libimobiledevice helper in Terminal (brew install libimobiledevice) and click Refresh.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.top, 2)
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        } else {
                            Text("Records your iPhone screen and your voice. App logs are skipped while more than one iPhone is plugged in so logs never mix.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                } else if model.selectedMobileDevice == nil {
                    Text("Plug in an iPhone (cable) or Android phone, or open iOS Simulator.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }

                if needsAndroidSetupControl {
                    androidSetupToggleRow
                    if androidSetupExpanded {
                        androidHelperBox
                    }
                }
            }

            // What to record (desktop only — grayed out as "Not applicable" for phone recordings)
            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    drawerTitle("What to Record")
                    if model.selectedMobileDevice != nil {
                        Spacer()
                        Text("Not applicable")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Picker("What to Record", selection: Binding(
                    get: { model.onlyAppBundleID ?? "" },
                    set: { id in
                        let name = model.recordableApps.first { $0.bundleID == id }?.name
                        model.onSelectOnlyApp?(id.isEmpty ? nil : id, name)
                    }
                )) {
                    Text("Whole screen").tag("")
                    if let id = model.onlyAppBundleID, !model.recordableApps.contains(where: { $0.bundleID == id }) {
                        Text("Only \(model.onlyAppName ?? id)").tag(id)
                    }
                    ForEach(model.recordableApps, id: \.bundleID) { app in
                        Text("Only \(app.name)").tag(app.bundleID)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .disabled(model.selectedMobileDevice != nil)
                .opacity(model.selectedMobileDevice != nil ? 0.5 : 1.0)
                Text(model.selectedMobileDevice != nil
                     ? "Not applicable for phone recordings — ReelBrief always records the whole phone screen."
                     : model.onlyAppBundleID == nil
                     ? (!model.screenRecordingGranted
                        ? "Everything on the screen is recorded. To pick just one app, allow Screen Recording first (Open Setup above)."
                        : model.recordableApps.isEmpty
                        ? "Everything on the screen is recorded. To record just one app, open its window — it will show up in this list."
                        : "Everything on the screen is recorded. Or pick one app: only its windows are recorded, and other apps and notifications stay out.")
                     : "Only this app's windows are recorded. Other apps and notifications stay out of the video and pictures.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Speech
            VStack(alignment: .leading, spacing: 4) {
                drawerTitle("Language You Speak")
                Picker("Language", selection: Binding(
                    get: { model.speechLanguage ?? "" },
                    set: { model.onSelectLanguage?($0.isEmpty ? nil : $0) }
                )) {
                    Text("Same as this Mac (\(model.macLanguageName))").tag("")
                    if let lang = model.speechLanguage, !model.speechLanguages.contains(where: { $0.id == lang }) {
                        Text(Locale.current.localizedString(forIdentifier: lang) ?? lang).tag(lang)
                    }
                    ForEach(model.speechLanguages, id: \.id) { lang in
                        Text(lang.name).tag(lang.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                Text(model.dependencyStatus.hasAppleSpeech
                     ? "Speech-to-text: built into macOS, on this Mac."
                     : "Speech-to-text: Whisper, on this Mac.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // Ask before recording
            Divider()

            drawerTitle("Each Time You Record")
            settingToggle(
                "Ask which mode to use",
                detail: "Shows Brief / Brief + Video / Video before recording starts.",
                isOn: model.askBeforeRecording
            ) { model.onToggleAskBefore?() }

            // Voice Model status (only matters when Whisper is the speech engine)
            if !model.dependencyStatus.hasAppleSpeech {
            if !model.voiceModelInstalled {
                Text("ReelBrief downloads English speech files from Hugging Face once to turn your voice into notes and subtitles on this Mac. Your recordings stay here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

            settingToggle(
                "Show my notes when it's done",
                detail: "Opens a window where you can fix words, delete a note, or mark bugs and ideas before copying the AI prompt.",
                isOn: model.reviewAfterRecording
            ) { model.onToggleReviewAfter?() }

            settingToggle(
                "Play sounds",
                detail: "When recording starts and stops, when you flag, and when the brief is ready.",
                isOn: model.soundsEnabled
            ) { model.onToggleSounds?() }

            settingToggle(
                "Most compatible video (H.264)",
                detail: "Turn on if someone can't play your videos. Files get bigger.",
                isOn: model.compatibleVideo
            ) { model.onToggleCompatibleVideo?() }

            settingToggle(
                "Save subtitles with videos",
                detail: "When your voice is recognised, a subtitle file (.srt) is saved next to the video — for video players and YouTube, or as a starting point for your AI.",
                isOn: model.saveSubtitles
            ) { model.onToggleSubtitles?() }

            Divider()

            // Advanced (off by default)
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { showAdvanced.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .frame(width: 10)
                    Text("Advanced")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text("Change detail · Clicks \(model.logClicks ? "on" : "off")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showAdvanced {
                // How closely ReelBrief looks for screen changes (most people never change this)
                VStack(alignment: .leading, spacing: 5) {
                    drawerTitle("How Closely to Look for Changes")
                    Text("When the screen changes while you talk, your brief shows it before and after. How small a change should count?")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        ForEach(DiffSensitivity.allCases, id: \.self) { preset in
                            SensitivityTile(
                                preset: preset,
                                title: shortSensitivityTitle(preset),
                                caption: shortSensitivityHint(preset),
                                isSelected: preset == model.sensitivity
                            ) { model.onSelectSensitivity?(preset) }
                        }
                    }
                    Text(sensitivityExample(model.sensitivity))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    drawerTitle("Record My Clicks")
                    if model.selectedMobileDevice != nil {
                        Spacer()
                        Text("Not applicable")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Add my clicks as steps", isOn: Binding(
                        get: { model.logClicks },
                        set: { _ in model.onToggleLogClicks?() }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .disabled(model.selectedMobileDevice != nil)
                    Text(model.selectedMobileDevice != nil
                         ? "Not applicable for phone recordings — clicks are only recorded on your Mac screen."
                         : "Off by default. Writes down when and where you click and which app/window was in front, so your AI can repeat your steps. Never records typing or what's in text fields.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.selectedMobileDevice == nil && model.logClicks {
                        Toggle("Name the buttons I click", isOn: Binding(
                            get: { model.nameClicks },
                            set: { _ in model.onToggleNameClicks?() }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        if model.nameClicks && !model.accessibilityGranted {
                            Text("Needs Accessibility: System Settings › Privacy & Security › Accessibility › turn on ReelBrief.")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Turns “clicked at (812, 440)” into “clicked the Save button”. Uses Accessibility.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 16)
                .opacity(model.selectedMobileDevice != nil ? 0.5 : 1.0)
            }
    }

    // MARK: - Main menu-bar window

    private var mainBody: some View {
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

            if model.showMenuBarHint && !model.isRecording {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text("ReelBrief stays in your menu bar above — click the camera icon anytime, or press \(HotKeyManager.defaultShortcutDisplay).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        model.onDismissMenuBarHint?()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(3)
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss tip")
                    .accessibilityLabel("Dismiss tip")
                    .accessibilityHint("Hides this menu bar tip")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.accentColor.opacity(0.22), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            // 2. Modes, as cards that show what you get
            ModePicker(
                selected: model.selectedMode,
                isDisabled: model.isRecording || model.isBusy,
                lockedMessage: model.isRecording
                    ? "Recording in progress. You can change the mode after you stop."
                    : "Finishing your brief. You can change the mode in a moment.",
                compact: true
            ) { mode in
                model.onSelectMode?(mode)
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
                        Text("Missing: \(model.dependencyStatus.missingFeedbackPackages.joined(separator: ", ")) (speech-to-text)")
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

                    Text("Needed to turn your voice into notes on this macOS version. Video Only works without it.")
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

            // Prominent source picker right above Record when more than one screen or phone is available
            if model.hasMultipleCaptureSources {
                captureSourceCard
            }

            // 3. Big Hero CTA Button
            heroButton

            if model.selectedMode != .videoOnly {
                HStack(alignment: .top, spacing: 6) {
                    GlyphView(glyph: .flag, size: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        (Text("To flag a problem, press ") + Text(HotKeyManager.flagShortcutDisplay).bold()
                            + Text(" while recording."))
                            .font(.caption)
                            .foregroundStyle(.primary)
                        Text("Best way: it keeps open menus and dropdowns on screen. Clicking FLAG on the recording bar closes them first. You can also say “flag this”.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 2)
            }

            // 4. Where it's saved + what it hears
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    rowLabel("Save to")
                    Image(systemName: "folder.fill")
                        .font(.caption)
                        .foregroundStyle(Glyph.folder.color)
                    Text(model.activeSaveFolderName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.activeSaveFolderPath)
                    Spacer(minLength: 4)
                    Button("Change…") {
                        model.onChooseSaveFolder?()
                    }
                    .controlSize(.small)
                    .disabled(model.isRecording || model.isBusy)
                }
                Text(model.selectedMode == .videoOnly
                     ? "Videos are saved here until you change it."
                     : "Every brief goes in a “feedback” folder here, until you change it. Pick your project folder so your AI finds it.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    rowLabel("Audio")
                    audioChip(
                        title: "Microphone",
                        icon: model.needsMicPermission
                            ? "exclamationmark.triangle.fill"
                            : (model.captureMic ? "mic.fill" : "mic.slash.fill"),
                        isOn: model.captureMic,
                        isWarning: model.needsMicPermission
                    ) {
                        model.onToggleMic?()
                    }
                    .help(model.needsMicPermission ? "Microphone permission needed — click Open Setup" : "Record your voice (needed for notes)")

                    audioChip(
                        title: "Computer sound",
                        icon: model.selectedMobileDevice == nil && model.captureSystemAudio
                            ? "speaker.wave.2.fill"
                            : "speaker.slash.fill",
                        isOn: model.selectedMobileDevice == nil && model.captureSystemAudio,
                        isWarning: false
                    ) {
                        model.onToggleSystemAudio?()
                    }
                    .disabled(model.selectedMobileDevice != nil)
                    .opacity(model.selectedMobileDevice != nil ? 0.45 : 1.0)
                    .help(model.selectedMobileDevice != nil
                          ? "Not applicable for phone recordings — only your Mac microphone is recorded."
                          : "Record sound your Mac plays (videos, alerts)")
                    Spacer(minLength: 0)
                }
            }

            // 5. Latest brief: one second of ceremony, then the action
            if model.showLatestCard {
                latestCard
            }

            // When only the Mac screen is available and Android helper isn't installed yet,
            // surface the link right here so users don't have to hunt in More settings.
            if !model.hasMultipleCaptureSources && needsAndroidSetupControl {
                VStack(alignment: .trailing, spacing: 6) {
                    androidSetupToggleRow
                    if androidSetupExpanded {
                        androidHelperBox
                    }
                }
            }

            // 6. More settings open in a panel beside this window (it used to grow down off the screen)
            Button {
                model.onToggleSettingsPanel?()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .frame(width: 14)
                    Text(model.hasMultipleCaptureSources ? "More settings" : "More settings & devices")
                        .font(.caption.weight(.semibold))
                    if !model.hasMultipleCaptureSources, let mobile = model.selectedMobileDevice {
                        Text("· \(mobile.name)")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer()
                    Image(systemName: model.settingsPanelOpen ? "chevron.left" : "chevron.right")
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .foregroundStyle(model.settingsPanelOpen ? Color.accentColor : Color.primary)
                .background(RoundedRectangle(cornerRadius: 6).fill(model.settingsPanelOpen ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.settingsPanelOpen ? "Close the settings panel" : "Open settings beside this window")
            .accessibilityLabel(model.hasMultipleCaptureSources ? "More settings" : "More settings and devices")
            .accessibilityValue(model.settingsPanelOpen ? "Open" : "Closed")
            .accessibilityHint(model.settingsPanelOpen ? "Closes the settings panel" : "Opens settings beside this window")

            Divider()

            // 7. Footer: say privacy plainly
            HStack(spacing: 5) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8, weight: .bold))
                Text("RECORDED & PROCESSED ON THIS MAC · NOTHING IS UPLOADED")
                    .font(Theme.label(7.5))
                    .tracking(0.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(.secondary)

            // Mac-menu style: a separator, then real rows you can see are clickable
            Divider()
                .padding(.horizontal, -6)

            VStack(spacing: 2) {
                MenuRowButton(title: "Setup & Guide…", symbol: "gearshape") {
                    model.onShowOnboarding?()
                }
                MenuRowButton(title: "About ReelBrief", symbol: "info.circle") {
                    model.onShowAbout?()
                }
                MenuRowButton(title: "Quit ReelBrief", symbol: "power", shortcut: "⌘Q") {
                    model.onQuit?()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(.horizontal, -6)
            .padding(.top, -4)
        }
        .padding(14)
        .frame(width: 348)
        // A near-solid background: the see-through glass made grey text hard to read over busy wallpapers
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.96))
    }

    private func rowLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Theme.label(9, weight: .bold))
            .tracking(Theme.labelTracking)
            .foregroundStyle(.secondary)
            .frame(width: 58, alignment: .leading)
    }

    private func drawerTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.bold))
            .foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
    }

    private func settingToggle(_ title: String, detail: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Toggle(title, isOn: Binding(get: { isOn }, set: { _ in action() }))
                .toggleStyle(.checkbox)
                .font(.caption)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 20)
        }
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
            .accessibilityLabel("Status: \(text)")
    }

    private var captureSourceCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("CHOOSE WHAT TO RECORD")
                    .font(Theme.label(8.5))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(model.captureSourceCount) available")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text("·")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Button(model.isRefreshingSources ? "Scanning..." : "Refresh") {
                    model.onRefreshSources?()
                }
                .font(.caption2.weight(.medium))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .disabled(model.isRefreshingSources || model.isRecording || model.isBusy)
            }

            if model.captureSourceCount <= 4 {
                VStack(spacing: 4) {
                    if model.displays.isEmpty {
                        prominentSourceRow(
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
                            prominentSourceRow(
                                title: display.label,
                                icon: "display",
                                isSelected: isSelected
                            ) {
                                model.onSelectDisplay?(display.displayID)
                            }
                        }
                    }

                    if let selected = model.selectedMobileDevice, !model.isSelectedMobileDeviceConnected {
                        prominentSourceRow(
                            title: selected.menuTitle,
                            icon: "iphone.slash",
                            isSelected: true,
                            isDisconnected: true
                        ) {
                            model.onSelectMobileDevice?(selected)
                        }
                    }

                    ForEach(model.mobileDevices, id: \.self) { device in
                        let isSelected = model.selectedMobileDevice?.id == device.id
                            && model.selectedMobileDevice?.kind == device.kind
                        prominentSourceRow(
                            title: device.menuTitle,
                            icon: "iphone",
                            isSelected: isSelected
                        ) {
                            model.onSelectMobileDevice?(device)
                        }
                    }
                }
                .disabled(model.isRecording || model.isBusy)
            } else {
                Menu {
                    if model.displays.isEmpty {
                        Button {
                            model.onSelectDisplay?(nil)
                        } label: {
                            HStack {
                                Label("Desktop (Main Screen)", systemImage: "display")
                                if model.selectedMobileDevice == nil {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    } else {
                        ForEach(model.displays, id: \.displayID) { display in
                            let isSelected = model.selectedMobileDevice == nil
                                && (model.selectedDisplayID == display.displayID
                                    || (model.selectedDisplayID == nil && display.displayID == model.displays.first?.displayID))
                            Button {
                                model.onSelectDisplay?(display.displayID)
                            } label: {
                                HStack {
                                    Label(display.label, systemImage: "display")
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }

                    if !model.mobileDevices.isEmpty || (model.selectedMobileDevice != nil && !model.isSelectedMobileDeviceConnected) {
                        Divider()
                    }

                    if let selected = model.selectedMobileDevice, !model.isSelectedMobileDeviceConnected {
                        Button {
                            model.onSelectMobileDevice?(selected)
                        } label: {
                            Label("\(selected.menuTitle) · Disconnected", systemImage: "iphone.slash")
                        }
                    }

                    ForEach(model.mobileDevices, id: \.self) { device in
                        let isSelected = model.selectedMobileDevice?.id == device.id
                            && model.selectedMobileDevice?.kind == device.kind
                        Button {
                            model.onSelectMobileDevice?(device)
                        } label: {
                            HStack {
                                Label(device.menuTitle, systemImage: "iphone")
                                if isSelected {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: model.activeCaptureSourceIcon)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(model.selectedMobileDevice != nil && !model.isSelectedMobileDeviceConnected ? Color.orange : Color.accentColor)
                            .frame(width: 18)
                        Text(model.activeCaptureSourceTitle)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        if model.selectedMobileDevice != nil && !model.isSelectedMobileDeviceConnected {
                            Text("Disconnected")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                        } else {
                            Text("Switch")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(
                                model.selectedMobileDevice != nil && !model.isSelectedMobileDeviceConnected
                                    ? Color.orange.opacity(0.45)
                                    : Color.primary.opacity(0.14),
                                lineWidth: 1
                            )
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .disabled(model.isRecording || model.isBusy)
            }

            Text(model.activeCaptureSourceSummary)
                .font(.caption2)
                .foregroundStyle(
                    model.selectedMobileDevice != nil && !model.isSelectedMobileDeviceConnected
                        ? Color.orange
                        : Color.secondary
                )
                .fixedSize(horizontal: false, vertical: true)

            if needsAndroidSetupControl {
                androidSetupToggleRow
                if androidSetupExpanded {
                    androidHelperBox
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.09), lineWidth: 1))
    }

    private var androidSetupToggleRow: some View {
        HStack {
            Spacer(minLength: 0)
            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    showAndroidSetup.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text("Need to record an Android phone?")
                    Image(systemName: androidSetupExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(androidSetupExpanded ? "Expanded" : "Collapsed")
        }
        .padding(.top, 2)
    }

    private var androidHelperBox: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("To record an Android phone over USB or Wi-Fi, ReelBrief can download a small free helper (about \(AndroidToolsDownloader.approximateDownloadMB) MB, one time). No Homebrew or Terminal needed.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.isDownloadingAndroidTools {
                ProgressView(value: model.androidToolsDownloadProgress)
                    .progressViewStyle(.linear)
                Text("Downloading Android helper… \(Int((model.androidToolsDownloadProgress * 100).rounded()))%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Button("Download Android Helper (\(AndroidToolsDownloader.approximateDownloadMB) MB)") {
                        model.onDownloadAndroidTools?()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    if showAndroidSetup {
                        Button("Hide") {
                            withAnimation(.easeOut(duration: 0.15)) {
                                showAndroidSetup = false
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            if let err = model.androidToolsError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
    }

    private func prominentSourceRow(
        title: String,
        icon: String,
        isSelected: Bool,
        isDisconnected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isDisconnected ? Color.orange : (isSelected ? Color.accentColor : Color.secondary))
                    .frame(width: 16)
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if isDisconnected {
                    Text("Disconnected")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                } else if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                } else {
                    Image(systemName: "circle")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        isDisconnected
                            ? Color.orange.opacity(0.10)
                            : (isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(
                        isDisconnected
                            ? Color.orange.opacity(0.45)
                            : (isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.10)),
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isDisconnected ? "Disconnected" : (isSelected ? "Selected" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var heroButton: some View {
        switch model.status {
        case .ready:
            Button {
                model.onToggleRecording?()
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(Theme.rec.opacity(0.18)).frame(width: 26, height: 26)
                        Circle().fill(Theme.rec).frame(width: 12, height: 12)
                            .shadow(color: Theme.rec.opacity(0.7), radius: 4)
                    }
                    Text(model.selectedMode == .videoOnly ? "RECORD VIDEO" : "RECORD")
                        .font(Theme.display(22))
                        .tracking(0.4)
                    Spacer()
                    Text(HotKeyManager.defaultShortcutDisplay)
                        .font(Theme.label(11, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.1)))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 12)
                .frame(height: 48)
                .frame(maxWidth: .infinity)
                .foregroundStyle(.white)
                .background(graphiteSurface)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(model.selectedMode == .videoOnly ? "Start recording video" : "Start recording")
            .accessibilityHint("Shortcut: Command Shift 9")

        case .recording(let elapsed):
            Button {
                model.onToggleRecording?()
            } label: {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3).fill(Theme.rec).frame(width: 12, height: 12)
                        .frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: -3) {
                        Text("STOP")
                            .font(Theme.label(8.5))
                            .tracking(Theme.labelTracking)
                            .foregroundStyle(.white.opacity(0.55))
                        Text(elapsed)
                            .font(Theme.display(24))
                            .contentTransition(.numericText())
                    }
                    Spacer()
                    Text(HotKeyManager.defaultShortcutDisplay)
                        .font(Theme.label(11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 12)
                .frame(height: 52)
                .frame(maxWidth: .infinity)
                .foregroundStyle(.white)
                .background(graphiteSurface)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.rec.opacity(0.6), lineWidth: 1.5))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Stop recording")
            .accessibilityValue(elapsed)
            .accessibilityHint("Shortcut: Command Shift 9")

        case .processing(let label):
            busyRow(label)

        case .downloading(let pct):
            busyRow("Downloading voice model (\(pct)%)...")
        }
    }

    private var graphiteSurface: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(LinearGradient(colors: [Theme.graphiteRaised, Theme.graphite], startPoint: .top, endPoint: .bottom))
            .overlay(
                RoundedRectangle(cornerRadius: 12).strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
            )
            .shadow(color: .black.opacity(0.18), radius: 4, x: 0, y: 2)
    }

    private func busyRow(_ label: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(label.uppercased())
                .font(Theme.label(10, weight: .bold))
                .tracking(Theme.labelTracking)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.07)))
    }

    @ViewBuilder
    private func latestName(_ name: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            Text(name)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, -4)
    }

    private var latestCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.latestResult {
            case .brief(let stats, let folderName, let finishedAt):
                HStack(spacing: 6) {
                    GlyphView(glyph: .ready, size: 10)
                    Text("LATEST BRIEF")
                        .font(Theme.label(9.5, weight: .bold))
                        .tracking(Theme.labelTracking)
                        .foregroundStyle(Theme.ready)
                    Spacer()
                    Text(finishedAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        .font(Theme.label(8.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                // The project on its own line, readable and never cut short
                latestName(folderName, symbol: "folder.fill")
                if let stats {
                    HStack(alignment: .top, spacing: 18) {
                        BigStat(value: stats.notes, caption: stats.notes == 1 ? "Note" : "Notes")
                        BigStat(value: stats.flagged, caption: "Flagged", color: stats.flagged > 0 ? Theme.flag : .secondary)
                        BigStat(value: stats.images, caption: stats.images == 1 ? "Picture" : "Pictures", color: .secondary)
                        Spacer()
                    }
                }
                HStack(spacing: 8) {
                    Button {
                        model.onCopyPrompt?()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: model.justCopiedPrompt ? "checkmark" : "doc.on.doc.fill")
                                .font(.caption2.weight(.bold))
                            Text(model.justCopiedPrompt ? "Copied — paste it into your AI" : "Copy AI Prompt")
                                .font(.caption.weight(.bold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(model.justCopiedPrompt ? Theme.ready : Color.accentColor))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(PressableStyle())

                    if model.latestSessionExists {
                        smallButton("Review") { model.onReviewLatest?() }
                            .help("Check the notes: fix wording, remove noise, mark bugs vs ideas")
                    }

                    Menu {
                        Button("Show in Finder") { model.onOpenLatestFeedback?() }
                        if model.latestVideoExists {
                            Button("Show Video in Finder") { model.onOpenLatestVideo?() }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More")
                    .accessibilityLabel("More actions for latest brief")
                }

            case .video(let name, let finishedAt):
                HStack(spacing: 6) {
                    Image(systemName: "film.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("LATEST VIDEO")
                        .font(Theme.label(9.5, weight: .bold))
                        .tracking(Theme.labelTracking)
                    Spacer()
                    Text(finishedAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        .font(Theme.label(8.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                latestName(name, symbol: "film")
                HStack(spacing: 8) {
                    smallButton("Show in Finder") { model.onOpenLatestVideo?() }
                    Spacer()
                }

            case nil:
                EmptyView()
            }

            if let error = model.lastError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(PressableStyle())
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
        .accessibilityLabel(title)
        .accessibilityValue(isWarning ? "Permission needed" : (isOn ? "On" : "Off"))
        .accessibilityAddTraits(isOn && !isWarning ? .isSelected : [])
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
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func shortSensitivityTitle(_ preset: DiffSensitivity) -> String {
        switch preset {
        case .low: return "Big changes"
        case .medium: return "+ Menus"
        case .high: return "Very fine"
        }
    }

    private func shortSensitivityHint(_ preset: DiffSensitivity) -> String {
        switch preset {
        case .low: return "No menus"
        case .medium: return "Recommended"
        case .high: return "Every small change"
        }
    }

    private func sensitivityExample(_ preset: DiffSensitivity) -> String {
        switch preset {
        case .low: return "Only big changes, like a new page or window. A menu opening doesn't count."
        case .medium: return "Big changes, plus menus and popups opening."
        case .high: return "Even very small changes, like an icon or a few letters. Most pictures."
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


/// The brief numbers shown in the popover right after processing.
struct LatestBriefStats: Equatable {
    let notes: Int
    let flagged: Int
    let images: Int
    let finishedAt: Date
}

/// Buttons that press in slightly, like a physical key (no effect with Reduce Motion).
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// What the "latest" card shows: the newest brief or video, wherever it was saved.
enum LatestResult: Equatable {
    case brief(stats: LatestBriefStats?, folderName: String, finishedAt: Date)
    case video(name: String, finishedAt: Date)
}


/// A full-width row like a macOS menu item: icon, title, optional shortcut, highlighted under the pointer.
struct MenuRowButton: View {
    let title: String
    let symbol: String
    var shortcut: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.callout)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.callout)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .font(.callout)
                        .foregroundStyle(hovering ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .foregroundStyle(hovering ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .onHover { hovering = $0 }
    }
}


/// One Low / Medium / High choice, drawn as a tiny screen: orange marks what makes a new picture.
struct SensitivityTile: View {
    let preset: DiffSensitivity
    let title: String
    let caption: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                MiniScreen(preset: preset)
                    .frame(height: 50)
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                Text(caption)
                    .font(.system(size: 9.5))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: isSelected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title): \(caption)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A small app window. Low: the whole page is new. Medium: a menu drops down. High: one icon changes.
private struct MiniScreen: View {
    let preset: DiffSensitivity
    private let mark = Color.orange

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor))
                RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.25), lineWidth: 1)
                // title bar
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.primary.opacity(0.25)).frame(width: 3.5, height: 3.5) }
                }
                .offset(x: 4, y: 4)
                Rectangle().fill(Color.primary.opacity(0.15)).frame(width: w, height: 1).offset(y: 11)
                // page lines
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(Color.primary.opacity(0.18))
                        .frame(width: w * (i == 1 ? 0.5 : 0.7), height: 3)
                        .offset(x: 6, y: 17 + CGFloat(i) * 8)
                }
                switch preset {
                case .low:
                    RoundedRectangle(cornerRadius: 2).fill(mark.opacity(0.25))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(mark, lineWidth: 1.5))
                        .frame(width: w - 6, height: h - 17)
                        .offset(x: 3, y: 14)
                case .medium:
                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(0..<3, id: \.self) { _ in Capsule().fill(mark.opacity(0.7)).frame(width: 16, height: 2.5) }
                    }
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 2.5).fill(Color(nsColor: .windowBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(mark, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                    .offset(x: w * 0.42, y: 15)
                case .high:
                    Circle().fill(mark)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().strokeBorder(mark.opacity(0.35), lineWidth: 4).frame(width: 14, height: 14))
                        .offset(x: w - 14, y: 18)
                }
            }
        }
    }
}
