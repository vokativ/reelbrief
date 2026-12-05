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
        HStack(spacing: 10) {
            Circle()
                .fill(Color.red)
                .frame(width: 9, height: 9)

            Text(model.elapsedText)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(.primary)

            if !model.sourceLabel.isEmpty && model.sourceLabel != "Desktop" {
                Text(model.sourceLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button {
                model.onStop?()
            } label: {
                Text("Stop")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.red)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 10, x: 0, y: 4)
        .padding(8)
    }
}

/// Sleek floating recording pill at the bottom-center of the active screen.
/// Its windowNumber is passed to ScreenRecorder so SCContentFilter excludes it from recordings!
@MainActor
final class RecordingHUDController {
    private let model = RecordingHUDModel()
    private var panel: NSPanel?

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
        model.elapsedText = "00:00"
        model.sourceLabel = sourceLabel
        model.onStop = onStop

        if panel == nil {
            let hosting = NSHostingController(rootView: RecordingHUDView(model: model))
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 220, height: 52),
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

        guard let panel else { return nil }
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        let fittingSize = panel.contentViewController?.view.fittingSize ?? NSSize(width: 190, height: 52)
        panel.setContentSize(fittingSize)

        let screen = Self.resolveScreen(for: displayID) ?? NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            let x = visible.midX - fittingSize.width / 2.0
            let y = visible.minY + 28.0
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        panel.orderFrontRegardless()
        return windowID
    }

    func update(elapsedSeconds: Int) {
        let mins = max(0, elapsedSeconds) / 60
        let secs = max(0, elapsedSeconds) % 60
        model.elapsedText = String(format: "%02d:%02d", mins, secs)
    }

    func hide() {
        panel?.orderOut(nil)
        model.onStop = nil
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
