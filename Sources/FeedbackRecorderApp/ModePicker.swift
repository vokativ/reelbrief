import FeedbackCore
import SwiftUI

/// The three recording modes, shown as cards that SHOW what you get (notes, pictures, video)
/// instead of describing it in small text. Used in the menu and in Setup.
struct ModePicker: View {
    let selected: RecordingMode
    var isDisabled: Bool = false
    var compact: Bool = false
    let onSelect: (RecordingMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(RecordingMode.allCases, id: \.self) { mode in
                    card(mode)
                }
            }
            Text(Self.explanation(selected))
                .font(compact ? .caption : .callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 2)
        }
    }

    private func card(_ mode: RecordingMode) -> some View {
        let isSelected = mode == selected
        return Button {
            onSelect(mode)
        } label: {
            VStack(spacing: compact ? 5 : 7) {
                Text(Self.title(mode))
                    .font((compact ? Font.caption : .callout).weight(.bold))
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                HStack(spacing: compact ? 6 : 9) {
                    output("doc.text.fill", on: mode.makesBrief, help: "Notes")
                    output("photo.fill", on: mode.makesBrief, help: "Pictures")
                    output("film.fill", on: mode.keepsVideo, help: "Video")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 8 : 12)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isSelected ? 2 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(isDisabled)
        .accessibilityLabel("\(Self.title(mode)): \(Self.explanation(mode))")
    }

    private func output(_ symbol: String, on: Bool, help: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: compact ? 12 : 15, weight: .semibold))
            .foregroundStyle(on ? Color.primary : Color.primary.opacity(0.18))
            .help(on ? help : "No \(help.lowercased())")
    }

    static func title(_ mode: RecordingMode) -> String {
        switch mode {
        case .feedbackOnly: "Brief"
        case .feedbackAndVideo: "Brief + Video"
        case .videoOnly: "Video"
        }
    }

    static func explanation(_ mode: RecordingMode) -> String {
        switch mode {
        case .feedbackOnly:
            "You get notes of what you said, with pictures, and one prompt to paste into your AI. The video is deleted."
        case .feedbackAndVideo:
            "The same notes, pictures and AI prompt, and the video is kept as an .mp4 file."
        case .videoOnly:
            "Just a video file (.mp4). No notes and no AI prompt."
        }
    }
}

extension RecordingMode {
    var makesBrief: Bool { self != .videoOnly }
    var keepsVideo: Bool { self != .feedbackOnly }
}
