import AppKit
import CoreGraphics
import Foundation
import Observation
import SwiftUI

struct ProcessingProgress: Equatable, Sendable {
    let step: Int
    let totalSteps: Int
    let phaseTitle: String
    let detail: String
}

@MainActor
@Observable
final class RecordingHUDModel {
    var elapsedText: String = "00:00"
    var sourceLabel: String = ""
    var flagCount: Int = 0
    var flagPulse: Bool = false
    /// Lights the key caps when a flag came from the keyboard (shows people the shortcut works).
    var keysPulse: Bool = false
    var showsFlag: Bool = true
    var processing: ProcessingProgress? = nil
    var onStop: (() -> Void)?
    /// Called on mouse-DOWN with the press time (minus a beat), so the flag shows the screen before the
    /// click closes any open menu.
    var onFlag: ((Date) -> Void)?
}

/// Fires once when the button goes down, not when it's released.
private struct PressDownStyle: ButtonStyle {
    let onPressDown: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { onPressDown() }
            }
    }
}

struct RecordingHUDView: View {
    @Bindable var model: RecordingHUDModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dotOn = true

    private var scopeLabel: String {
        let label = model.sourceLabel.isEmpty ? "Desktop" : model.sourceLabel
        return "REC · \(label.uppercased())"
    }

    var body: some View {
        Group {
            if let progress = model.processing {
                processingPill(progress)
            } else {
                recordingPill
            }
        }
        .background(
            pillShape
                .fill(LinearGradient(
                    colors: [Theme.graphiteRaised, Theme.graphite],
                    startPoint: .top, endPoint: .bottom
                ))
        )
        .overlay(
            // A thin highlight on the top edge makes it read as a physical object
            pillShape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.35), radius: 14, x: 0, y: 6)
        .environment(\.colorScheme, .dark)
        .fixedSize()
        .padding(14)
        .task(id: reduceMotion) {
            guard !reduceMotion else { dotOn = true; return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(900))
                dotOn.toggle()
            }
        }
    }

    private func processingPill(_ progress: ProcessingProgress) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(progress.totalSteps > 1 ? "STEP \(progress.step) OF \(progress.totalSteps)" : "WORKING")
                        .font(Theme.label(8.5))
                        .tracking(Theme.labelTracking)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .fixedSize()

                    Spacer(minLength: 10)

                    if progress.totalSteps > 1 {
                        HStack(spacing: 4) {
                            ForEach(1...progress.totalSteps, id: \.self) { idx in
                                Capsule()
                                    .fill(segmentColor(for: idx, current: progress.step))
                                    .frame(width: 18, height: 4)
                                    .opacity(idx == progress.step && !reduceMotion ? (dotOn ? 1.0 : 0.6) : 1.0)
                                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.7), value: dotOn)
                            }
                        }
                    }
                }

                Text(progress.phaseTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()

                Text(progress.detail)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(minWidth: 210, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(minWidth: 260, minHeight: 62, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progress.totalSteps > 1
            ? "Step \(progress.step) of \(progress.totalSteps): \(progress.phaseTitle). \(progress.detail)"
            : "\(progress.phaseTitle). \(progress.detail)")
    }

    private func segmentColor(for index: Int, current: Int) -> Color {
        if index < current {
            return .white
        } else if index == current {
            return Theme.flag
        } else {
            return .white.opacity(0.18)
        }
    }

    private var recordingPill: some View {
        HStack(spacing: 14) {
            // Live dot + big condensed timer: the one thing that matters while recording
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(Theme.rec)
                    .frame(width: 10, height: 10)
                    .shadow(color: Theme.rec.opacity(0.8), radius: dotOn ? 5 : 1)
                    .opacity(dotOn ? 1 : 0.45)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: dotOn)

                VStack(alignment: .leading, spacing: -3) {
                    Text(scopeLabel)
                        .font(Theme.label(8.5))
                        .tracking(Theme.labelTracking)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .fixedSize()
                    Text(model.elapsedText)
                        .font(Theme.display(28))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recording \(scopeLabel), \(model.elapsedText)")

            if model.showsFlag {
                // One unit: the key row and the button share exactly one width (the widest of the two),
                // so their edges line up and both are centred on the same axis.
                VStack(spacing: 7) {
                    shortcutHint
                        .frame(maxWidth: .infinity)
                    flagButton
                }
                .fixedSize()
            }

            stopButton
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
    }

    private var pillShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: model.showsFlag ? 24 : 26, style: .continuous)
    }

    /// "PRESS ⌘ ⇧ 8" as real-looking keys, right above FLAG: the keyboard is the better way to flag
    /// (a click closes open menus and dropdowns first; the keys don't).
    private var shortcutHint: some View {
        HStack(spacing: 4) {
            Text("PRESS")
                .font(Theme.label(8.5, weight: .bold))
                .tracking(Theme.labelTracking)
                .foregroundStyle(.white.opacity(0.6))
                .padding(.trailing, 2)
            ForEach(Array(HotKeyManager.flagShortcutDisplay.map(String.init).enumerated()), id: \.offset) { _, key in
                keyCap(key)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Press Command Shift 8 to flag")
    }

    private func keyCap(_ key: String) -> some View {
        let lit = model.keysPulse
        return Text(key)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(lit ? Theme.graphite : .white)
            .frame(minWidth: 25, minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(lit ? Theme.flag : Color.white.opacity(0.13))
            )
            .overlay(
                // Darker bottom edge: reads as a key you press
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(lit ? Theme.flag : Color.white.opacity(0.28), lineWidth: 1)
            )
            .offset(y: lit && !reduceMotion ? 1.5 : 0)
            .shadow(color: .black.opacity(0.5), radius: 0, x: 0, y: lit ? 0.5 : 2)
            .animation(.easeOut(duration: 0.12), value: lit)
    }

    private var flagButton: some View {
        Button {
            // Handled on press-down by PressDownStyle
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "flag.fill")
                    .font(.system(size: 11, weight: .heavy))
                Text("FLAG")
                    .font(Theme.label(10.5, weight: .bold))
                    .tracking(Theme.labelTracking)
            }
            .frame(maxWidth: .infinity)          // fills the shared width; content stays centred
            .frame(height: 30)
            .foregroundStyle(model.flagPulse ? Theme.graphite : Theme.flag)
            .background(
                Capsule().fill(model.flagPulse ? Theme.flag : Theme.flag.opacity(0.16))
            )
            .overlay(Capsule().strokeBorder(Theme.flag.opacity(0.55), lineWidth: 1))
            // The count is a badge, so the button never changes size (no jumping, no misalignment)
            .overlay(alignment: .topTrailing) {
                if model.flagCount > 0 {
                    Text("\(model.flagCount)")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.graphite)
                        .contentTransition(.numericText())
                        .padding(.horizontal, 5)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Capsule().fill(Theme.flag))
                        .overlay(Capsule().strokeBorder(Theme.graphite, lineWidth: 2))
                        .offset(x: 6, y: -7)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .contentShape(Capsule())
            .scaleEffect(model.flagPulse && !reduceMotion ? 1.05 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.5), value: model.flagPulse)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: model.flagCount)
        }
        .buttonStyle(PressDownStyle {
            model.onFlag?(Date(timeIntervalSinceNow: -0.15))
        })
        .accessibilityLabel("Flag this moment")
        .accessibilityValue(model.flagCount > 0 ? "\(model.flagCount) flagged" : "None flagged yet")
        .accessibilityHint("Press Command Shift 8 to flag without closing open menus")
        .help("Flag this moment. Tip: \(HotKeyManager.flagShortcutDisplay) works better: clicking here closes any open menu or dropdown first.")
    }

    private var stopButton: some View {
            Button {
                model.onStop?()
            } label: {
                ZStack {
                    Circle()
                        .fill(Theme.graphiteRaised)
                        .overlay(Circle().stroke(.white.opacity(0.14), lineWidth: 1))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Theme.rec)
                        .frame(width: 11, height: 11)
                }
                .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop recording")
            .accessibilityHint("Shortcut: Command Shift 9")
            .help("Stop recording (\(HotKeyManager.defaultShortcutDisplay))")
    }
}

/// Sleek floating recording pill at the bottom-center of the active screen.
/// Its windowID is passed to ScreenRecorder so SCContentFilter excludes it from recordings!
@MainActor
final class RecordingHUDController {
    private let model = RecordingHUDModel()
    private var panel: NSPanel?
    private var hostingController: NSHostingController<RecordingHUDView>?
    private var activeDisplayID: CGDirectDisplayID?

    var windowID: CGWindowID? {
        guard let num = panel?.windowNumber, num > 0 else { return nil }
        return CGWindowID(num)
    }

    @discardableResult
    func show(
        onDisplayID displayID: CGDirectDisplayID?,
        sourceLabel: String,
        showsFlag: Bool = true,
        onFlag: @escaping (Date) -> Void = { _ in },
        onStop: @escaping () -> Void
    ) -> CGWindowID? {
        activeDisplayID = displayID
        model.elapsedText = "00:00"
        model.sourceLabel = sourceLabel
        model.flagCount = 0
        model.flagPulse = false
        model.showsFlag = showsFlag
        model.processing = nil
        model.onFlag = onFlag
        model.onStop = onStop

        ensurePanel()
        resizeAndCenterPanel()
        panel?.orderFrontRegardless()
        return windowID
    }

    func showProcessing(_ progress: ProcessingProgress) {
        model.processing = progress
        model.onStop = nil
        model.onFlag = nil
        ensurePanel()
        resizeAndCenterPanel()
        panel?.orderFrontRegardless()
    }

    func updateProcessing(_ progress: ProcessingProgress) {
        guard model.processing != nil else { return }
        let previous = model.processing
        model.processing = progress
        let sizeChanged = previous?.phaseTitle.count != progress.phaseTitle.count
            || previous?.detail.count != progress.detail.count
            || previous?.totalSteps != progress.totalSteps
        if sizeChanged {
            resizeAndCenterPanel()
        }
    }

    /// Design-check helper: sets processing state without needing to open a floating window.
    func snapshotProcessingPNG(_ progress: ProcessingProgress) -> Data? {
        model.processing = progress
        return snapshotPNG()
    }

    private func ensurePanel() {
        if panel == nil {
            let hosting = NSHostingController(rootView: RecordingHUDView(model: model))
            self.hostingController = hosting

            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 220, height: 64),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.contentViewController = hosting
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = false
            newPanel.level = .floating
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            newPanel.isMovableByWindowBackground = true
            newPanel.hidesOnDeactivate = false
            // Kept out of the recording by SCContentFilter(excludingWindows:) using windowID. Don't set
            // sharingType = .none: ScreenCaptureKit can still capture such windows but leaves them out of
            // its window list, which would break that exclusion.
            self.panel = newPanel
        }
    }

    func update(elapsedSeconds: Int) {
        let total = max(0, elapsedSeconds)
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        let formatted = hours > 0
            ? String(format: "%d:%02d:%02d", hours, mins, secs)
            : String(format: "%02d:%02d", mins, secs)

        let widthChanged = formatted.count != model.elapsedText.count
        model.elapsedText = formatted
        if widthChanged {
            resizeAndCenterPanel()
        }
    }

    /// Shows the new flag count with a short pulse so the reviewer knows the flag registered.
    func didFlag(count: Int, viaKeys: Bool = false) {
        let widthChanged = (count == 1) || String(count).count != String(model.flagCount).count
        model.flagCount = count
        model.flagPulse = true
        if viaKeys { model.keysPulse = true }
        if widthChanged {
            resizeAndCenterPanel()
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            self?.model.flagPulse = false
            self?.model.keysPulse = false
        }
    }

    /// The pill as a PNG, drawn straight from its view (design checks; works with the screen locked).
    func snapshotPNG() -> Data? {
        let renderer = ImageRenderer(content: RecordingHUDView(model: model))
        renderer.scale = 2   // Retina, like a MacBook screen
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    func hide() {
        panel?.orderOut(nil)
        model.processing = nil
        model.onStop = nil
        model.onFlag = nil
    }

    private func resizeAndCenterPanel() {
        guard let panel, let hosting = hostingController else { return }
        hosting.view.layoutSubtreeIfNeeded()
        let measured = hosting.sizeThatFits(in: NSSize(width: 700, height: 200))
        let targetSize = NSSize(
            width: max(220, ceil(measured.width) + 4),
            height: max(80, ceil(measured.height))
        )
        panel.setContentSize(targetSize)

        let screen = Self.resolveScreen(for: activeDisplayID) ?? NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            let x = visible.midX - targetSize.width / 2.0
            let y = visible.minY + 16.0
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
    }

    private static func resolveScreen(for displayID: CGDirectDisplayID?) -> NSScreen? {
        guard let displayID else { return nil }
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == displayID {
                return screen
            }
        }
        return nil
    }
}
