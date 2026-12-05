import Foundation

public enum DiffSensitivity: String, Codable, Sendable, CaseIterable {
    case low
    case medium
    case high

    public var displayName: String {
        switch self {
        case .low: return "Low (Major Changes Only)"
        case .medium: return "Medium (Default)"
        case .high: return "High (Subtle UI Changes)"
        }
    }

    /// Mean luma difference across entire frame (0.0...1.0) required to trigger visual change.
    public var meanDiffThreshold: Double {
        switch self {
        case .low: return 0.040
        case .medium: return 0.020
        case .high: return 0.008
        }
    }

    /// Max single-tile luma difference (in an 8x6 grid, 0.0...1.0) required to trigger a localized UI change
    /// (e.g. a modal, toast, dropdown, or panel update), while ignoring tiny cursor jitter or clock ticks.
    public var maxTileDiffThreshold: Double {
        switch self {
        case .low: return 0.140
        case .medium: return 0.080
        case .high: return 0.045
        }
    }

    /// Fraction of changed pixels (> perPixelDelta) within the most-changed tile required so single-pixel noise/cursor doesn't trip.
    public var minChangedTileFraction: Double {
        switch self {
        case .low: return 0.18
        case .medium: return 0.12
        case .high: return 0.06
        }
    }
}

public struct ProcessingConfig: Sendable {
    public var videoURL: URL
    public var projectDirectory: URL
    public var modelPath: URL?
    public var keepRawVideo: Bool
    public var sensitivity: DiffSensitivity
    public var ffmpegPath: String
    public var ffprobePath: String
    public var whisperPath: String
    public var separateAudioURL: URL?
    public var deviceLogURL: URL?
    public var deviceLogPlatform: DeviceLogPlatform?
    public var recordingStartEpoch: Double?
    public var sourceLabel: String?

    public init(
        videoURL: URL,
        projectDirectory: URL,
        modelPath: URL? = nil,
        keepRawVideo: Bool = false,
        sensitivity: DiffSensitivity = .medium,
        ffmpegPath: String = "/opt/homebrew/bin/ffmpeg",
        ffprobePath: String = "/opt/homebrew/bin/ffprobe",
        whisperPath: String = "/opt/homebrew/bin/whisper-cli",
        separateAudioURL: URL? = nil,
        deviceLogURL: URL? = nil,
        deviceLogPlatform: DeviceLogPlatform? = nil,
        recordingStartEpoch: Double? = nil,
        sourceLabel: String? = nil
    ) {
        self.videoURL = videoURL
        self.projectDirectory = projectDirectory
        self.modelPath = modelPath
        self.keepRawVideo = keepRawVideo
        self.sensitivity = sensitivity
        self.ffmpegPath = ffmpegPath
        self.ffprobePath = ffprobePath
        self.whisperPath = whisperPath
        self.separateAudioURL = separateAudioURL
        self.deviceLogURL = deviceLogURL
        self.deviceLogPlatform = deviceLogPlatform
        self.recordingStartEpoch = recordingStartEpoch
        self.sourceLabel = sourceLabel
    }
}

public struct TranscriptSegment: Codable, Sendable, Equatable {
    public let startSec: Double
    public let endSec: Double
    public let text: String

    public init(startSec: Double, endSec: Double, text: String) {
        self.startSec = startSec
        self.endSec = endSec
        self.text = text
    }
}

public struct FeedbackMoment: Codable, Sendable, Equatable {
    public let index: Int
    public let startSec: Double
    public let endSec: Double
    public let text: String
    public let hasVisualChange: Bool
    public let diffScore: Double
    public let maxTileDiff: Double
    public let screenshotRelativePath: String
    public let isSideBySide: Bool
    public let beforeTimestampSec: Double?
    public let afterTimestampSec: Double
    public let reusedPreviousScreenshot: Bool
    public let logSnippet: [DeviceLogEntry]?

    public init(
        index: Int,
        startSec: Double,
        endSec: Double,
        text: String,
        hasVisualChange: Bool,
        diffScore: Double,
        maxTileDiff: Double,
        screenshotRelativePath: String,
        isSideBySide: Bool,
        beforeTimestampSec: Double?,
        afterTimestampSec: Double,
        reusedPreviousScreenshot: Bool,
        logSnippet: [DeviceLogEntry]? = nil
    ) {
        self.index = index
        self.startSec = startSec
        self.endSec = endSec
        self.text = text
        self.hasVisualChange = hasVisualChange
        self.diffScore = diffScore
        self.maxTileDiff = maxTileDiff
        self.screenshotRelativePath = screenshotRelativePath
        self.isSideBySide = isSideBySide
        self.beforeTimestampSec = beforeTimestampSec
        self.afterTimestampSec = afterTimestampSec
        self.reusedPreviousScreenshot = reusedPreviousScreenshot
        self.logSnippet = logSnippet
    }
}

public struct SessionMetadata: Codable, Sendable, Equatable {
    public let sessionId: String
    public let createdAt: String
    public let durationSec: Double
    public let sensitivity: DiffSensitivity
    public let momentCount: Int
    public let visualChangeCount: Int
    public let moments: [FeedbackMoment]
    public let rawTranscript: [TranscriptSegment]
    public let sourceLabel: String?

    public init(
        sessionId: String,
        createdAt: String,
        durationSec: Double,
        sensitivity: DiffSensitivity,
        momentCount: Int,
        visualChangeCount: Int,
        moments: [FeedbackMoment],
        rawTranscript: [TranscriptSegment],
        sourceLabel: String? = nil
    ) {
        self.sessionId = sessionId
        self.createdAt = createdAt
        self.durationSec = durationSec
        self.sensitivity = sensitivity
        self.momentCount = momentCount
        self.visualChangeCount = visualChangeCount
        self.moments = moments
        self.rawTranscript = rawTranscript
        self.sourceLabel = sourceLabel
    }
}

public struct SessionResult: Sendable {
    public let sessionDirectory: URL
    public let latestSymlinkURL: URL
    public let feedbackMarkdownURL: URL
    public let transcriptMarkdownURL: URL
    public let sessionJSONURL: URL
    public let screenshotsDirectory: URL
    public let metadata: SessionMetadata

    public init(
        sessionDirectory: URL,
        latestSymlinkURL: URL,
        feedbackMarkdownURL: URL,
        transcriptMarkdownURL: URL,
        sessionJSONURL: URL,
        screenshotsDirectory: URL,
        metadata: SessionMetadata
    ) {
        self.sessionDirectory = sessionDirectory
        self.latestSymlinkURL = latestSymlinkURL
        self.feedbackMarkdownURL = feedbackMarkdownURL
        self.transcriptMarkdownURL = transcriptMarkdownURL
        self.sessionJSONURL = sessionJSONURL
        self.screenshotsDirectory = screenshotsDirectory
        self.metadata = metadata
    }
}

public enum ProcessingStage: Sendable {
    case extractingAudio
    case transcribing
    case analyzingFrames(current: Int, total: Int)
    case writingReport
    case cleaningUp
}

public enum FeedbackError: Error, LocalizedError, Sendable {
    case videoNotFound(URL)
    case missingBinary(String)
    case missingModel(URL)
    case processFailed(command: String, exitCode: Int32, stderr: String)
    case invalidWhisperOutput(String)
    case imageProcessingFailed(String)
    case fileSystemError(String)

    public var errorDescription: String? {
        switch self {
        case .videoNotFound(let url):
            return "Video file not found: \(url.path)"
        case .missingBinary(let path):
            return "Required binary not found or not executable: \(path)"
        case .missingModel(let url):
            return "Whisper model file not found at \(url.path). Download ggml-base.en.bin first."
        case .processFailed(let command, let exitCode, let stderr):
            return "Command '\(command)' exited with code \(exitCode): \(stderr)"
        case .invalidWhisperOutput(let detail):
            return "Failed to parse whisper-cli JSON output: \(detail)"
        case .imageProcessingFailed(let detail):
            return "Image processing failed: \(detail)"
        case .fileSystemError(let detail):
            return "File system error: \(detail)"
        }
    }
}

public enum TimestampFormatter {
    public static func formatMMSS(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
