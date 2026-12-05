import CoreGraphics
import Foundation

public final class SessionProcessor: Sendable {
    public init() {}

    public func process(
        config: ProcessingConfig,
        onProgress: (@Sendable (ProcessingStage) -> Void)? = nil
    ) async throws -> SessionResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: config.videoURL.path) else {
            throw FeedbackError.videoNotFound(config.videoURL)
        }

        let modelURL = ModelDownloader.resolveModelURL(preferred: config.modelPath)
        guard fm.fileExists(atPath: modelURL.path) else {
            throw FeedbackError.missingModel(modelURL)
        }

        let feedbackRoot = config.projectDirectory.appendingPathComponent("feedback", isDirectory: true)
        let now = Date()
        let sessionId = Self.makeSessionId(date: now)
        let sessionDir = feedbackRoot.appendingPathComponent(sessionId, isDirectory: true)
        let screenshotsDir = sessionDir.appendingPathComponent("screenshots", isDirectory: true)
        try fm.createDirectory(at: screenshotsDir, withIntermediateDirectories: true)

        let tempWorkDir = fm.temporaryDirectory.appendingPathComponent("feedback-work-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempWorkDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: tempWorkDir)
        }

        // 1. Probe duration & extract 16 kHz mono WAV (from separate mic audio if provided, else video)
        onProgress?(.extractingAudio)
        let durationSec = try await FrameExtractor.probeDuration(
            videoURL: config.videoURL,
            ffprobePath: config.ffprobePath
        )
        let audioSourceURL = config.separateAudioURL ?? config.videoURL
        let wavURL = tempWorkDir.appendingPathComponent("audio.wav")
        try await WhisperRunner.extractAudio(
            from: audioSourceURL,
            to: wavURL,
            ffmpegPath: config.ffmpegPath
        )

        // Optional: parse synchronized mobile device logs if provided
        let parsedDeviceLogs: [DeviceLogEntry]
        if let logURL = config.deviceLogURL,
           let logPlatform = config.deviceLogPlatform,
           fm.fileExists(atPath: logURL.path) {
            parsedDeviceLogs = (try? LogSlicer.parse(
                url: logURL,
                platform: logPlatform,
                recordingStartEpoch: config.recordingStartEpoch
            )) ?? []
        } else {
            parsedDeviceLogs = []
        }

        // 2. Local Whisper transcription
        onProgress?(.transcribing)
        let rawSegments = try await WhisperRunner.transcribe(
            wavURL: wavURL,
            modelURL: modelURL,
            whisperPath: config.whisperPath,
            workingDir: tempWorkDir
        )
        let coalescedSegments = WhisperRunner.coalesceSegments(rawSegments)

        // 3. Multi-offset frame extraction (with 0.25s timestamp cache), local diffing, and side-by-side stitching
        var moments: [FeedbackMoment] = []
        // Store only the 57 KB 320x180 luma buffer between moments instead of a full-resolution CGImage
        var previousStaticLuma: [UInt8]?
        var previousStaticRelativePath: String?
        var frameCache: [Int: URL] = [:]
        let frameCacheDir = tempWorkDir.appendingPathComponent("frames", isDirectory: true)
        try fm.createDirectory(at: frameCacheDir, withIntermediateDirectories: true)

        let totalMoments = coalescedSegments.count
        for (idx, segment) in coalescedSegments.enumerated() {
            let momentNumber = idx + 1
            onProgress?(.analyzingFrames(current: momentNumber, total: totalMoments))

            // Use midpoint of the moment as anchor `t`
            // so [t-6s, t-3s, t-1s, t] cleanly captures what the user was looking at and any UI transition.
            let targetT = min(durationSec, (segment.startSec + segment.endSec) / 2.0)

            let candidates = try await FrameExtractor.extractCandidateFrames(
                videoURL: config.videoURL,
                targetTimeSec: targetT,
                videoDurationSec: durationSec,
                into: frameCacheDir,
                prefix: String(format: "m%02d", momentNumber),
                ffmpegPath: config.ffmpegPath,
                frameCache: &frameCache
            )

            let moment: FeedbackMoment = try autoreleasepool {
                let comparison = try ImageDiffAndStitcher.analyzeCandidates(
                    candidates,
                    sensitivity: config.sensitivity
                )

                let secTag = TimestampFormatter.formatMMSS(comparison.afterFrame.timestampSec)
                    .replacingOccurrences(of: ":", with: "-")

                let logSlice: [DeviceLogEntry]?
                if !parsedDeviceLogs.isEmpty {
                    let sliced = LogSlicer.slice(entries: parsedDeviceLogs, around: targetT)
                    logSlice = sliced.isEmpty ? nil : sliced
                } else {
                    logSlice = nil
                }

                if comparison.hasVisualChange, let before = comparison.beforeFrame {
                    let filename = String(format: "%02d_%@_change.png", momentNumber, secTag)
                    let relativePath = "screenshots/\(filename)"
                    let outputURL = screenshotsDir.appendingPathComponent(filename)

                    let beforeImg = try ImageDiffAndStitcher.loadCGImage(from: before.imageURL)
                    let afterImg = try ImageDiffAndStitcher.loadCGImage(from: comparison.afterFrame.imageURL)
                    let beforeLabel = "BEFORE · \(TimestampFormatter.formatMMSS(before.timestampSec)) (\(before.offsetLabel))"
                    let afterLabel = "AFTER · \(TimestampFormatter.formatMMSS(comparison.afterFrame.timestampSec)) (\(comparison.afterFrame.offsetLabel))"

                    _ = try ImageDiffAndStitcher.renderSideBySide(
                        beforeImage: beforeImg,
                        beforeLabel: beforeLabel,
                        afterImage: afterImg,
                        afterLabel: afterLabel,
                        to: outputURL
                    )

                    // A visual change resets the static-screen dedup baseline to the new "after" frame's luma
                    previousStaticLuma = try ImageDiffAndStitcher.lumaBuffer(for: afterImg)
                    previousStaticRelativePath = nil

                    return FeedbackMoment(
                        index: momentNumber,
                        startSec: segment.startSec,
                        endSec: segment.endSec,
                        text: segment.text,
                        hasVisualChange: true,
                        diffScore: comparison.diffScore.meanDiff,
                        maxTileDiff: comparison.diffScore.maxTileDiff,
                        screenshotRelativePath: relativePath,
                        isSideBySide: true,
                        beforeTimestampSec: before.timestampSec,
                        afterTimestampSec: comparison.afterFrame.timestampSec,
                        reusedPreviousScreenshot: false,
                        logSnippet: logSlice
                    )
                } else {
                    let currentImg = try ImageDiffAndStitcher.loadCGImage(from: comparison.afterFrame.imageURL)
                    let currentLuma = try ImageDiffAndStitcher.lumaBuffer(for: currentImg)
                    var reused = false
                    var chosenRelativePath: String

                    if let prevLuma = previousStaticLuma, let prevPath = previousStaticRelativePath {
                        let dedupScore = ImageDiffAndStitcher.computeDiff(lumaA: prevLuma, lumaB: currentLuma)
                        if !ImageDiffAndStitcher.isVisualChange(dedupScore, sensitivity: config.sensitivity) {
                            reused = true
                            chosenRelativePath = prevPath
                        } else {
                            let filename = String(format: "%02d_%@.png", momentNumber, secTag)
                            chosenRelativePath = "screenshots/\(filename)"
                            let outputURL = screenshotsDir.appendingPathComponent(filename)
                            try fm.copyItem(at: comparison.afterFrame.imageURL, to: outputURL)
                            previousStaticLuma = currentLuma
                            previousStaticRelativePath = chosenRelativePath
                        }
                    } else {
                        let filename = String(format: "%02d_%@.png", momentNumber, secTag)
                        chosenRelativePath = "screenshots/\(filename)"
                        let outputURL = screenshotsDir.appendingPathComponent(filename)
                        try fm.copyItem(at: comparison.afterFrame.imageURL, to: outputURL)
                        previousStaticLuma = currentLuma
                        previousStaticRelativePath = chosenRelativePath
                    }

                    return FeedbackMoment(
                        index: momentNumber,
                        startSec: segment.startSec,
                        endSec: segment.endSec,
                        text: segment.text,
                        hasVisualChange: false,
                        diffScore: comparison.diffScore.meanDiff,
                        maxTileDiff: comparison.diffScore.maxTileDiff,
                        screenshotRelativePath: chosenRelativePath,
                        isSideBySide: false,
                        beforeTimestampSec: nil,
                        afterTimestampSec: comparison.afterFrame.timestampSec,
                        reusedPreviousScreenshot: reused,
                        logSnippet: logSlice
                    )
                }
            }
            moments.append(moment)
        }

        // 4. Write FEEDBACK.md, transcript.md, session.json & atomically update feedback/latest
        onProgress?(.writingReport)
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        let metadata = SessionMetadata(
            sessionId: sessionId,
            createdAt: isoFormatter.string(from: now),
            durationSec: durationSec,
            sensitivity: config.sensitivity,
            momentCount: moments.count,
            visualChangeCount: moments.filter(\.hasVisualChange).count,
            moments: moments,
            rawTranscript: rawSegments,
            sourceLabel: config.sourceLabel
        )

        let reportPaths = try MarkdownReportWriter.writeReports(
            metadata: metadata,
            sessionDirectory: sessionDir,
            feedbackRootDirectory: feedbackRoot
        )

        // 5. Handle raw video / separate audio / temp logs
        onProgress?(.cleaningUp)
        if config.keepRawVideo {
            if let separateAudio = config.separateAudioURL, fm.fileExists(atPath: separateAudio.path) {
                let muxedURL = sessionDir.appendingPathComponent("recording.mp4")
                _ = try? await ProcessRunner.run(
                    executablePath: config.ffmpegPath,
                    arguments: [
                        "-nostdin", "-y",
                        "-i", config.videoURL.path,
                        "-i", separateAudio.path,
                        "-c:v", "copy",
                        "-c:a", "aac",
                        "-shortest",
                        muxedURL.path
                    ]
                )
            }
        } else {
            try? fm.removeItem(at: config.videoURL)
            if let separateAudio = config.separateAudioURL {
                try? fm.removeItem(at: separateAudio)
            }
            if let logURL = config.deviceLogURL {
                try? fm.removeItem(at: logURL)
            }
        }

        return SessionResult(
            sessionDirectory: sessionDir,
            latestSymlinkURL: reportPaths.latestSymlink,
            feedbackMarkdownURL: reportPaths.feedbackMD,
            transcriptMarkdownURL: reportPaths.transcriptMD,
            sessionJSONURL: reportPaths.sessionJSON,
            screenshotsDirectory: screenshotsDir,
            metadata: metadata
        )
    }

    public static func agentPrompt(for projectDirectory: URL) -> String {
        let latestDir = projectDirectory
            .appendingPathComponent("feedback/latest")
            .path
        return """
        Review my latest ReelBrief feedback in `\(latestDir)/` and fix each moment in order.

        Files:
        - `\(latestDir)/FEEDBACK.md` — Start here. Lists each spoken quote with `[MM:SS]` timestamps, screen links, and synchronized mobile device logs when present.
        - `\(latestDir)/screenshots/` — Full-res PNGs. Static screens are single images. Changes use labeled side-by-side `BEFORE | AFTER` images (`*_change.png`). Inspect these directly.
        - `\(latestDir)/transcript.md` — Full timestamped transcript.
        - `\(latestDir)/session.json` — Structured timestamps, diff scores, and paths.

        Git hygiene:
        - If this is a Git repo and `feedback/` is not ignored, add `feedback/` to `.gitignore`.
        """
    }

    private static func makeSessionId(date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }
}
