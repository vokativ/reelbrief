import Foundation

/// Writes what was said as an `.srt` subtitle file: the most widely supported format
/// (YouTube, VLC, IINA, Premiere, DaVinci, most AI tools). Same name as the video, next to it,
/// so players pick it up on their own.
public enum SubtitleWriter {
    /// Cue rules (common broadcast guidance): ≤ 2 lines of ≤ 42 characters, ≤ 6 s on screen,
    /// a new cue after a sentence ends or a pause longer than 0.8 s.
    public static func srt(words: [TranscriptWord]) -> String {
        var cues: [(start: Double, end: Double, text: String)] = []
        var current: [TranscriptWord] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.text).joined(separator: " ")
                .replacingOccurrences(of: " ,", with: ",")
                .replacingOccurrences(of: " .", with: ".")
                .trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { cues.append((first.startSec, max(last.endSec, first.startSec + 0.5), text)) }
            current.removeAll()
        }

        for word in words {
            let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let last = current.last, let first = current.first {
                let length = (current.map(\.text).joined(separator: " ") + " " + trimmed).count
                let pause = word.startSec - last.endSec
                let endsSentence = last.text.hasSuffix(".") || last.text.hasSuffix("?") || last.text.hasSuffix("!")
                if pause > 0.8 || endsSentence || length > 74 || word.endSec - first.startSec > 6 {
                    flush()
                }
            }
            current.append(TranscriptWord(startSec: word.startSec, endSec: word.endSec, text: trimmed))
        }
        flush()

        var out = ""
        for (i, cue) in cues.enumerated() {
            // at least 100 ms on screen, but never overlap the next cue
            var end = max(cue.end, cue.start + 0.1)
            if i + 1 < cues.count, cues[i + 1].start > cue.start { end = min(end, cues[i + 1].start) }
            out += "\(i + 1)\n\(timestamp(cue.start)) --> \(timestamp(end))\n\(wrap(cue.text))\n\n"
        }
        return out
    }

    /// Writes `<video name>.srt` next to the video. Returns nil when nothing was said.
    @discardableResult
    public static func write(words: [TranscriptWord], nextTo videoURL: URL) throws -> URL? {
        let text = srt(words: words)
        guard !text.isEmpty else { return nil }
        let url = videoURL.deletingPathExtension().appendingPathExtension("srt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func timestamp(_ seconds: Double) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    /// Splits a long cue into two balanced lines.
    static func wrap(_ text: String) -> String {
        guard text.count > 42 else { return text }
        let words = text.split(separator: " ")
        // one long word can't be split: leave it on one line
        guard words.count > 1 else { return text }
        var best = (index: 1, diff: Int.max)
        for i in 1..<words.count {
            let a = words[..<i].joined(separator: " ").count, b = words[i...].joined(separator: " ").count
            if abs(a - b) < best.diff { best = (i, abs(a - b)) }
        }
        return words[..<best.index].joined(separator: " ") + "\n" + words[best.index...].joined(separator: " ")
    }
}
