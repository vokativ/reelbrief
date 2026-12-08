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

        // Silence detector keeps word times right when the recording has pauses. Optional: skipped if
        // the file is missing or this whisper-cli is too old to know the flag.
        let supportsVAD = await whisperSupportsVAD(whisperPath: whisperPath)
        if supportsVAD, !ModelDownloader.isVADModelInstalled(), vadState.claimDownloadAttempt() {
            await ModelDownloader.ensureVADModelInstalled()
        }

        let arguments = transcriptionArguments(
            wavURL: wavURL,
            modelURL: modelURL,
            outPrefix: outPrefix,
            languageCode: languageCode,
            prompt: prompt,
            vadModelURL: supportsVAD ? ModelDownloader.defaultVADModelURL : nil
        )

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

    /// Builds the `whisper-cli` arguments. `--vad -vm <file>` is added only when a silence detector file
    /// is given and exists (whisper-cli exits with an error if the file is missing).
    static func transcriptionArguments(
        wavURL: URL,
        modelURL: URL,
        outPrefix: URL,
        languageCode: String?,
        prompt: String?,
        vadModelURL: URL?
    ) -> [String] {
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
        if let vadModelURL, ModelDownloader.isVADModelInstalled(at: vadModelURL) {
            arguments += ["--vad", "-vm", vadModelURL.path]
        }
        return arguments
    }

    /// Whether this `whisper-cli` knows `--vad`. Asked once per process and remembered; a failed check counts as "no".
    private static func whisperSupportsVAD(whisperPath: String) async -> Bool {
        if let cached = vadState.cachedSupport(for: whisperPath) {
            return cached
        }
        let result = try? await ProcessRunner.run(executablePath: whisperPath, arguments: ["--help"])
        let supported = result.map { $0.stdout.contains("--vad") || $0.stderr.contains("--vad") } ?? false
        vadState.store(support: supported, for: whisperPath)
        return supported
    }

    private static let vadState = VADState()

    private final class VADState: @unchecked Sendable {
        private let lock = NSLock()
        private var support: [String: Bool] = [:]
        private var downloadAttempted = false

        func cachedSupport(for path: String) -> Bool? {
            lock.lock()
            defer { lock.unlock() }
            return support[path]
        }

        func store(support supported: Bool, for path: String) {
            lock.lock()
            support[path] = supported
            lock.unlock()
        }

        /// True only for the first caller, so a failed download is not retried on every transcription.
        func claimDownloadAttempt() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if downloadAttempted { return false }
            downloadAttempted = true
            return true
        }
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
