import Foundation

/// One spoken sentence.
public struct SpokenSentence: Sendable, Equatable {
    public let startSec: Double
    public let endSec: Double
    public let text: String

    public init(startSec: Double, endSec: Double, text: String) {
        self.startSec = startSec
        self.endSec = endSec
        self.text = text
    }
}

/// Turns timed words into "notes": one thought per note, instead of one note per pause.
public enum NoteSegmenter {

    // MARK: - Tunables

    /// Silence that always starts a new note.
    public static let newNoteGapSec = 2.5
    /// Silence that ends a sentence even without punctuation.
    public static let sentenceGapSec = 1.2
    /// Notes never grow longer than this.
    public static let maxNoteSec = 45.0
    /// Two flag presses closer than this are treated as an accidental double-tap on one note.
    /// Distinct flags at or beyond this spacing always become separate flagged notes.
    public static let duplicateFlagWindowSec = 0.5

    /// Spoken commands that act like pressing the Flag shortcut. Matched as whole words, longest first.
    /// Deliberately explicit (no bare "bug" or "screenshot") so normal talk does not trigger them.
    public static let voiceFlagPhrases: [[String]] = [
        ["take", "a", "screenshot"],
        ["take", "screenshot"],
        ["flag", "this"],
        ["flag", "that"],
        ["flag", "it"],
        ["flag", "here"],
        ["screenshot", "this"],
        ["screenshot", "that"],
        ["screenshot", "here"],
        ["mark", "this"],
        ["mark", "that"]
    ]

    /// Words that open a new thought ("Also, ...", "Another thing ...").
    static let topicStarters: [[String]] = [
        ["also"],
        ["another"],
        ["next"],
        ["secondly"],
        ["second"],
        ["third"],
        ["thirdly"],
        ["finally"],
        ["additionally"],
        ["besides"],
        ["moving", "on"],
        ["one", "more", "thing"],
        ["the", "other", "thing"],
        ["other", "thing"],
        ["now", "let's"],
        ["let's", "look"],
        ["let", "me", "show"],
        ["on", "the", "other", "hand"],
        // A verdict or a problem usually opens a new point ("I don't like it, the stop button is cut off")
        ["i", "don't", "like"],
        ["i", "do", "not", "like"],
        ["i", "hate"],
        ["i", "love"],
        ["i", "like"],
        ["the", "problem"],
        ["the", "issue"],
        ["the", "bug"],
        ["one", "problem"],
        ["one", "issue"],
        ["what's", "weird"],
        ["what", "is", "weird"],
        ["this", "is", "broken"],
        ["this", "doesn't", "work"],
        ["that's", "a", "bug"],
        ["however"]
    ]

    static let fillerWords: Set<String> = [
        "okay", "ok", "so", "and", "um", "uh", "uhm", "erm", "hmm", "mm", "alright", "all", "right",
        "yeah", "yes", "well", "like", "now", "then", "oh", "ah", "let's", "see"
    ]

    // MARK: - Voice Flags

    /// Finds spoken flag commands. Returns their times and the words with the commands removed.
    public static func extractVoiceFlags(from words: [TranscriptWord]) -> (flagTimes: [Double], words: [TranscriptWord]) {
        let normalized = words.map { normalize($0.text) }
        var kept: [TranscriptWord] = []
        var flags: [Double] = []
        var i = 0
        while i < words.count {
            var matchedLength = 0
            for phrase in voiceFlagPhrases where i + phrase.count <= words.count {
                if Array(normalized[i..<(i + phrase.count)]) == phrase {
                    matchedLength = phrase.count
                    break
                }
            }
            if matchedLength > 0 {
                flags.append(words[i].startSec)
                // Keep sentence boundaries: move trailing punctuation of the removed command to the previous word
                let lastRemoved = words[i + matchedLength - 1].text
                if let terminal = trailingTerminalPunctuation(lastRemoved), let prev = kept.last,
                   trailingTerminalPunctuation(prev.text) == nil {
                    let trimmed = prev.text.trimmingCharacters(in: CharacterSet(charactersIn: ",;:"))
                    kept[kept.count - 1] = TranscriptWord(startSec: prev.startSec, endSec: prev.endSec, text: trimmed + terminal)
                }
                i += matchedLength
            } else {
                kept.append(words[i])
                i += 1
            }
        }
        return (flags, kept)
    }

    // MARK: - Sentences

    public static func sentences(from words: [TranscriptWord]) -> [SpokenSentence] {
        let sorted = words
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.startSec < $1.startSec }
        var result: [SpokenSentence] = []
        var current: [TranscriptWord] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = joinWords(current.map(\.text))
            if !text.isEmpty {
                result.append(SpokenSentence(startSec: first.startSec, endSec: max(first.startSec, last.endSec), text: text))
            }
            current.removeAll()
        }

        for (idx, word) in sorted.enumerated() {
            current.append(word)
            let endsSentence = trailingTerminalPunctuation(word.text) != nil
            let next = idx + 1 < sorted.count ? sorted[idx + 1] : nil
            let longPause = next.map { $0.startSec - word.endSec >= sentenceGapSec } ?? true
            if endsSentence || longPause {
                flush()
            }
        }
        flush()
        return result
    }

    // MARK: - Notes

    /// Groups sentences into notes and attaches flags. Flags with no speech nearby become their own note.
    public static func buildNotes(
        sentences: [SpokenSentence],
        flagTimes: [Double]
    ) -> [FeedbackNote] {
        let flags = flagTimes.sorted()
        var groups: [[SpokenSentence]] = []

        for sentence in sentences {
            guard var current = groups.last, let last = current.last, let first = current.first else {
                groups.append([sentence])
                continue
            }
            let gap = sentence.startSec - last.endSec
            let tooLong = sentence.endSec - first.startSec > maxNoteSec
            let opensTopic = startsNewTopic(sentence.text)
            // A flag right after a sentence closes that thought ("...does nothing. [flag]")
            // (half a second of slack: people press the key as they start the next sentence)
            let flagBetween = flags.contains { $0 >= last.endSec - 0.3 && $0 <= sentence.startSec + 0.5 }
            // Two distinct flags inside continuous speech always split into separate items in review.
            let groupFlag = flags.first { $0 >= first.startSec - 0.25 && $0 <= last.endSec + 0.3 }
            let sentenceHasDistinctFlag = groupFlag.map { firstFlag in
                flags.contains {
                    $0 >= firstFlag + duplicateFlagWindowSec
                        && $0 >= sentence.startSec - 0.25
                        && $0 <= sentence.endSec + 0.25
                }
            } ?? false
            if gap >= newNoteGapSec || tooLong || opensTopic || flagBetween || sentenceHasDistinctFlag {
                groups.append([sentence])
            } else {
                current.append(sentence)
                groups[groups.count - 1] = current
            }
        }

        groups = mergeFillerGroups(groups, flags: flags)

        var notes: [FeedbackNote] = groups.compactMap { group in
            guard let first = group.first, let last = group.last else { return nil }
            return FeedbackNote(
                index: 0,
                startSec: first.startSec,
                endSec: max(first.startSec, last.endSec),
                text: group.map(\.text).joined(separator: " ")
            )
        }

        // Attach every flag to its own note; only accidental double-taps (< duplicateFlagWindowSec) share one.
        for flag in flags {
            if let dupIdx = notes.firstIndex(where: { note in
                note.isFlagged && note.flagTimesSec.contains { abs($0 - flag) < duplicateFlagWindowSec }
            }) {
                notes[dupIdx].flagTimesSec.append(flag)
            } else if let idx = noteIndex(for: flag, in: notes, allowFlagged: false) {
                notes[idx].isFlagged = true
                notes[idx].flagTimesSec.append(flag)
            } else {
                notes.append(FeedbackNote(index: 0, startSec: flag, endSec: flag, text: "", isFlagged: true, flagTimesSec: [flag]))
            }
        }

        notes.sort {
            if $0.startSec != $1.startSec { return $0.startSec < $1.startSec }
            return ($0.flagTimesSec.first ?? $0.startSec) < ($1.flagTimesSec.first ?? $1.startSec)
        }
        for i in notes.indices {
            notes[i].index = i + 1
        }
        return notes
    }

    /// Which note a flag belongs to: the note it falls inside, else the note that just ended (within 4s),
    /// else a note starting within 1.5s after it.
    static func noteIndex(for flag: Double, in notes: [FeedbackNote], allowFlagged: Bool = true) -> Int? {
        func eligible(_ note: FeedbackNote) -> Bool {
            allowFlagged || !note.isFlagged
        }
        if let inside = notes.firstIndex(where: { eligible($0) && flag >= $0.startSec - 0.25 && flag <= $0.endSec + 0.25 }) {
            return inside
        }
        let before = notes.enumerated()
            .filter { eligible($0.element) && $0.element.endSec <= flag && flag - $0.element.endSec <= 4.0 }
            .max { $0.element.endSec < $1.element.endSec }
        if let before {
            return before.offset
        }
        return notes.firstIndex { eligible($0) && $0.startSec > flag && $0.startSec - flag <= 1.5 }
    }

    /// Attaches clicks / app switches that happened since the previous note (max 20s back) as "steps",
    /// and records which app and window were in front.
    public static func attachSteps(to notes: inout [FeedbackNote], events: [SessionEvent], maxSteps: Int = 8) {
        let stepEvents = events
            .filter { $0.kind == .click || $0.kind == .appSwitch }
            .sorted { $0.timeSec < $1.timeSec }
        guard !stepEvents.isEmpty else { return }

        var previousEnd = -Double.infinity
        for i in notes.indices {
            let note = notes[i]
            let windowStart = max(previousEnd, note.startSec - 20.0)
            let windowEnd = max(note.endSec, note.flagTimesSec.max() ?? note.endSec)
            let inWindow = stepEvents.filter { $0.timeSec > windowStart && $0.timeSec <= windowEnd }
            notes[i].steps = Array(inWindow.suffix(maxSteps))

            // Front app/window: the latest event at or before the middle of the note
            let mid = (note.startSec + windowEnd) / 2.0
            if let context = stepEvents.last(where: { $0.timeSec <= mid && $0.appName != nil }) {
                notes[i].appName = context.appName
                notes[i].windowTitle = context.windowTitle
            }
            previousEnd = windowEnd
        }
    }

    // MARK: - Helpers

    static func mergeFillerGroups(_ groups: [[SpokenSentence]], flags: [Double]) -> [[SpokenSentence]] {
        var result: [[SpokenSentence]] = []
        var pending: [SpokenSentence] = []

        for group in groups {
            let merged = pending + group
            pending = []
            let isFiller = meaningfulWordCount(merged.map(\.text).joined(separator: " ")) < 3
            let hasFlag = flags.contains { f in
                guard let first = merged.first, let last = merged.last else { return false }
                return f >= first.startSec - 0.25 && f <= last.endSec + 4.0
            }
            if isFiller && !hasFlag {
                pending = merged // carry into the next group
            } else {
                result.append(merged)
            }
        }
        // Trailing filler ("Okay, that's it.") joins the last note if it is close, otherwise it is dropped
        // unless it still says something.
        if !pending.isEmpty {
            if let lastEnd = result.last?.last?.endSec, let pendingStart = pending.first?.startSec,
               pendingStart - lastEnd < 6.0 {
                result[result.count - 1].append(contentsOf: pending)
            } else if meaningfulWordCount(pending.map(\.text).joined(separator: " ")) > 0 {
                result.append(pending)
            }
        }
        return result
    }

    static func meaningfulWordCount(_ text: String) -> Int {
        text.split(separator: " ")
            .map { normalize(String($0)) }
            .filter { !$0.isEmpty && !fillerWords.contains($0) }
            .count
    }

    static func startsNewTopic(_ sentence: String) -> Bool {
        var words = sentence.split(separator: " ").map { normalize(String($0)) }.filter { !$0.isEmpty }
        // Skip leading fillers: "Okay, and also ..." -> "also ..."
        let leadingFillers: Set<String> = ["okay", "ok", "so", "and", "um", "uh", "alright", "right", "oh", "well"]
        while let first = words.first, leadingFillers.contains(first), words.count > 1 {
            words.removeFirst()
        }
        for starter in topicStarters where words.count >= starter.count {
            if Array(words.prefix(starter.count)) == starter {
                return true
            }
        }
        return false
    }

    static func normalize(_ word: String) -> String {
        let lowered = word.lowercased()
            .replacingOccurrences(of: "’", with: "'")
        let trimmed = lowered.trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "'")))
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
    }

    static func trailingTerminalPunctuation(_ word: String) -> String? {
        let stripped = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]"))
        guard let last = stripped.last else { return nil }
        if ".!?…".contains(last) {
            return String(last)
        }
        return nil
    }

    static func joinWords(_ words: [String]) -> String {
        words
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: " ([,.!?;:])", with: "$1", options: .regularExpression)
    }
}
