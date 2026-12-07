import Foundation

/// whisper.cpp fallback (used on macOS < 26, for languages Apple's speech engine does not support,
/// and by the cross-platform CLI). Produces word-level timings.
public struct WhisperRunner: Sendable {
    private struct WhisperJSONOutput: Decodable {
        struct Segment: Decodable {
            struct Offsets: Decodable {
                let from: Int
                let to: Int
            }
            let offsets: Offsets
            let text: String
        }
        let transcription: [Segment]
    }

    /// Runs `whisper-cli` with one word per segment (`-ml 1 -sow`) so every word gets its own timestamp.
    public static func transcribeWords(
        wavURL: URL,
        modelURL: URL,
        whisperPath: String,
        workingDir: URL,
        languageCode: String? = nil,
        prompt: String? = nil
    ) async throws -> [TranscriptWord] {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw FeedbackError.missingModel(modelURL)
        }

        let outPrefix = workingDir.appendingPathComponent("whisper_out")
        var arguments = [
            "-m", modelURL.path,
            "-f", wavURL.path,
            "-oj",
            "-ml", "1",
            "-sow",
            "-of", outPrefix.path
        ]
        let isEnglishOnlyModel = modelURL.lastPathComponent.contains(".en.")
        if isEnglishOnlyModel {
            arguments += ["-l", "en"]
        } else if let languageCode, !languageCode.isEmpty {
            arguments += ["-l", languageCode]
        } else {
            arguments += ["-l", "auto"]
        }
        if let prompt, !prompt.isEmpty {
            arguments += ["--prompt", prompt]
        }

        let result = try await ProcessRunner.run(executablePath: whisperPath, arguments: arguments)
        guard result.exitCode == 0 else {
            throw FeedbackError.processFailed(
                command: "whisper-cli",
                exitCode: result.exitCode,
                stderr: result.stderr
            )
        }

        let jsonURL = URL(fileURLWithPath: outPrefix.path + ".json")
        guard FileManager.default.fileExists(atPath: jsonURL.path) else {
            throw FeedbackError.invalidWhisperOutput("Expected JSON file not found at \(jsonURL.path)")
        }
        let data = try Data(contentsOf: jsonURL)
        let segments = try parseWhisperJSON(data)
        return words(fromWordSegments: segments)
    }

    public static func parseWhisperJSON(_ data: Data) throws -> [TranscriptSegment] {
        let decoded: WhisperJSONOutput
        do {
            decoded = try JSONDecoder().decode(WhisperJSONOutput.self, from: data)
        } catch {
            throw FeedbackError.invalidWhisperOutput(error.localizedDescription)
        }

        let ignoredTokens: Set<String> = [
            "[BLANK_AUDIO]",
            "(BLANK_AUDIO)",
            "[SILENCE]",
            "(SILENCE)",
            "[MUSIC]",
            "(MUSIC)",
            "[INAUDIBLE]",
            "(INAUDIBLE)"
        ]

        return decoded.transcription.compactMap { seg -> TranscriptSegment? in
            let cleaned = seg.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            guard !cleaned.isEmpty else { return nil }
            if ignoredTokens.contains(cleaned.uppercased()) {
                return nil
            }
            let startSec = max(0, Double(seg.offsets.from) / 1000.0)
            let endSec = max(startSec, Double(seg.offsets.to) / 1000.0)
            return TranscriptSegment(startSec: startSec, endSec: endSec, text: cleaned)
        }
    }

    /// Converts one-word-per-segment output into words. Punctuation-only tokens (e.g. a lone ".") are
    /// attached to the previous word so sentence detection still works.
    public static func words(fromWordSegments segments: [TranscriptSegment]) -> [TranscriptWord] {
        var words: [TranscriptWord] = []
        for seg in segments {
            let pieces = seg.text.split(separator: " ").map(String.init)
            guard !pieces.isEmpty else { continue }
            let span = max(0.01, seg.endSec - seg.startSec) / Double(pieces.count)
            for (i, piece) in pieces.enumerated() {
                let isPunctuationOnly = piece.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
                if isPunctuationOnly, let last = words.last {
                    words[words.count - 1] = TranscriptWord(startSec: last.startSec, endSec: max(last.endSec, seg.endSec), text: last.text + piece)
                    continue
                }
                let start = seg.startSec + Double(i) * span
                words.append(TranscriptWord(startSec: start, endSec: start + span, text: piece))
            }
        }
        return words
    }
}
