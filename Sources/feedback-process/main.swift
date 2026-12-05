import FeedbackCore
import Foundation

func printUsage() {
    let usage = """
    Usage:
      feedback-process <video.mp4> --project <dir> [options]

    Options:
      --project <dir>                 Target project directory (outputs to <dir>/feedback/YYYY-MM-DD_HH-mm-ss/)
      --model <path>                  Path to Whisper GGML model (default: ~/Library/Application Support/FeedbackRecorder/models/ggml-base.en.bin)
      --keep-video                    Do not delete the input video after processing
      --sensitivity <low|medium|high> Visual change sensitivity (default: medium)
      --download-model                Download default ggml-base.en.bin model if missing before processing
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

var videoPath: String?
var projectPath: String?
var modelPath: String?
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
let resolvedModelURL = modelPath.map {
    URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL
} ?? ModelDownloader.defaultModelURL

do {
    if autoDownloadModel && !ModelDownloader.isModelInstalled(at: resolvedModelURL) {
        stderrPrint("[feedback-process] Downloading Whisper model to \(resolvedModelURL.path)...")
        _ = try await ModelDownloader.ensureModelInstalled(at: resolvedModelURL)
    }

    let config = ProcessingConfig(
        videoURL: videoURL,
        projectDirectory: projectURL,
        modelPath: resolvedModelURL,
        keepRawVideo: keepVideo,
        sensitivity: sensitivity
    )

    let processor = SessionProcessor()
    let result = try await processor.process(config: config) { stage in
        switch stage {
        case .extractingAudio:
            stderrPrint("[feedback-process] Extracting 16kHz mono audio...")
        case .transcribing:
            stderrPrint("[feedback-process] Transcribing locally with whisper-cli...")
        case .analyzingFrames(let current, let total):
            stderrPrint("[feedback-process] Analyzing frames for moment \(current)/\(total)...")
        case .writingReport:
            stderrPrint("[feedback-process] Writing FEEDBACK.md, transcript.md, session.json...")
        case .cleaningUp:
            stderrPrint("[feedback-process] Finalizing...")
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
