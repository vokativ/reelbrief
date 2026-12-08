import Foundation

// MARK: - Sensitivity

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

// MARK: - Transcription

/// Which speech-to-text engine to use.
public enum TranscriptionEngine: String, Codable, Sendable, CaseIterable {
    /// Apple's built-in on-device speech (macOS 26+) when available, otherwise Whisper.
    case automatic
    /// Apple's built-in on-device speech (macOS 26+). Nothing to install.
    case apple
    /// whisper.cpp (`whisper-cli` + a GGML model file).
    case whisper
}

/// One spoken word (or punctuation-attached token) with its timing in the recording.
public struct TranscriptWord: Codable, Sendable, Equatable {
    public let startSec: Double
    public let endSec: Double
    public let text: String

    public init(startSec: Double, endSec: Double, text: String) {
        self.startSec = startSec
        self.endSec = endSec
        self.text = text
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

// MARK: - Recording Events (flags, clicks, app switches)

public enum SessionEventKind: String, Codable, Sendable {
    /// The reviewer explicitly marked a moment (hotkey, HUD button, or spoken "flag this").
    case flag
    /// A mouse click (desktop recordings only).
    case click
    /// The frontmost app changed (desktop recordings only).
    case appSwitch
}

public enum FlagSource: String, Codable, Sendable {
    case hotkey
    case button
    case voice
}

/// A timestamped event captured while recording. `x`/`y` are in video pixels (top-left origin).
public struct SessionEvent: Codable, Sendable, Equatable {
    public let timeSec: Double
    public let kind: SessionEventKind
    public var flagSource: FlagSource?
    public var x: Double?
    public var y: Double?
    public var button: String?
    public var appName: String?
    public var windowTitle: String?
    /// Human-readable name of the clicked control (e.g. `"Save" button`), only when Accessibility is allowed.
    public var elementLabel: String?

    public init(
        timeSec: Double,
        kind: SessionEventKind,
        flagSource: FlagSource? = nil,
        x: Double? = nil,
        y: Double? = nil,
        button: String? = nil,
        appName: String? = nil,
        windowTitle: String? = nil,
        elementLabel: String? = nil
    ) {
        self.timeSec = timeSec
        self.kind = kind
        self.flagSource = flagSource
        self.x = x
        self.y = y
        self.button = button
        self.appName = appName
        self.windowTitle = windowTitle
        self.elementLabel = elementLabel
    }

    /// Short plain-English description used in the "Steps" list.
    public var stepDescription: String {
        switch kind {
        case .click:
            var target: String
            if let label = elementLabel, !label.isEmpty {
                target = label
            } else if let x, let y {
                target = "the screen at (\(Int(x)), \(Int(y)))"
            } else {
                target = "the screen"
            }
            let verb = (button == "right") ? "Right-clicked" : "Clicked"
            var place = ""
            if let app = appName, !app.isEmpty {
                if let title = windowTitle, !title.isEmpty, title != app {
                    place = " in \(app) — “\(title)”"
                } else {
                    place = " in \(app)"
                }
            }
            return "\(verb) \(target)\(place)"
        case .appSwitch:
            return "Switched to \(appName ?? "another app")"
        case .flag:
            switch flagSource {
            case .voice: return "Said “flag this”"
            case .button: return "Pressed the Flag button"
            default: return "Pressed the Flag shortcut"
            }
        }
    }
}

/// The `events.json` file the app writes next to a recording.
public struct RecordingEventLog: Codable, Sendable, Equatable {
    public var version: Int
    public var videoWidth: Int?
    public var videoHeight: Int?
    /// True when "name what I click" (Accessibility) was on for this recording.
    public var accessibilityLabels: Bool
    public var events: [SessionEvent]

    public init(
        version: Int = 1,
        videoWidth: Int? = nil,
        videoHeight: Int? = nil,
        accessibilityLabels: Bool = false,
        events: [SessionEvent] = []
    ) {
        self.version = version
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.accessibilityLabels = accessibilityLabels
        self.events = events
    }

    public static func load(from url: URL) throws -> RecordingEventLog {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(RecordingEventLog.self, from: data)
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

// MARK: - Notes & Shots (the brief)

/// What kind of feedback a note is. Set by the reviewer in the review window (nil = not set).
public enum NoteKind: String, Codable, Sendable, CaseIterable {
    case bug
    case idea
    case question
    case praise

    public var displayName: String {
        switch self {
        case .bug: return "Bug"
        case .idea: return "Idea"
        case .question: return "Question"
        case .praise: return "Works well"
        }
    }
}

/// Who decided a note's type. The brief tells the AI assistant to trust the reviewer and treat
/// model suggestions as hints.
public enum NoteKindSource: String, Codable, Sendable {
    /// Set by the person in the review window.
    case reviewer
    /// Guessed by a small on-device language model from the note's words alone (no screenshots).
    case model
}

/// A normalized rectangle (0...1, top-left origin) inside a video frame.
public struct NormalizedRect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)

    public var area: Double { width * height }

    public func union(_ other: NormalizedRect) -> NormalizedRect {
        let minX = min(x, other.x)
        let minY = min(y, other.y)
        let maxX = max(x + width, other.x + other.width)
        let maxY = max(y + height, other.y + other.height)
        return NormalizedRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

public enum ShotKind: String, Codable, Sendable {
    /// One still frame of the screen.
    case still
    /// The screen changed: separate BEFORE and AFTER images.
    case change
    /// Something appeared briefly and went away again (toast, flash, popup).
    case transient
}

public enum ShotReason: String, Codable, Sendable {
    case flag
    case click
    case screenChange
    case context
}

/// One image (or before/after pair) attached to a note.
public struct FeedbackShot: Codable, Sendable, Equatable {
    public let kind: ShotKind
    public let reason: ShotReason
    public let timeSec: Double
    public var beforeTimeSec: Double?
    /// Relative path to the main image (the AFTER image for a change).
    public var imagePath: String
    /// Relative path to the BEFORE image for change / transient shots.
    public var beforeImagePath: String?
    /// Relative path to a full-screen context image with the changed area outlined (only when the main images are zoomed crops).
    public var contextImagePath: String?
    /// True when the main/before images are zoomed into the area that changed.
    public var isZoomedCrop: Bool
    /// Where on screen the change happened (normalized).
    public var changedRegion: NormalizedRect?
    /// The click that happened right before this shot (drawn as a red ring on the image).
    public var click: SessionEvent?
    /// True when the screen was unchanged and the image from an earlier note is reused.
    public var reusesEarlierImage: Bool
    public var diffScore: Double?

    public init(
        kind: ShotKind,
        reason: ShotReason,
        timeSec: Double,
        beforeTimeSec: Double? = nil,
        imagePath: String,
        beforeImagePath: String? = nil,
        contextImagePath: String? = nil,
        isZoomedCrop: Bool = false,
        changedRegion: NormalizedRect? = nil,
        click: SessionEvent? = nil,
        reusesEarlierImage: Bool = false,
        diffScore: Double? = nil
    ) {
        self.kind = kind
        self.reason = reason
        self.timeSec = timeSec
        self.beforeTimeSec = beforeTimeSec
        self.imagePath = imagePath
        self.beforeImagePath = beforeImagePath
        self.contextImagePath = contextImagePath
        self.isZoomedCrop = isZoomedCrop
        self.changedRegion = changedRegion
        self.click = click
        self.reusesEarlierImage = reusesEarlierImage
        self.diffScore = diffScore
    }

    public var imagePaths: [String] {
        [beforeImagePath, imagePath, contextImagePath].compactMap { $0 }
    }
}

/// One thought the reviewer spoke (or flagged), with the screens and steps that go with it.
public struct FeedbackNote: Codable, Sendable, Equatable {
    public var index: Int
    public let startSec: Double
    public let endSec: Double
    /// What the reviewer said (transcribed).
    public let text: String
    public var isFlagged: Bool
    public var flagTimesSec: [Double]
    /// Clicks / app switches leading up to and during this note.
    public var steps: [SessionEvent]
    public var shots: [FeedbackShot]
    /// App and window that were in front during the note (desktop only).
    public var appName: String?
    public var windowTitle: String?
    public var logSnippet: [DeviceLogEntry]?

    // Review edits (made in the review window after recording)
    public var kind: NoteKind?
    /// Who set `kind` (nil for briefs made before this existed: treated as the reviewer).
    public var kindSource: NoteKindSource?
    public var editedText: String?
    public var isRemoved: Bool

    public var isKindSuggested: Bool { kind != nil && kindSource == .model }

    public init(
        index: Int,
        startSec: Double,
        endSec: Double,
        text: String,
        isFlagged: Bool = false,
        flagTimesSec: [Double] = [],
        steps: [SessionEvent] = [],
        shots: [FeedbackShot] = [],
        appName: String? = nil,
        windowTitle: String? = nil,
        logSnippet: [DeviceLogEntry]? = nil,
        kind: NoteKind? = nil,
        kindSource: NoteKindSource? = nil,
        editedText: String? = nil,
        isRemoved: Bool = false
    ) {
        self.index = index
        self.startSec = startSec
        self.endSec = endSec
        self.text = text
        self.isFlagged = isFlagged
        self.flagTimesSec = flagTimesSec
        self.steps = steps
        self.shots = shots
        self.appName = appName
        self.windowTitle = windowTitle
        self.logSnippet = logSnippet
        self.kind = kind
        self.kindSource = kindSource
        self.editedText = editedText
        self.isRemoved = isRemoved
    }

    /// The text to show: the reviewer's edit if any, otherwise the transcript.
    public var displayText: String {
        if let edited = editedText?.trimmingCharacters(in: .whitespacesAndNewlines), !edited.isEmpty {
            return edited
        }
        return text
    }
}

public struct SessionMetadata: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public let sessionId: String
    public let createdAt: String
    public let durationSec: Double
    public let sensitivity: DiffSensitivity
    public var notes: [FeedbackNote]
    public let words: [TranscriptWord]
    public let rawTranscript: [TranscriptSegment]
    public let events: [SessionEvent]
    public let sourceLabel: String?
    public var transcriptionEngine: String?
    public var transcriptionLanguage: String?
    public var reviewedAt: String?

    public init(
        sessionId: String,
        createdAt: String,
        durationSec: Double,
        sensitivity: DiffSensitivity,
        notes: [FeedbackNote],
        words: [TranscriptWord] = [],
        rawTranscript: [TranscriptSegment],
        events: [SessionEvent] = [],
        sourceLabel: String? = nil,
        transcriptionEngine: String? = nil,
        transcriptionLanguage: String? = nil,
        reviewedAt: String? = nil
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.sessionId = sessionId
        self.createdAt = createdAt
        self.durationSec = durationSec
        self.sensitivity = sensitivity
        self.notes = notes
        self.words = words
        self.rawTranscript = rawTranscript
        self.events = events
        self.sourceLabel = sourceLabel
        self.transcriptionEngine = transcriptionEngine
        self.transcriptionLanguage = transcriptionLanguage
        self.reviewedAt = reviewedAt
    }

    /// Notes that were not removed in review.
    public var activeNotes: [FeedbackNote] {
        notes.filter { !$0.isRemoved }
    }

    public var flaggedCount: Int {
        activeNotes.filter(\.isFlagged).count
    }

    public var imageCount: Int {
        Set(activeNotes.flatMap { $0.shots.flatMap(\.imagePaths) }).count
    }

    public static func load(from url: URL) throws -> SessionMetadata {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(SessionMetadata.self, from: data)
    }
}

// MARK: - Processing Config & Results

public struct ProcessingConfig: Sendable {
    public var videoURL: URL
    public var projectDirectory: URL
    public var modelPath: URL?
    public var keepRawVideo: Bool
    public var sensitivity: DiffSensitivity
    public var whisperPath: String
    public var engine: TranscriptionEngine
    /// BCP-47 language identifier (e.g. "en-US", "sr-RS"); nil = the Mac's language.
    public var languageIdentifier: String?
    public var separateAudioURL: URL?
    public var deviceLogURL: URL?
    public var deviceLogPlatform: DeviceLogPlatform?
    public var recordingStartEpoch: Double?
    public var sourceLabel: String?
    /// Flags, clicks and app switches recorded alongside the video.
    public var eventLog: RecordingEventLog?
    /// Words that help speech recognition (app name, screen names...).
    public var vocabularyHints: [String]
    /// Work already done while recording (LiveSessionAnalyzer). Whatever is missing is done here as before.
    public var liveTranscript: TranscriptionOutput?
    public var liveFrames: [LumaFrame]?
    /// Save subtitles (`.srt`, same name) next to a kept video.
    public var writeSubtitles: Bool = true
    /// How the voice is found in `videoURL`. Defaults to the strictest rule: only a track labeled `Microphone`.
    /// ReelBrief's desktop recorder sets this from what it wrote (`RecordedAudio.speechTracks`), so a recording whose
    /// labels could not be written is still read correctly; command-line imports of arbitrary videos use `.importedFile`.
    /// Ignored for `separateAudioURL` (a phone-mode audio file is the voice by definition).
    public var speechTracks: SpeechTrackSource = .labeledMicrophone
    /// When Record was pressed: names the brief folder and the kept video.
    /// nil = worked out from the video file (last write time minus its length).
    public var recordingStartedAt: Date?

    public init(
        videoURL: URL,
        projectDirectory: URL,
        modelPath: URL? = nil,
        keepRawVideo: Bool = false,
        sensitivity: DiffSensitivity = .medium,
        whisperPath: String? = nil,
        engine: TranscriptionEngine = .automatic,
        languageIdentifier: String? = nil,
        separateAudioURL: URL? = nil,
        deviceLogURL: URL? = nil,
        deviceLogPlatform: DeviceLogPlatform? = nil,
        recordingStartEpoch: Double? = nil,
        sourceLabel: String? = nil,
        eventLog: RecordingEventLog? = nil,
        vocabularyHints: [String] = []
    ) {
        self.videoURL = videoURL
        self.projectDirectory = projectDirectory
        self.modelPath = modelPath
        self.keepRawVideo = keepRawVideo
        self.sensitivity = sensitivity
        self.whisperPath = whisperPath ?? DependencyChecker.findExecutable("whisper-cli") ?? "/opt/homebrew/bin/whisper-cli"
        self.engine = engine
        self.languageIdentifier = languageIdentifier
        self.separateAudioURL = separateAudioURL
        self.deviceLogURL = deviceLogURL
        self.deviceLogPlatform = deviceLogPlatform
        self.recordingStartEpoch = recordingStartEpoch
        self.sourceLabel = sourceLabel
        self.eventLog = eventLog
        self.vocabularyHints = vocabularyHints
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
    case preparingSpeech
    case extractingAudio
    case transcribing
    case scanningVideo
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
    case mediaFailed(String)
    case speechUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .videoNotFound(let url):
            return "Video file not found: \(url.path)"
        case .missingBinary(let path):
            return "Required tool not found or not executable: \(path)"
        case .missingModel(let url):
            return "Whisper model file not found at \(url.path). Download it first."
        case .processFailed(let command, let exitCode, let stderr):
            return "Command '\(command)' exited with code \(exitCode): \(stderr)"
        case .invalidWhisperOutput(let detail):
            return "Failed to read whisper-cli output: \(detail)"
        case .imageProcessingFailed(let detail):
            return "Image processing failed: \(detail)"
        case .fileSystemError(let detail):
            return "File system error: \(detail)"
        case .mediaFailed(let detail):
            return "Could not read the recording: \(detail)"
        case .speechUnavailable(let detail):
            return "Speech recognition is not available: \(detail)"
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


extension SessionMetadata {
    /// The same session with every note type removed (the reviewer didn't sort the notes).
    public func withoutTypes() -> SessionMetadata {
        var copy = self
        for i in copy.notes.indices {
            copy.notes[i].kind = nil
            copy.notes[i].kindSource = nil
        }
        return copy
    }
}
