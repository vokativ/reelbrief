import Foundation

public struct DependencyStatus: Sendable, Equatable {
    public let hasFFmpeg: Bool
    public let hasFFprobe: Bool
    public let hasWhisperCLI: Bool
    public let hasADB: Bool
    public let hasScrcpy: Bool
    public let hasSimctl: Bool

    public init(
        hasFFmpeg: Bool,
        hasFFprobe: Bool,
        hasWhisperCLI: Bool,
        hasADB: Bool,
        hasScrcpy: Bool,
        hasSimctl: Bool
    ) {
        self.hasFFmpeg = hasFFmpeg
        self.hasFFprobe = hasFFprobe
        self.hasWhisperCLI = hasWhisperCLI
        self.hasADB = hasADB
        self.hasScrcpy = hasScrcpy
        self.hasSimctl = hasSimctl
    }

    /// Homebrew packages missing for Desktop / Mobile Feedback modes (`ffmpeg` provides both `ffmpeg` and `ffprobe`).
    public var missingFeedbackPackages: [String] {
        var missing: [String] = []
        if !hasFFmpeg || !hasFFprobe {
            missing.append("ffmpeg")
        }
        if !hasWhisperCLI {
            missing.append("whisper-cpp")
        }
        return missing
    }

    public var isFeedbackReady: Bool {
        missingFeedbackPackages.isEmpty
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
        Please install the missing macOS tools for ReelBrief (\(missingList)) by running `\(command)`. If Homebrew is not installed yet, install Homebrew first. Then verify `ffmpeg`, `ffprobe`, and `whisper-cli` work on my Mac and let me know when ready.
        """
    }
}

public struct DependencyChecker: Sendable {
    public static func defaultSearchDirectories() -> [String] {
        let home = NSHomeDirectory()
        var dirs: [String] = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/Library/Android/sdk/platform-tools",
            "/usr/bin"
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for entry in pathEnv.split(separator: ":").map(String.init) where !entry.isEmpty {
                if !dirs.contains(entry) {
                    dirs.append(entry)
                }
            }
        }
        return dirs
    }

    /// Fast (<1ms) pure-filesystem check across standard macOS Homebrew, Android SDK, and PATH directories.
    public static func check() -> DependencyStatus {
        check(searchDirectories: defaultSearchDirectories(), xcrunPath: "/usr/bin/xcrun")
    }

    /// Testable variant accepting explicit search directories and xcrun path.
    public static func check(
        searchDirectories: [String],
        xcrunPath: String = "/usr/bin/xcrun"
    ) -> DependencyStatus {
        let fm = FileManager.default
        func hasExecutable(_ name: String) -> Bool {
            for dir in searchDirectories {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: candidate) {
                    return true
                }
            }
            return false
        }

        // simctl ships with Xcode / Command Line Tools via /usr/bin/xcrun + Xcode.app or active developer dir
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
            hasFFmpeg: hasExecutable("ffmpeg"),
            hasFFprobe: hasExecutable("ffprobe"),
            hasWhisperCLI: hasExecutable("whisper-cli"),
            hasADB: hasExecutable("adb"),
            hasScrcpy: hasExecutable("scrcpy"),
            hasSimctl: hasSimctl
        )
    }
}
