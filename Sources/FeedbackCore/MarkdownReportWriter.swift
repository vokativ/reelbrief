import Foundation

public enum MarkdownReportWriter {
    /// Above this many pictures the brief and the prompt tell the AI to open them note by note.
    public static let manyPicturesThreshold = 30


    // MARK: - FEEDBACK.md

    public static func renderFeedbackMarkdown(metadata: SessionMetadata) -> String {
        let notes = metadata.activeNotes
        var lines: [String] = []

        lines.append("# Feedback brief — \(humanDate(metadata))")
        lines.append("")
        var summary = "Recorded \(TimestampFormatter.formatMMSS(metadata.durationSec))"
        if let source = metadata.sourceLabel, !source.isEmpty {
            summary += " on \(source)"
        }
        summary += " · \(notes.count) note\(notes.count == 1 ? "" : "s")"
        if metadata.flaggedCount > 0 {
            summary += " (\(metadata.flaggedCount) flagged 🚩)"
        }
        summary += " · \(metadata.imageCount) image\(metadata.imageCount == 1 ? "" : "s")"
        lines.append(summary)
        let apps = orderedUnique(notes.compactMap(\.appName))
        if !apps.isEmpty {
            lines.append("")
            lines.append("Apps on screen: \(apps.joined(separator: ", "))")
        }
        if metadata.reviewedAt != nil {
            lines.append("")
            lines.append("_\(reviewSummary(metadata))_")
        }
        lines.append("")

        lines.append("## For the AI assistant — read this first")
        lines.append("")
        lines.append("These are spoken notes from someone walking through an app. Each note has what they said, the clicks just before it, and screenshots of what they saw.")
        lines.append("")
        if metadata.imageCount > MarkdownReportWriter.manyPicturesThreshold {
            lines.append("1. **Look before you code.** Read every note. This brief has \(metadata.imageCount) pictures (files in `screenshots/`): open each note's pictures when you work on that note, not all at once.")
        } else {
            lines.append("1. **Look before you code.** Read every note and open its images (files in `screenshots/`).")
        }
        lines.append("2. **Make an issue list first.** Turn the notes into numbered issues: short title, where in the app, what happened vs. what they expected, steps to reproduce (use **Steps**), and a severity guess (say it is a guess). One problem per issue. Skip narration; list ideas separately from bugs.")
        lines.append("3. **Ask before fixing** when a note is unclear — quote it.")
        lines.append("4. **Then fix one issue at a time**, starting with 🚩 flagged notes (the reviewer explicitly pointed at those).")
        lines.append("")
        lines.append("Reading the images: `-before` / `-after` are the screen right before and after something changed. *(zoomed)* images are cropped to the area that changed, and the `-context` image shows the whole screen with that area outlined in red. A red ring marks where the reviewer clicked. Times are `MM:SS` from the start of the recording.")
        lines.append("")

        guard !notes.isEmpty else {
            lines.append("---")
            lines.append("")
            lines.append("_No spoken feedback or flags were found in this recording. Was the microphone on?_")
            lines.append("")
            return lines.joined(separator: "\n")
        }

        lines.append("## Notes at a glance")
        lines.append("")
        if notes.contains(where: \.isKindSuggested) {
            lines.append("**About the Type column:** a plain type (e.g. `Bug`) was set by the reviewer — trust it. A type marked *(suggested)* is a quick guess by a small on-device model that only read the transcript, not the screenshots — use it as a weak hint; the reviewer's words and the images win.")
            lines.append("")
        }
        lines.append("| # | Time | Type | What they said |")
        lines.append("|---|---|---|---|")
        for note in notes {
            var type = note.kind.map { note.isKindSuggested ? "\($0.displayName) *(suggested)*" : $0.displayName } ?? ""
            if note.isFlagged {
                type = type.isEmpty ? "🚩" : "🚩 \(type)"
            }
            lines.append("| \(note.index) | \(TimestampFormatter.formatMMSS(note.startSec)) | \(type) | \(escapeTable(shorten(noteText(note), max: 110))) |")
        }
        lines.append("")

        for note in notes {
            lines.append("---")
            lines.append("")
            lines.append(contentsOf: renderNote(note))
        }

        lines.append("---")
        lines.append("")
        lines.append("Full transcript: [transcript.md](transcript.md) · Structured data: [session.json](session.json)")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// Says what the review actually changed, so the AI doesn't assume types were set when they weren't.
    static func reviewSummary(_ metadata: SessionMetadata) -> String {
        let removed = metadata.notes.filter(\.isRemoved).count
        let edited = metadata.activeNotes.filter { $0.editedText != nil && $0.editedText != $0.text }.count
        let typed = metadata.activeNotes.filter { $0.kind != nil && !$0.isKindSuggested }.count
        var parts: [String] = []
        if removed > 0 { parts.append("removed \(removed) note\(removed == 1 ? "" : "s")") }
        if edited > 0 { parts.append("fixed the wording of \(edited)") }
        if typed > 0 { parts.append("set the type of \(typed)") }
        return parts.isEmpty
            ? "The reviewer read these notes after recording and left them as they were."
            : "The reviewer checked these notes after recording: " + parts.joined(separator: ", ") + "."
    }

    static func renderNote(_ note: FeedbackNote) -> [String] {
        var lines: [String] = []
        var heading = "## Note \(note.index) · \(TimestampFormatter.formatMMSS(note.startSec))"
        if note.endSec - note.startSec >= 1 {
            heading += "–\(TimestampFormatter.formatMMSS(note.endSec))"
        }
        if note.isFlagged {
            heading += " · 🚩 Flagged"
        }
        if let kind = note.kind {
            heading += note.isKindSuggested
                ? " · \(kind.displayName) (suggested by on-device model)"
                : " · \(kind.displayName)"
        }
        lines.append(heading)
        lines.append("")

        if note.displayText.isEmpty {
            lines.append("_Flagged without a spoken comment — look at the screenshot._")
        } else {
            lines.append("> \(note.displayText)")
            if note.editedText != nil, note.editedText != note.text, !note.text.isEmpty {
                lines.append("")
                lines.append("<sub>Originally transcribed as: “\(note.text)”</sub>")
            }
        }
        lines.append("")

        if let app = note.appName {
            if let title = note.windowTitle, !title.isEmpty, title != app {
                lines.append("**Where:** \(app) — “\(title)”")
            } else {
                lines.append("**Where:** \(app)")
            }
            lines.append("")
        }

        let steps = note.steps.filter { $0.kind != .flag }
        if !steps.isEmpty {
            lines.append("**Steps (recorded clicks):**")
            lines.append("")
            for (i, step) in steps.enumerated() {
                lines.append("\(i + 1). `\(TimestampFormatter.formatMMSS(step.timeSec))` \(step.stepDescription)")
            }
            lines.append("")
        }

        if !note.shots.isEmpty {
            lines.append("**Screen:**")
            lines.append("")
            let letters = Array("abcdefghijklmnopqrstuvwxyz")
            for (i, shot) in note.shots.enumerated() {
                let id = "\(note.index)\(i < letters.count ? String(letters[i]) : "\(i)")"
                lines.append(contentsOf: renderShot(shot, id: id))
            }
        }

        if let logs = note.logSnippet, !logs.isEmpty {
            let anchor = note.shots.first?.timeSec ?? note.startSec
            let winStart = TimestampFormatter.formatMMSS(max(0, anchor - 8.0))
            let winEnd = TimestampFormatter.formatMMSS(anchor + 2.0)
            let errCount = logs.filter(\.isError).count
            let errSummary = errCount == 1 ? "1 error" : "\(errCount) errors"
            lines.append("<details>")
            lines.append("<summary>Device logs (\(winStart) – \(winEnd) · \(errSummary))</summary>")
            lines.append("")
            lines.append("```text")
            for entry in logs {
                let rel = TimestampFormatter.formatMMSS(max(0, entry.relativeSec))
                let marker = entry.isError ? "!! " : "   "
                lines.append("\(marker)[\(rel)] [\(entry.level)] \(entry.tag): \(entry.message)")
            }
            lines.append("```")
            lines.append("</details>")
            lines.append("")
        }
        return lines
    }

    static func renderShot(_ shot: FeedbackShot, id: String) -> [String] {
        var lines: [String] = []
        let at = TimestampFormatter.formatMMSS(shot.timeSec)
        let clickNote: String = {
            guard let click = shot.click else { return "" }
            if let label = click.elementLabel, !label.isEmpty {
                return " Red ring = clicked \(label)."
            }
            return " Red ring = where they clicked."
        }()

        switch shot.kind {
        case .still:
            let what: String
            switch shot.reason {
            case .flag: what = "Screen when they flagged it (\(at))."
            case .click: what = "Screen at \(at), right after a click."
            default:
                what = shot.reusesEarlierImage
                    ? "Screen at \(at) (unchanged — same image as before)."
                    : "Screen while they were talking (\(at))."
            }
            lines.append("- **\(id)** — \(what)\(clickNote)")
            lines.append("")
            lines.append("  ![\(id) screen \(at)](\(shot.imagePath))")
            lines.append("")

        case .change, .transient:
            let before = TimestampFormatter.formatMMSS(shot.beforeTimeSec ?? shot.timeSec)
            let span = before == at ? "at \(at)" : "\(before) → \(at)"
            var what: String
            if shot.kind == .transient {
                what = "Something appeared briefly at \(at), then went away."
            } else if shot.reason == .click {
                what = "Screen changed after a click (\(span))."
            } else if shot.reason == .flag {
                what = "Screen changed just before they flagged it (\(span))."
            } else {
                what = "Screen changed (\(span))."
            }
            if shot.isZoomedCrop {
                what += " Zoomed in on the change."
            }
            lines.append("- **\(id)** — \(what)\(clickNote)")
            lines.append("")
            if let beforePath = shot.beforeImagePath {
                lines.append("  Before: ![\(id) before \(before)](\(beforePath))")
                lines.append("")
            }
            lines.append("  \(shot.kind == .transient ? "Briefly shown" : "After"): ![\(id) after \(at)](\(shot.imagePath))")
            lines.append("")
            if let context = shot.contextImagePath {
                lines.append("  Whole screen: ![\(id) whole screen \(at)](\(context))")
                lines.append("")
            }
        }
        return lines
    }

    // MARK: - transcript.md

    public static func renderTranscriptMarkdown(metadata: SessionMetadata) -> String {
        var lines: [String] = []
        lines.append("# Transcript — \(humanDate(metadata))")
        lines.append("")
        lines.append("Duration \(TimestampFormatter.formatMMSS(metadata.durationSec))")
        if let engine = metadata.transcriptionEngine {
            lines.append("· Transcribed with \(engine)\(metadata.transcriptionLanguage.map { " (\($0))" } ?? "")")
        }
        lines.append("")

        let flags = metadata.events.filter { $0.kind == .flag }
        if metadata.rawTranscript.isEmpty && flags.isEmpty {
            lines.append("_No speech detected._")
            lines.append("")
            return lines.joined(separator: "\n")
        }

        enum Item { case speech(TranscriptSegment), flag(SessionEvent) }
        let items: [(Double, Item)] = metadata.rawTranscript.map { ($0.startSec, Item.speech($0)) }
            + flags.map { ($0.timeSec, Item.flag($0)) }
        for (_, item) in items.sorted(by: { $0.0 < $1.0 }) {
            switch item {
            case .speech(let seg):
                lines.append("- **[\(TimestampFormatter.formatMMSS(seg.startSec))]** \(seg.text)")
            case .flag(let event):
                lines.append("- **[\(TimestampFormatter.formatMMSS(event.timeSec))]** 🚩 _\(event.stepDescription)_")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    // MARK: - Writing

    public static func writeReports(
        metadata: SessionMetadata,
        sessionDirectory: URL,
        feedbackRootDirectory: URL
    ) throws -> (feedbackMD: URL, transcriptMD: URL, sessionJSON: URL, latestSymlink: URL) {
        let paths = try writeSessionFiles(metadata: metadata, sessionDirectory: sessionDirectory)
        try ensureGitIgnore(in: feedbackRootDirectory)
        let latestSymlink = try updateLatestSymlinkAtomically(
            feedbackRootDirectory: feedbackRootDirectory,
            targetSessionName: sessionDirectory.lastPathComponent
        )
        return (paths.feedbackMD, paths.transcriptMD, paths.sessionJSON, latestSymlink)
    }

    @discardableResult
    public static func writeSessionFiles(
        metadata: SessionMetadata,
        sessionDirectory: URL
    ) throws -> (feedbackMD: URL, transcriptMD: URL, sessionJSON: URL) {
        let feedbackMD = sessionDirectory.appendingPathComponent("FEEDBACK.md")
        let transcriptMD = sessionDirectory.appendingPathComponent("transcript.md")
        let sessionJSON = sessionDirectory.appendingPathComponent("session.json")

        try renderFeedbackMarkdown(metadata: metadata).write(to: feedbackMD, atomically: true, encoding: .utf8)
        try renderTranscriptMarkdown(metadata: metadata).write(to: transcriptMD, atomically: true, encoding: .utf8)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(metadata).write(to: sessionJSON, options: .atomic)
        return (feedbackMD, transcriptMD, sessionJSON)
    }

    /// Applies review edits: saves `metadata`, rewrites FEEDBACK.md, and deletes images no remaining note uses.
    public static func saveReviewedSession(_ metadata: SessionMetadata, sessionDirectory: URL) throws {
        var updated = metadata
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        updated.reviewedAt = iso.string(from: Date())
        try writeSessionFiles(metadata: updated, sessionDirectory: sessionDirectory)

        let keep = Set(updated.activeNotes.flatMap { $0.shots.flatMap(\.imagePaths) })
        let all = Set(updated.notes.flatMap { $0.shots.flatMap(\.imagePaths) })
        for path in all.subtracting(keep) {
            try? FileManager.default.removeItem(at: sessionDirectory.appendingPathComponent(path))
        }
    }

    /// Keeps screenshots and transcripts out of git: writes `feedback/.gitignore` containing `*`.
    public static func ensureGitIgnore(in feedbackRootDirectory: URL) throws {
        let url = feedbackRootDirectory.appendingPathComponent(".gitignore")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let contents = "# Created by ReelBrief: keeps feedback recordings, screenshots and transcripts out of git.\n*\n"
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Atomically updates `<projectDir>/feedback/latest` -> `<sessionId>` using a temp symlink + POSIX `rename()`.
    public static func updateLatestSymlinkAtomically(
        feedbackRootDirectory: URL,
        targetSessionName: String
    ) throws -> URL {
        let fm = FileManager.default
        let latestURL = feedbackRootDirectory.appendingPathComponent("latest")
        let tempSymlinkURL = feedbackRootDirectory.appendingPathComponent(".latest.tmp.\(UUID().uuidString)")

        try? fm.removeItem(at: tempSymlinkURL)
        try fm.createSymbolicLink(atPath: tempSymlinkURL.path, withDestinationPath: targetSessionName)

        let rc = rename(tempSymlinkURL.path, latestURL.path)
        if rc != 0 {
            let errCode = errno
            try? fm.removeItem(at: tempSymlinkURL)
            throw FeedbackError.fileSystemError(
                "Failed to atomically update latest symlink (errno \(errCode): \(String(cString: strerror(errCode))))"
            )
        }
        return latestURL
    }

    // MARK: - Helpers

    static func noteText(_ note: FeedbackNote) -> String {
        note.displayText.isEmpty ? "(flagged, no comment)" : note.displayText
    }

    static func shorten(_ text: String, max: Int) -> String {
        guard text.count > max else { return text }
        let cut = text.prefix(max)
        if let space = cut.lastIndex(of: " ") {
            return String(cut[..<space]) + "…"
        }
        return String(cut) + "…"
    }

    static func escapeTable(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    static func orderedUnique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }

    static func humanDate(_ metadata: SessionMetadata) -> String {
        // sessionId is yyyy-MM-dd_HH-mm-ss
        let parts = metadata.sessionId.split(separator: "_")
        guard parts.count == 2 else { return metadata.sessionId }
        return "\(parts[0]) \(parts[1].replacingOccurrences(of: "-", with: ":").prefix(5))"
    }
}
