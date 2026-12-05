import AppKit
import CoreGraphics
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class RecordingHUDModel {
    var elapsedText: String = "00:00"
    var sourceLabel: String = ""
    var onStop: (() -> Void)?
}

private struct RecordingHUDView: View {
    @Bindable var model: RecordingHUDModel

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.red)
                .frame(width: 9, height: 9)

            Text(model.elapsedText)
                .font(.system(.callout, design: .monospaced).monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: true, vertical: false)

            if !model.sourceLabel.isEmpty && model.sourceLabel != "Desktop" {
                Text(model.sourceLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Button {
                model.onStop?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text("Stop")
                        .font(.caption.weight(.semibold))
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Color.red)
                .foregroundStyle(.white)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 42)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 10, x: 0, y: 4)
        .fixedSize()
        .padding(10)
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
        onStop: @escaping () -> Void
    ) -> CGWindowID? {
        activeDisplayID = displayID
        model.elapsedText = "00:00"
        model.sourceLabel = sourceLabel
        model.onStop = onStop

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
            self.panel = newPanel
        }

        resizeAndCenterPanel()
        panel?.orderFrontRegardless()
        return windowID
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

    func hide() {
        panel?.orderOut(nil)
        model.onStop = nil
    }

    private func resizeAndCenterPanel() {
        guard let panel, let hosting = hostingController else { return }
        hosting.view.layoutSubtreeIfNeeded()
        let measured = hosting.sizeThatFits(in: NSSize(width: 600, height: 80))
        let targetSize = NSSize(
            width: max(205, ceil(measured.width)),
            height: max(56, ceil(measured.height))
        )
        panel.setContentSize(targetSize)

        let screen = Self.resolveScreen(for: activeDisplayID) ?? NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            let x = visible.midX - targetSize.width / 2.0
            let y = visible.minY + 24.0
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
