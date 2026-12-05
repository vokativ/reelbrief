import AppKit
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class RecordingPromptViewModel {
    var selectedMode: RecordingMode
    var dontAskAgain: Bool = false

    private let onConfirm: (RecordingMode, Bool) -> Void
    private let onCancel: () -> Void

    init(
        initialMode: RecordingMode,
        onConfirm: @escaping (RecordingMode, Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.selectedMode = initialMode
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    func confirm() {
        onConfirm(selectedMode, dontAskAgain)
    }

    func cancel() {
        onCancel()
    }
}

private struct RecordingPromptView: View {
    @Bindable var viewModel: RecordingPromptViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start Recording")
                        .font(.title3.bold())
                    Text("Pick what you'd like to save when you finish recording.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 8) {
                ForEach(RecordingMode.allCases, id: \.self) { mode in
                    modeCard(mode)
                }
            }

            Toggle("Don't ask next time (use the menu bar choice)", isOn: $viewModel.dontAskAgain)
                .toggleStyle(.checkbox)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") {
                    viewModel.cancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("Start Recording") {
                    viewModel.confirm()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func modeCard(_ mode: RecordingMode) -> some View {
        let isSelected = viewModel.selectedMode == mode
        return Button {
            viewModel.selectedMode = mode
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                Image(systemName: mode.symbolName)
                    .font(.title3)
                    .frame(width: 24)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(mode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }
}

@MainActor
final class RecordingPromptWindowController {
    private var window: NSWindow?

    func show(
        initialMode: RecordingMode,
        onConfirm: @escaping (RecordingMode, Bool) -> Void
    ) {
        if let existing = window {
            existing.close()
            window = nil
        }

        var closePrompt: (() -> Void)?
        let viewModel = RecordingPromptViewModel(
            initialMode: initialMode,
            onConfirm: { mode, dontAskAgain in
                closePrompt?()
                onConfirm(mode, dontAskAgain)
            },
            onCancel: {
                closePrompt?()
            }
        )

        let hostingController = NSHostingController(rootView: RecordingPromptView(viewModel: viewModel))
        let newWindow = NSWindow(contentViewController: hostingController)
        newWindow.title = "FeedbackRecorder"
        newWindow.styleMask = [.titled, .closable]
        newWindow.isReleasedWhenClosed = false
        newWindow.level = .floating
        newWindow.center()

        closePrompt = { [weak self] in
            self?.window?.close()
            self?.window = nil
        }

        self.window = newWindow
        NSApp.activate(ignoringOtherApps: true)
        newWindow.makeKeyAndOrderFront(nil)
    }
}
