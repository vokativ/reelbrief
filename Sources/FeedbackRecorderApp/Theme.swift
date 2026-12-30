import AppKit
import SwiftUI

/// ReelBrief's visual language (see docs/DESIGN_LESSONS.md):
/// - big, heavy, condensed numbers for the one thing that matters on screen
/// - tiny monospaced uppercase labels for everything else ("instrument panel")
/// - monochrome base; colour only where it means something
enum Theme {

    // MARK: Colours with a meaning

    /// Recording / live. The only red in the app.
    static let rec = Color(red: 1.00, green: 0.23, blue: 0.19)
    /// A flagged moment ("look at this").
    static let flag = Color(red: 1.00, green: 0.58, blue: 0.00)
    /// A finished brief.
    static let ready = Color(red: 0.20, green: 0.78, blue: 0.35)
    /// Speech / voice related.
    static let voice = Color(red: 0.25, green: 0.55, blue: 1.00)
    /// Screen changes / screenshots.
    static let screen = Color(red: 0.62, green: 0.42, blue: 1.00)

    /// The recording pill is always a dark, matte object, in light and dark mode alike.
    static let graphite = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let graphiteRaised = Color(red: 0.19, green: 0.19, blue: 0.21)

    // MARK: Type

    /// Big condensed numerals (SF Pro, built into macOS).
    static func display(_ size: CGFloat, weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight).width(.condensed).monospacedDigit()
    }

    /// Small monospaced labels. Pair with `.tracking(Theme.labelTracking)` and uppercase text.
    static func label(_ size: CGFloat = 9.5, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static let labelTracking: CGFloat = 0.9
}

/// `SPEECH ··········· BUILT IN` — a label, a dotted leader, and a value.
struct InstrumentRow: View {
    let label: String
    let value: String
    var valueColor: Color = .primary
    var glyph: Glyph?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let glyph {
                GlyphView(glyph: glyph, size: 10)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1 }
            }
            Text(label.uppercased())
                .font(Theme.label())
                .tracking(Theme.labelTracking)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            DottedLeader()
                .frame(height: 1)
                .foregroundStyle(.tertiary)
            Text(value.uppercased())
                .font(Theme.label(weight: .bold))
                .tracking(Theme.labelTracking)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .layoutPriority(1)
        }
    }
}

private struct DottedLeader: View {
    var body: some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: 0, y: geo.size.height / 2))
                p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2))
            }
            .stroke(style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
        }
    }
}

/// Small coloured geometric glyphs, one per concept (in the spirit of !Camera's control icons).
enum Glyph {
    case rec, flag, voice, screen, ready, steps, folder

    var color: Color {
        switch self {
        case .rec: Theme.rec
        case .flag: Theme.flag
        case .voice: Theme.voice
        case .screen: Theme.screen
        case .ready: Theme.ready
        case .steps: Color(red: 0.20, green: 0.75, blue: 0.80)
        case .folder: Color(red: 0.95, green: 0.75, blue: 0.20)
        }
    }

    var symbol: String {
        switch self {
        case .rec: "circle.fill"
        case .flag: "flag.fill"
        case .voice: "waveform"
        case .screen: "square.on.square.fill"
        case .ready: "checkmark.seal.fill"
        case .steps: "cursorarrow.click"
        case .folder: "folder.fill"
        }
    }
}

struct GlyphView: View {
    let glyph: Glyph
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: glyph.symbol)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(glyph.color)
            .frame(width: size + 4, height: size + 4)
            .accessibilityHidden(true)
    }
}

/// A big condensed number with a tiny monospaced caption: "3 / NOTES".
struct BigStat: View {
    let text: String
    let caption: String
    var color: Color = .primary

    init(value: Int, caption: String, color: Color = .primary) {
        self.init(text: "\(value)", caption: caption, color: color)
    }

    init(text: String, caption: String, color: Color = .primary) {
        self.text = text
        self.caption = caption
        self.color = color
    }

    var body: some View {
        VStack(alignment: .leading, spacing: -2) {
            Text(text)
                .font(Theme.display(34))
                .foregroundStyle(color)
                .contentTransition(.numericText())
            Text(caption.uppercased())
                .font(Theme.label(8.5))
                .tracking(Theme.labelTracking)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(text) \(caption)")
    }
}
