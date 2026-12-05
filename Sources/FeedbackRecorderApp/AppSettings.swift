import CoreGraphics
import FeedbackCore
import Foundation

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
            Keys.hasCompletedOnboarding: false
        ])
    }

    var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: Keys.hasCompletedOnboarding) }
        set { defaults.set(newValue, forKey: Keys.hasCompletedOnboarding) }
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
        set { defaults.set(newValue, forKey: Keys.keepRawVideo) }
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
