import FeedbackCore
import Foundation

func printUsage() {
    let usage = """
    Usage:
      reelbrief-process <video.mp4> --project <dir> [options]
      reelbrief-process --doctor

    Options:
      --doctor                        Check installed local tools and print install commands if missing
      --project <dir>                 Target project folder (saves to <dir>/feedback/YYYY-MM-DD_HH-mm-ss/)
      --model <path>                  Path to Whisper GGML model (default: ~/Library/Application Support/ReelBrief/models/ggml-base.en.bin)
      --audio <path>                  Separate microphone audio file (for phone/simulator recordings)
      --logs <path>                   Synchronized device log file (Android logcat or iOS ndjson)
      --log-format <android|ios>      Device log format (required with --logs)
      --start-epoch <sec>             Recording start Unix epoch timestamp (anchors device logs)
      --source <label>                Source label (e.g. "Desktop", "Android · Pixel 8")
      --keep-video                    Keep the raw recording instead of deleting it
      --sensitivity <low|medium|high> Visual change sensitivity (default: medium)
      --download-model                Download default ggml-base.en.bin model if missing
      -h, --help                      Show this help message
    """
    fputs(usage + "\n", stderr)
}

func stderrPrint(_ message: String) {
    fputs(message + "\n", stderr)
}

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args.contains("-h") || args.contains("--help") {
    printUsage()
    exit(args.isEmpty ? 2 : 0)
}

if args.contains("--doctor") {
    let status = DependencyChecker.check()
    func mark(_ ok: Bool) -> String { ok ? "OK" : "MISSING" }
    print("ReelBrief Doctor (macOS)")
    print("------------------------")
    print("Feedback & + Video modes:")
    print("  ffmpeg:      \(mark(status.hasFFmpeg))")
    print("  ffprobe:     \(mark(status.hasFFprobe))")
    print("  whisper-cli: \(mark(status.hasWhisperCLI))")
    print("  model:       \(ModelDownloader.isModelInstalled() ? "OK (\(ModelDownloader.resolveModelURL().path))" : "Not downloaded yet (auto-downloads on first run)")")
    print("")
    print("Mobile modes (optional):")
    print("  adb:         \(mark(status.hasADB))")
    print("  scrcpy:      \(mark(status.hasScrcpy))")
    print("  simctl:      \(mark(status.hasSimctl))")
    print("")
    if status.isFeedbackReady {
        print("Status: Ready for Feedback, + Video, and Video Only modes.")
    } else {
        print("Status: Missing tools for Feedback mode (\(status.missingFeedbackPackages.joined(separator: ", "))).")
        print("Note: Video Only mode still works without these tools.")
        if let cmd = status.brewInstallCommand {
            print("")
            print("Install command:")
            print("  \(cmd)")
        }
        if let prompt = status.aiInstallPrompt {
            print("")
            print("Or paste this to your AI coding agent:")
            print("  \(prompt)")
        }
    }
    if !status.isAndroidReady {
        print("")
        print("Optional Android install:")
        print("  brew install \(status.missingAndroidPackages.joined(separator: " "))")
    }
    exit(status.isFeedbackReady ? 0 : 1)
}

var videoPath: String?
var projectPath: String?
var modelPath: String?
var audioPath: String?
var logsPath: String?
var logPlatform: DeviceLogPlatform?
var startEpoch: Double?
var sourceLabel: String?
var keepVideo = false
var sensitivity: DiffSensitivity = .medium
var autoDownloadModel = false

var i = 0
while i < args.count {
    let arg = args[i]
    switch arg {
    case "--project":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --project requires a directory path")
            exit(2)
        }
        projectPath = args[i]
    case "--model":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --model requires a file path")
            exit(2)
        }
        modelPath = args[i]
    case "--audio":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --audio requires a file path")
            exit(2)
        }
        audioPath = args[i]
    case "--logs":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --logs requires a file path")
            exit(2)
        }
        logsPath = args[i]
    case "--log-format":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --log-format requires 'android' or 'ios'")
            exit(2)
        }
        switch args[i].lowercased() {
        case "android", "androidlogcat", "logcat":
            logPlatform = .androidLogcat
        case "ios", "iosndjson", "ndjson":
            logPlatform = .iosNdjson
        default:
            stderrPrint("Error: --log-format must be 'android' or 'ios'")
            exit(2)
        }
    case "--start-epoch":
        i += 1
        guard i < args.count, let parsed = Double(args[i]) else {
            stderrPrint("Error: --start-epoch requires a numeric Unix timestamp")
            exit(2)
        }
        startEpoch = parsed
    case "--source":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --source requires a label")
            exit(2)
        }
        sourceLabel = args[i]
    case "--keep-video":
        keepVideo = true
    case "--download-model":
        autoDownloadModel = true
    case "--sensitivity":
        i += 1
        guard i < args.count, let parsed = DiffSensitivity(rawValue: args[i].lowercased()) else {
            stderrPrint("Error: --sensitivity must be one of: low, medium, high")
            exit(2)
        }
        sensitivity = parsed
    default:
        if arg.hasPrefix("-") {
            stderrPrint("Error: Unknown option '\(arg)'")
            printUsage()
            exit(2)
        } else if videoPath == nil {
            videoPath = arg
        } else {
            stderrPrint("Error: Unexpected positional argument '\(arg)'")
            exit(2)
        }
    }
    i += 1
}

guard let videoPath else {
    stderrPrint("Error: Missing required <video.mp4> path")
    printUsage()
    exit(2)
}

guard let projectPath else {
    stderrPrint("Error: Missing required --project <dir>")
    printUsage()
    exit(2)
}

let videoURL = URL(fileURLWithPath: (videoPath as NSString).expandingTildeInPath).standardizedFileURL
let projectURL = URL(fileURLWithPath: (projectPath as NSString).expandingTildeInPath).standardizedFileURL
let explicitModelURL = modelPath.map {
    URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL
}
let separateAudioURL = audioPath.map {
    URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL
}
let deviceLogURL = logsPath.map {
    URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL
}

do {
    let resolvedModelURL: URL
    if autoDownloadModel && !ModelDownloader.isModelInstalled(at: explicitModelURL ?? ModelDownloader.defaultModelURL) {
        let target = explicitModelURL ?? ModelDownloader.defaultModelURL
        stderrPrint("[reelbrief-process] Downloading Whisper model to \(target.path)...")
        resolvedModelURL = try await ModelDownloader.ensureModelInstalled(at: target)
    } else {
        resolvedModelURL = ModelDownloader.resolveModelURL(preferred: explicitModelURL)
    }

    let config = ProcessingConfig(
        videoURL: videoURL,
        projectDirectory: projectURL,
        modelPath: resolvedModelURL,
        keepRawVideo: keepVideo,
        sensitivity: sensitivity,
        separateAudioURL: separateAudioURL,
        deviceLogURL: deviceLogURL,
        deviceLogPlatform: logPlatform,
        recordingStartEpoch: startEpoch,
        sourceLabel: sourceLabel
    )

    let processor = SessionProcessor()
    let result = try await processor.process(config: config) { stage in
        switch stage {
        case .extractingAudio:
            stderrPrint("[reelbrief-process] Extracting 16kHz mono audio...")
        case .transcribing:
            stderrPrint("[reelbrief-process] Transcribing locally with whisper-cli...")
        case .analyzingFrames(let current, let total):
            stderrPrint("[reelbrief-process] Analyzing frames for moment \(current)/\(total)...")
        case .writingReport:
            stderrPrint("[reelbrief-process] Writing FEEDBACK.md, transcript.md, session.json...")
        case .cleaningUp:
            stderrPrint("[reelbrief-process] Finalizing...")
        }
    }

    print("Session ID: \(result.metadata.sessionId)")
    print("Moments: \(result.metadata.momentCount) (\(result.metadata.visualChangeCount) visual changes)")
    print("Report: \(result.feedbackMarkdownURL.path)")
    print("Latest: \(result.latestSymlinkURL.path)")
} catch {
    stderrPrint("Error: \(error.localizedDescription)")
    exit(1)
}
