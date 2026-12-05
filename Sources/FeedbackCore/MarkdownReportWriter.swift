import Foundation

public enum MarkdownReportWriter {
    public static func renderFeedbackMarkdown(metadata: SessionMetadata) -> String {
        var lines: [String] = []
        lines.append("# ReelBrief Feedback Session — \(metadata.sessionId)")
        lines.append("")
        lines.append("- **Recorded:** \(metadata.createdAt)")
        if let source = metadata.sourceLabel, !source.isEmpty {
            lines.append("- **Source:** \(source)")
        }
        lines.append("- **Duration:** \(TimestampFormatter.formatMMSS(metadata.durationSec)) (\(String(format: "%.1fs", metadata.durationSec)))")
        lines.append("- **Moments:** \(metadata.momentCount) (\(metadata.visualChangeCount) with visual changes)")
        lines.append("- **Visual Diff Sensitivity:** `\(metadata.sensitivity.rawValue)`")
        lines.append("- **Full Transcript:** [transcript.md](transcript.md) | **Structured Data:** [session.json](session.json)")
        lines.append("")
        lines.append("> **For Coding Agents:** Each moment pairs a spoken quote with the screen at that second. `[Visual Change Detected]` entries show a side-by-side **BEFORE | AFTER** image. Mobile sessions also include synchronized device logs. If this is a Git repo, add `feedback/` to `.gitignore` so screenshots stay out of version control.")
        lines.append("")
        lines.append("---")
        lines.append("")

        if metadata.moments.isEmpty {
            lines.append("_No spoken feedback segments were detected in this recording._")
            lines.append("")
        } else {
            for moment in metadata.moments {
                let startStr = TimestampFormatter.formatMMSS(moment.startSec)
                let endStr = TimestampFormatter.formatMMSS(moment.endSec)
                let badge = moment.hasVisualChange ? "`[Visual Change Detected]`" : "`[Static Screen]`"

                lines.append("## \(moment.index). [\(startStr) – \(endStr)] \(badge)")
                lines.append("")
                lines.append("> \"\(moment.text)\"")
                lines.append("")

                if moment.isSideBySide, let beforeSec = moment.beforeTimestampSec {
                    let beforeStr = TimestampFormatter.formatMMSS(beforeSec)
                    let afterStr = TimestampFormatter.formatMMSS(moment.afterTimestampSec)
                    lines.append("![Before \(beforeStr) vs After \(afterStr)](\(moment.screenshotRelativePath))")
                    lines.append("")
                    lines.append(
                        String(
                            format: "_Side-by-side comparison: BEFORE `%@` → AFTER `%@` (mean diff: %.3f, max region diff: %.3f)_",
                            beforeStr,
                            afterStr,
                            moment.diffScore,
                            moment.maxTileDiff
                        )
                    )
                } else {
                    let afterStr = TimestampFormatter.formatMMSS(moment.afterTimestampSec)
                    lines.append("![Screen at \(afterStr)](\(moment.screenshotRelativePath))")
                    if moment.reusedPreviousScreenshot {
                        lines.append("")
                        lines.append("_Screen unchanged from previous moment; reusing screenshot._")
                    }
                }

                if let logs = moment.logSnippet, !logs.isEmpty {
                    let winStart = TimestampFormatter.formatMMSS(max(0, moment.afterTimestampSec - 8.0))
                    let winEnd = TimestampFormatter.formatMMSS(moment.afterTimestampSec + 2.0)
                    let errCount = logs.filter(\.isError).count
                    let errSummary = errCount == 1 ? "1 error" : "\(errCount) errors"
                    lines.append("")
                    lines.append("<details>")
                    lines.append("<summary>Device Logs (\(winStart) – \(winEnd) · \(errSummary))</summary>")
                    lines.append("")
                    lines.append("```text")
                    for entry in logs {
                        let rel = TimestampFormatter.formatMMSS(max(0, entry.relativeSec))
                        let marker = entry.isError ? "!! " : "   "
                        lines.append("\(marker)[\(rel)] [\(entry.level)] \(entry.tag): \(entry.message)")
                    }
                    lines.append("```")
                    lines.append("</details>")
                }
                lines.append("")
            }
        }

        return lines.joined(separator: "\n")
    }

    public static func renderTranscriptMarkdown(metadata: SessionMetadata) -> String {
        var lines: [String] = []
        lines.append("# ReelBrief Transcript — \(metadata.sessionId)")
        lines.append("")
        lines.append("- **Recorded:** \(metadata.createdAt)")
        lines.append("- **Duration:** \(TimestampFormatter.formatMMSS(metadata.durationSec))")
        lines.append("")

        if metadata.rawTranscript.isEmpty {
            lines.append("_No speech detected._")
            lines.append("")
        } else {
            for seg in metadata.rawTranscript {
                let startStr = TimestampFormatter.formatMMSS(seg.startSec)
                let endStr = TimestampFormatter.formatMMSS(seg.endSec)
                lines.append("- **[\(startStr) – \(endStr)]** \(seg.text)")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    public static func writeReports(
        metadata: SessionMetadata,
        sessionDirectory: URL,
        feedbackRootDirectory: URL
    ) throws -> (feedbackMD: URL, transcriptMD: URL, sessionJSON: URL, latestSymlink: URL) {
        let feedbackMD = sessionDirectory.appendingPathComponent("FEEDBACK.md")
        let transcriptMD = sessionDirectory.appendingPathComponent("transcript.md")
        let sessionJSON = sessionDirectory.appendingPathComponent("session.json")

        try renderFeedbackMarkdown(metadata: metadata).write(to: feedbackMD, atomically: true, encoding: .utf8)
        try renderTranscriptMarkdown(metadata: metadata).write(to: transcriptMD, atomically: true, encoding: .utf8)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(metadata)
        try jsonData.write(to: sessionJSON, options: .atomic)

        let latestSymlink = try updateLatestSymlinkAtomically(
            feedbackRootDirectory: feedbackRootDirectory,
            targetSessionName: sessionDirectory.lastPathComponent
        )

        return (feedbackMD, transcriptMD, sessionJSON, latestSymlink)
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

        // POSIX rename atomically replaces an existing symlink without a missing-symlink window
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
}
