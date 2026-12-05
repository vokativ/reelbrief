import Foundation

public struct CandidateFrame: Sendable {
    public let offsetLabel: String
    public let timestampSec: Double
    public let imageURL: URL

    public init(offsetLabel: String, timestampSec: Double, imageURL: URL) {
        self.offsetLabel = offsetLabel
        self.timestampSec = timestampSec
        self.imageURL = imageURL
    }
}

public struct FrameExtractor: Sendable {
    public static let defaultOffsets: [(label: String, delta: Double)] = [
        ("t-6s", -6.0),
        ("t-3s", -3.0),
        ("t-1s", -1.0),
        ("t", 0.0)
    ]

    public static func probeDuration(
        videoURL: URL,
        ffprobePath: String = "/opt/homebrew/bin/ffprobe"
    ) async throws -> Double {
        let result = try await ProcessRunner.run(
            executablePath: ffprobePath,
            arguments: [
                "-v", "error",
                "-show_entries", "format=duration",
                "-of", "default=noprint_wrappers=1:nokey=1",
                videoURL.path
            ]
        )
        guard result.exitCode == 0 else {
            throw FeedbackError.processFailed(
                command: "ffprobe",
                exitCode: result.exitCode,
                stderr: result.stderr
            )
        }
        let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let duration = Double(trimmed), duration.isFinite, duration >= 0 else {
            throw FeedbackError.processFailed(
                command: "ffprobe",
                exitCode: 0,
                stderr: "Could not parse video duration from '\(trimmed)'"
            )
        }
        return duration
    }

    /// Computes clamped, deduplicated candidate timestamps for [t-6s, t-3s, t-1s, t].
    /// Always preserves the final target timestamp `t` (clamped to `[0, max(0, duration - 0.05)]`).
    public static func candidateTimestamps(
        for targetTimeSec: Double,
        videoDurationSec: Double,
        offsets: [(label: String, delta: Double)] = defaultOffsets,
        dedupEpsilonSec: Double = 0.15
    ) -> [(label: String, timestampSec: Double)] {
        let maxSeek = max(0.0, videoDurationSec - 0.05)
        let clampedTarget = min(max(0.0, targetTimeSec), maxSeek)

        var earlier: [(label: String, timestampSec: Double)] = []
        for entry in offsets where entry.delta < 0 {
            let candidate = min(max(0.0, targetTimeSec + entry.delta), maxSeek)
            // Skip if essentially identical to target or an already selected earlier timestamp
            if abs(candidate - clampedTarget) < dedupEpsilonSec {
                continue
            }
            if earlier.contains(where: { abs($0.timestampSec - candidate) < dedupEpsilonSec }) {
                continue
            }
            earlier.append((entry.label, candidate))
        }

        earlier.sort { $0.timestampSec < $1.timestampSec }
        earlier.append(("t", clampedTarget))
        return earlier
    }

    public static func extractFrame(
        videoURL: URL,
        at timestampSec: Double,
        to outputURL: URL,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg"
    ) async throws {
        let secString = String(format: "%.3f", max(0.0, timestampSec))
        let result = try await ProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: [
                "-nostdin",
                "-y",
                "-ss", secString,
                "-i", videoURL.path,
                "-frames:v", "1",
                "-c:v", "png",
                outputURL.path
            ]
        )
        guard result.exitCode == 0, FileManager.default.fileExists(atPath: outputURL.path) else {
            throw FeedbackError.processFailed(
                command: "ffmpeg (extract frame @ \(secString)s)",
                exitCode: result.exitCode,
                stderr: result.stderr
            )
        }
    }

    /// Quantizes a timestamp to 0.25s buckets so nearby moments reuse already-extracted PNG frames.
    public static func frameCacheKey(for timestampSec: Double, quantumSec: Double = 0.25) -> Int {
        Int((max(0.0, timestampSec) / quantumSec).rounded())
    }

    public static func extractCandidateFrames(
        videoURL: URL,
        targetTimeSec: Double,
        videoDurationSec: Double,
        into directory: URL,
        prefix: String,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg"
    ) async throws -> [CandidateFrame] {
        var emptyCache: [Int: URL] = [:]
        return try await extractCandidateFrames(
            videoURL: videoURL,
            targetTimeSec: targetTimeSec,
            videoDurationSec: videoDurationSec,
            into: directory,
            prefix: prefix,
            ffmpegPath: ffmpegPath,
            frameCache: &emptyCache
        )
    }

    public static func extractCandidateFrames(
        videoURL: URL,
        targetTimeSec: Double,
        videoDurationSec: Double,
        into directory: URL,
        prefix: String,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg",
        frameCache: inout [Int: URL]
    ) async throws -> [CandidateFrame] {
        let candidates = candidateTimestamps(for: targetTimeSec, videoDurationSec: videoDurationSec)
        var frames: [CandidateFrame] = []
        frames.reserveCapacity(candidates.count)

        for (idx, candidate) in candidates.enumerated() {
            let bucket = frameCacheKey(for: candidate.timestampSec)
            if let cachedURL = frameCache[bucket],
               FileManager.default.fileExists(atPath: cachedURL.path) {
                frames.append(
                    CandidateFrame(
                        offsetLabel: candidate.label,
                        timestampSec: candidate.timestampSec,
                        imageURL: cachedURL
                    )
                )
                continue
            }

            let safeLabel = candidate.label.replacingOccurrences(of: "-", with: "minus_")
            let url = directory.appendingPathComponent("\(prefix)_\(idx)_\(safeLabel).png")
            try await extractFrame(
                videoURL: videoURL,
                at: candidate.timestampSec,
                to: url,
                ffmpegPath: ffmpegPath
            )
            frameCache[bucket] = url
            frames.append(
                CandidateFrame(
                    offsetLabel: candidate.label,
                    timestampSec: candidate.timestampSec,
                    imageURL: url
                )
            )
        }
        return frames
    }
}
