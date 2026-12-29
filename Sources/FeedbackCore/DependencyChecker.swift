import Foundation

public struct DependencyStatus: Sendable, Equatable {
    /// Apple's built-in on-device speech recognition (macOS 26+). When true, Feedback mode needs nothing installed.
    public let hasAppleSpeech: Bool
    public let hasWhisperCLI: Bool
    public let hasADB: Bool
    public let hasScrcpy: Bool
    public let hasSimctl: Bool
    public let hasIdeviceSyslog: Bool
    public let hasIdeviceID: Bool

    public init(
        hasAppleSpeech: Bool,
        hasWhisperCLI: Bool,
        hasADB: Bool,
        hasScrcpy: Bool,
        hasSimctl: Bool,
        hasIdeviceSyslog: Bool = false,
        hasIdeviceID: Bool = false
    ) {
        self.hasAppleSpeech = hasAppleSpeech
        self.hasWhisperCLI = hasWhisperCLI
        self.hasADB = hasADB
        self.hasScrcpy = hasScrcpy
        self.hasSimctl = hasSimctl
        self.hasIdeviceSyslog = hasIdeviceSyslog
        self.hasIdeviceID = hasIdeviceID
    }

    /// Homebrew packages missing for Feedback modes. Empty on macOS 26+ (Apple speech is built in);
    /// older Macs need `whisper-cpp` (video and images are handled by built-in AVFoundation).
    public var missingFeedbackPackages: [String] {
        if hasAppleSpeech || hasWhisperCLI {
            return []
        }
        return ["whisper-cpp"]
    }

    public var isFeedbackReady: Bool {
        missingFeedbackPackages.isEmpty
    }

    /// Plain-English name of the speech engine Feedback mode will use.
    public var speechEngineDescription: String {
        if hasAppleSpeech {
            return "Built-in Apple speech recognition"
        }
        if hasWhisperCLI {
            return "Whisper (installed with Homebrew)"
        }
        return "None yet"
    }

    /// Homebrew packages missing for Android USB recording + log capture.
    public var missingAndroidPackages: [String] {
        var missing: [String] = []
        if !hasADB {
            missing.append("android-platform-tools")
        }
        if !hasScrcpy {
            missing.append("scrcpy")
        }
        return missing
    }

    public var isAndroidReady: Bool {
        missingAndroidPackages.isEmpty
    }

    public var brewInstallCommand: String? {
        let missing = missingFeedbackPackages
        guard !missing.isEmpty else { return nil }
        return "brew install " + missing.joined(separator: " ")
    }

    public var aiInstallPrompt: String? {
        guard let command = brewInstallCommand else { return nil }
        let missingList = missingFeedbackPackages.joined(separator: ", ")
        return """
        Please install the missing macOS tool for ReelBrief (\(missingList)) by running `\(command)`. If Homebrew is not installed yet, install Homebrew first. Then check that `whisper-cli` runs on my Mac and tell me when it is ready.
        """
    }
}

public struct DependencyChecker: Sendable {
    public static func defaultSearchDirectories(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundledAndroidDir: URL = AndroidToolsDownloader.defaultToolsDirectory
    ) -> [String] {
        let home = NSHomeDirectory()
        var dirs: [String] = []
        func appendUnique(_ dir: String) {
            guard !dir.isEmpty, !dirs.contains(dir) else { return }
            dirs.append(dir)
        }

        if let androidHome = environment["ANDROID_HOME"], !androidHome.isEmpty {
            appendUnique((androidHome as NSString).appendingPathComponent("platform-tools"))
        }
        if let androidSDKRoot = environment["ANDROID_SDK_ROOT"], !androidSDKRoot.isEmpty {
            appendUnique((androidSDKRoot as NSString).appendingPathComponent("platform-tools"))
        }
        appendUnique("\(home)/Library/Android/sdk/platform-tools")
        appendUnique("/opt/homebrew/bin")
        appendUnique("/usr/local/bin")
        appendUnique("/usr/bin")

        if let pathEnv = environment["PATH"] {
            for entry in pathEnv.split(separator: ":").map(String.init) {
                appendUnique(entry)
            }
        }

        // On-demand downloaded helper is always the last-resort fallback.
        appendUnique(bundledAndroidDir.path)
        return dirs
    }

    /// Resolves `adb` or `scrcpy`, checking user-installed locations first and falling back
    /// to ReelBrief's on-demand helper folder. Set `REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1`
    /// to test the cold-install / downloaded helper path without uninstalling system tools.
    public static func findAndroidExecutable(
        _ name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundledAndroidDir: URL = AndroidToolsDownloader.defaultToolsDirectory
    ) -> String? {
        if environment["REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS"] == "1" {
            return findExecutable(name, searchDirectories: [bundledAndroidDir.path])
        }
        let dirs = defaultSearchDirectories(environment: environment, bundledAndroidDir: bundledAndroidDir)
        return findExecutable(name, searchDirectories: dirs)
    }

    /// Full path of an executable in the standard Homebrew / Android SDK / PATH directories.
    public static func findExecutable(_ name: String, searchDirectories: [String] = defaultSearchDirectories()) -> String? {
        let fm = FileManager.default
        for dir in searchDirectories {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Fast (<1ms) filesystem check plus Apple speech availability.
    public static func check() -> DependencyStatus {
        let env = ProcessInfo.processInfo.environment
        let dirs = defaultSearchDirectories(environment: env)
        let fm = FileManager.default
        func hasExec(_ name: String) -> Bool {
            findExecutable(name, searchDirectories: dirs) != nil
        }

        let hasSimctl: Bool = {
            guard fm.isExecutableFile(atPath: "/usr/bin/xcrun") else { return false }
            let xcodeSimctlPaths = [
                "/Applications/Xcode.app/Contents/Developer/usr/bin/simctl",
                "/Library/Developer/CommandLineTools/usr/bin/simctl"
            ]
            if xcodeSimctlPaths.contains(where: { fm.isExecutableFile(atPath: $0) }) {
                return true
            }
            return hasExec("simctl")
        }()

        return DependencyStatus(
            hasAppleSpeech: SpeechTranscription.isAppleSpeechAvailable,
            hasWhisperCLI: hasExec("whisper-cli"),
            hasADB: findAndroidExecutable("adb", environment: env) != nil,
            hasScrcpy: findAndroidExecutable("scrcpy", environment: env) != nil,
            hasSimctl: hasSimctl,
            hasIdeviceSyslog: hasExec("idevicesyslog"),
            hasIdeviceID: hasExec("idevice_id")
        )
    }

    /// Testable variant accepting explicit search directories, xcrun path, and Apple speech availability.
    public static func check(
        searchDirectories: [String],
        xcrunPath: String = "/usr/bin/xcrun",
        appleSpeechAvailable: Bool = false
    ) -> DependencyStatus {
        let fm = FileManager.default
        func hasExecutable(_ name: String) -> Bool {
            findExecutable(name, searchDirectories: searchDirectories) != nil
        }

        // simctl ships with Xcode / Command Line Tools via /usr/bin/xcrun
        let hasSimctl: Bool = {
            guard fm.isExecutableFile(atPath: xcrunPath) else { return false }
            let xcodeSimctlPaths = [
                "/Applications/Xcode.app/Contents/Developer/usr/bin/simctl",
                "/Library/Developer/CommandLineTools/usr/bin/simctl"
            ]
            if xcodeSimctlPaths.contains(where: { fm.isExecutableFile(atPath: $0) }) {
                return true
            }
            return hasExecutable("simctl")
        }()

        return DependencyStatus(
            hasAppleSpeech: appleSpeechAvailable,
            hasWhisperCLI: hasExecutable("whisper-cli"),
            hasADB: hasExecutable("adb"),
            hasScrcpy: hasExecutable("scrcpy"),
            hasSimctl: hasSimctl,
            hasIdeviceSyslog: hasExecutable("idevicesyslog"),
            hasIdeviceID: hasExecutable("idevice_id")
        )
    }
}
