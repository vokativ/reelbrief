import Foundation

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

    public static func extractAudio(
        from videoURL: URL,
        to wavURL: URL,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg"
    ) async throws {
        let result = try await ProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: [
                "-nostdin",
                "-y",
                "-i", videoURL.path,
                "-vn",
                "-acodec", "pcm_s16le",
                "-ar", "16000",
                "-ac", "1",
                wavURL.path
            ]
        )
        guard result.exitCode == 0 else {
            throw FeedbackError.processFailed(
                command: "ffmpeg (extract audio)",
                exitCode: result.exitCode,
                stderr: result.stderr
            )
        }
    }

    public static func transcribe(
        wavURL: URL,
        modelURL: URL,
        whisperPath: String = "/opt/homebrew/bin/whisper-cli",
        workingDir: URL
    ) async throws -> [TranscriptSegment] {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw FeedbackError.missingModel(modelURL)
        }

        let outPrefix = workingDir.appendingPathComponent("whisper_out")
        let result = try await ProcessRunner.run(
            executablePath: whisperPath,
            arguments: [
                "-m", modelURL.path,
                "-f", wavURL.path,
                "-oj",
                "-of", outPrefix.path
            ]
        )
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
        return try parseWhisperJSON(data)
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
            "(MUSIC)"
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

    /// Coalesces tightly-spaced speech fragments into coherent feedback moments so we don't spam screenshots every second.
    public static func coalesceSegments(
        _ segments: [TranscriptSegment],
        maxGapSec: Double = 2.0,
        maxWindowSec: Double = 12.0
    ) -> [TranscriptSegment] {
        let valid = segments
            .map {
                TranscriptSegment(
                    startSec: $0.startSec,
                    endSec: max($0.startSec, $0.endSec),
                    text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            .filter { !$0.text.isEmpty }
            .sorted { $0.startSec < $1.startSec }

        guard !valid.isEmpty else { return [] }

        var coalesced: [TranscriptSegment] = []
        var currentStart = valid[0].startSec
        var currentEnd = valid[0].endSec
        var currentTexts = [valid[0].text]

        for segment in valid.dropFirst() {
            let gap = segment.startSec - currentEnd
            let proposedSpan = max(currentEnd, segment.endSec) - currentStart
            if gap < maxGapSec && proposedSpan <= maxWindowSec {
                currentEnd = max(currentEnd, segment.endSec)
                currentTexts.append(segment.text)
            } else {
                coalesced.append(
                    TranscriptSegment(
                        startSec: currentStart,
                        endSec: currentEnd,
                        text: currentTexts.joined(separator: " ")
                    )
                )
                currentStart = segment.startSec
                currentEnd = segment.endSec
                currentTexts = [segment.text]
            }
        }

        coalesced.append(
            TranscriptSegment(
                startSec: currentStart,
                endSec: currentEnd,
                text: currentTexts.joined(separator: " ")
            )
        )
        return coalesced
    }
}
