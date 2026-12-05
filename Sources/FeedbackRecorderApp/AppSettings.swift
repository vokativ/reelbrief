import CoreGraphics
import FeedbackCore
import Foundation

enum RecordingMode: String, Codable, Sendable, CaseIterable {
    case feedbackOnly
    case feedbackAndVideo
    case videoOnly

    var title: String {
        switch self {
        case .feedbackOnly:
            return "Feedback Notes & Screenshots"
        case .feedbackAndVideo:
            return "Feedback Notes + Keep Video"
        case .videoOnly:
            return "Video Only"
        }
    }

    var subtitle: String {
        switch self {
        case .feedbackOnly:
            return "Writes down what you say, pulls out matching before/after screenshots, and deletes the video file."
        case .feedbackAndVideo:
            return "Writes down what you say, pulls out matching screenshots, and keeps the full video file."
        case .videoOnly:
            return "Saves a regular screen recording video — no written notes or screenshots."
        }
    }

    var symbolName: String {
        switch self {
        case .feedbackOnly:
            return "doc.text.image"
        case .feedbackAndVideo:
            return "film.stack"
        case .videoOnly:
            return "video.fill"
        }
    }
}

@MainActor
final class AppSettings {
    private enum Keys {
        static let targetProjectPath = "targetProjectPath"
        static let recentProjectPaths = "recentProjectPaths"
        static let selectedDisplayID = "selectedDisplayID"
        static let captureMic = "captureMic"
        static let captureSystemAudio = "captureSystemAudio"
        static let keepRawVideo = "keepRawVideo"
        static let sensitivity = "sensitivity"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let wasInSetupBeforeQuit = "wasInSetupBeforeQuit"
        static let askBeforeRecording = "askBeforeRecording"
        static let lastRecordingMode = "lastRecordingMode"
        static let videoOnlyOutputPath = "videoOnlyOutputPath"
        static let latestVideoPath = "latestVideoPath"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.selectedDisplayID: 0,
            Keys.captureMic: true,
            Keys.captureSystemAudio: true,
            Keys.keepRawVideo: false,
            Keys.sensitivity: DiffSensitivity.medium.rawValue,
            Keys.hasCompletedOnboarding: false,
            Keys.wasInSetupBeforeQuit: false,
            Keys.askBeforeRecording: false,
            Keys.lastRecordingMode: RecordingMode.feedbackOnly.rawValue
        ])
    }

    var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: Keys.hasCompletedOnboarding) }
        set { defaults.set(newValue, forKey: Keys.hasCompletedOnboarding) }
    }

    var wasInSetupBeforeQuit: Bool {
        get { defaults.bool(forKey: Keys.wasInSetupBeforeQuit) }
        set { defaults.set(newValue, forKey: Keys.wasInSetupBeforeQuit) }
    }

    var askBeforeRecording: Bool {
        get { defaults.bool(forKey: Keys.askBeforeRecording) }
        set { defaults.set(newValue, forKey: Keys.askBeforeRecording) }
    }

    var lastRecordingMode: RecordingMode {
        get {
            guard let raw = defaults.string(forKey: Keys.lastRecordingMode),
                  let mode = RecordingMode(rawValue: raw) else {
                return .feedbackOnly
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.lastRecordingMode)
            if newValue == .feedbackAndVideo {
                defaults.set(true, forKey: Keys.keepRawVideo)
            } else if newValue == .feedbackOnly {
                defaults.set(false, forKey: Keys.keepRawVideo)
            }
        }
    }

    var defaultFeedbackDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("ReelBrief", isDirectory: true)
    }

    var effectiveProjectURL: URL {
        targetProjectURL ?? defaultFeedbackDirectory
    }

    var isUsingDefaultProjectFolder: Bool {
        targetProjectURL == nil
    }

    var isUsingDefaultVideoFolder: Bool {
        guard let path = defaults.string(forKey: Keys.videoOnlyOutputPath), !path.isEmpty else {
            return true
        }
        return false
    }

    var videoOnlyOutputDirectory: URL {
        get {
            if let path = defaults.string(forKey: Keys.videoOnlyOutputPath), !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Movies", isDirectory: true)
                .appendingPathComponent("ReelBrief", isDirectory: true)
        }
        set {
            defaults.set(newValue.standardizedFileURL.path, forKey: Keys.videoOnlyOutputPath)
        }
    }

    var latestVideoURL: URL? {
        get {
            guard let path = defaults.string(forKey: Keys.latestVideoPath), !path.isEmpty else {
                return nil
            }
            return URL(fileURLWithPath: path)
        }
        set {
            if let newValue {
                defaults.set(newValue.standardizedFileURL.path, forKey: Keys.latestVideoPath)
            } else {
                defaults.removeObject(forKey: Keys.latestVideoPath)
            }
        }
    }

    var targetProjectURL: URL? {
        get {
            guard let path = defaults.string(forKey: Keys.targetProjectPath),
                  !path.isEmpty else {
                return nil
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set {
            guard let newValue else {
                defaults.removeObject(forKey: Keys.targetProjectPath)
                return
            }
            let path = newValue.standardizedFileURL.path
            defaults.set(path, forKey: Keys.targetProjectPath)
            addRecentProjectPath(path)
        }
    }

    var recentProjectPaths: [String] {
        var paths = defaults.stringArray(forKey: Keys.recentProjectPaths) ?? []
        if let current = targetProjectURL?.path, !paths.contains(current) {
            paths.insert(current, at: 0)
        }
        return paths
    }

    private func addRecentProjectPath(_ path: String) {
        var paths = defaults.stringArray(forKey: Keys.recentProjectPaths) ?? []
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        if paths.count > 8 {
            paths = Array(paths.prefix(8))
        }
        defaults.set(paths, forKey: Keys.recentProjectPaths)
    }

    var selectedDisplayID: CGDirectDisplayID? {
        get {
            let raw = defaults.integer(forKey: Keys.selectedDisplayID)
            return raw == 0 ? nil : CGDirectDisplayID(raw)
        }
        set {
            defaults.set(Int(newValue ?? 0), forKey: Keys.selectedDisplayID)
        }
    }

    var captureMic: Bool {
        get { defaults.bool(forKey: Keys.captureMic) }
        set { defaults.set(newValue, forKey: Keys.captureMic) }
    }

    var captureSystemAudio: Bool {
        get { defaults.bool(forKey: Keys.captureSystemAudio) }
        set { defaults.set(newValue, forKey: Keys.captureSystemAudio) }
    }

    var keepRawVideo: Bool {
        get { defaults.bool(forKey: Keys.keepRawVideo) }
        set {
            defaults.set(newValue, forKey: Keys.keepRawVideo)
            if newValue && lastRecordingMode == .feedbackOnly {
                defaults.set(RecordingMode.feedbackAndVideo.rawValue, forKey: Keys.lastRecordingMode)
            } else if !newValue && lastRecordingMode == .feedbackAndVideo {
                defaults.set(RecordingMode.feedbackOnly.rawValue, forKey: Keys.lastRecordingMode)
            }
        }
    }

    var sensitivity: DiffSensitivity {
        get {
            guard let raw = defaults.string(forKey: Keys.sensitivity),
                  let parsed = DiffSensitivity(rawValue: raw) else {
                return .medium
            }
            return parsed
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.sensitivity)
        }
    }
}
