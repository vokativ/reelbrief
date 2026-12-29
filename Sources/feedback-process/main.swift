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
      --events <path>                 events.json with flags / clicks recorded by the app
      --engine <auto|apple|whisper>   Speech engine (default: auto = Apple built-in on macOS 26+, else Whisper)
      --language <id>                 Spoken language, e.g. en-US, de-DE, sr-RS (default: the Mac's language)
      --model <path>                  Whisper GGML model (only for --engine whisper / older macOS)
      --audio <path>                  Separate microphone audio file (for phone/simulator recordings, or the Microphone.m4a
                                      kept with a recording that could not be finished: its video's mixed sound is never transcribed)
      --logs <path>                   Synchronized device log file (Android logcat or iOS ndjson)
      --log-format <android|ios>      Device log format (required with --logs)
      --start-epoch <sec>             Recording start Unix epoch timestamp (anchors device logs)
      --source <label>                Source label (e.g. "Desktop", "Android · Pixel 8")
      --keep-video                    Keep the raw recording instead of deleting it
      --sensitivity <low|medium|high> Visual change sensitivity (default: medium)
      --download-model                Download English speech files (~149 MB) to transcribe your voice on this Mac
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
    print("Video, audio & screenshots: OK (built into macOS)")
    print("Speech-to-text:")
    print("  Apple built-in (macOS 26+): \(status.hasAppleSpeech ? "OK" : "not available on this macOS")")
    print("  whisper-cli (fallback):     \(status.hasWhisperCLI ? "OK" : "not installed")")
    if status.hasWhisperCLI {
        print("  Whisper model:              \(ModelDownloader.isModelInstalled() ? "OK (\(ModelDownloader.resolveModelURL().path))" : "not downloaded yet (downloads on first use)")")
        print("  Silence detector (optional, better word timing): \(ModelDownloader.isVADModelInstalled() ? "OK (\(ModelDownloader.defaultVADModelURL.path))" : "not downloaded yet (downloads on first use)")")
    }
    print("")
    print("Mobile modes (optional):")
    print("  adb:         \(mark(status.hasADB))")
    print("  scrcpy:      \(mark(status.hasScrcpy))")
    print("  simctl:      \(mark(status.hasSimctl))")
    print("")
    if status.isFeedbackReady {
        print("Status: Ready for all desktop modes (\(status.speechEngineDescription)).")
    } else {
        print("Status: Feedback mode needs a speech engine. Video Only mode works now.")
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
var eventsPath: String?
var engine: TranscriptionEngine = .automatic
var language: String?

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
    case "--events":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --events requires a file path")
            exit(2)
        }
        eventsPath = args[i]
    case "--engine":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --engine requires auto, apple, or whisper")
            exit(2)
        }
        switch args[i].lowercased() {
        case "auto", "automatic": engine = .automatic
        case "apple": engine = .apple
        case "whisper": engine = .whisper
        default:
            stderrPrint("Error: --engine must be auto, apple, or whisper")
            exit(2)
        }
    case "--language":
        i += 1
        guard i < args.count else {
            stderrPrint("Error: --language requires an identifier like en-US")
            exit(2)
        }
        language = args[i]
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
    var resolvedModelURL: URL? = explicitModelURL
    let appleOK = await SpeechTranscription.appleSupports(languageIdentifier: language)
    let needsWhisper = engine == .whisper || (engine == .automatic && !appleOK)
    if needsWhisper && autoDownloadModel && !ModelDownloader.isModelInstalled(at: explicitModelURL ?? ModelDownloader.defaultModelURL) {
        let target = explicitModelURL ?? ModelDownloader.defaultModelURL
        stderrPrint("[reelbrief-process] Downloading Whisper model to \(target.path)...")
        resolvedModelURL = try await ModelDownloader.ensureModelInstalled(at: target)
    } else if needsWhisper && autoDownloadModel && !ModelDownloader.isVADModelInstalled() {
        stderrPrint("[reelbrief-process] Downloading silence detector to \(ModelDownloader.defaultVADModelURL.path)...")
        await ModelDownloader.ensureVADModelInstalled()
    }

    let eventLog = try eventsPath.map {
        try RecordingEventLog.load(from: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath))
    }

    var config = ProcessingConfig(
        videoURL: videoURL,
        projectDirectory: projectURL,
        modelPath: resolvedModelURL,
        keepRawVideo: keepVideo,
        sensitivity: sensitivity,
        engine: engine,
        languageIdentifier: language,
        separateAudioURL: separateAudioURL,
        deviceLogURL: deviceLogURL,
        deviceLogPlatform: logPlatform,
        recordingStartEpoch: startEpoch,
        sourceLabel: sourceLabel,
        eventLog: eventLog
    )
    // A video handed to the command line was not necessarily recorded by ReelBrief: labeled microphone,
    // else the first track that is not computer sound (the app itself never guesses). A track marked
    // "Computer sound" or "Mixed sound" is never the voice: the raw video of a recording that could not be
    // finished holds microphone and computer sound mixed in one track, and is marked so.
    // A video in a "ReelBrief Recovered" folder is the raw file of a recording that could not be finished: its one
    // track may hold computer sound, so only a track titled exactly "Microphone" may be transcribed (the separate
    // `Microphone.m4a` is passed with --audio, and keeps the normal rules).
    config.speechTracks = RecordingRecovery.speechSource(forInput: videoURL)
    if separateAudioURL == nil, RecordingRecovery.isRecoveredFolder(of: videoURL),
       await MediaReader.speechAudio(in: videoURL, source: config.speechTracks) != .available {
        print("This recovered video's sound is not used for speech. To use your voice, pass the recovered Microphone.m4a with --audio.")
    }

    let processor = SessionProcessor()
    let result = try await processor.process(config: config) { stage in
        switch stage {
        case .preparingSpeech:
            stderrPrint("[reelbrief-process] Preparing speech recognition (one-time download by macOS)...")
        case .extractingAudio:
            stderrPrint("[reelbrief-process] Reading recording...")
        case .transcribing:
            stderrPrint("[reelbrief-process] Transcribing on this Mac...")
        case .scanningVideo:
            stderrPrint("[reelbrief-process] Scanning video for screen changes...")
        case .analyzingFrames(let current, let total):
            stderrPrint("[reelbrief-process] Screenshots for note \(current)/\(total)...")
        case .writingReport:
            stderrPrint("[reelbrief-process] Writing FEEDBACK.md, transcript.md, session.json...")
        case .cleaningUp:
            stderrPrint("[reelbrief-process] Finishing...")
        }
    }

    let meta = result.metadata
    print("Session ID: \(meta.sessionId)")
    print("Notes: \(meta.activeNotes.count) (\(meta.flaggedCount) flagged) · Images: \(meta.imageCount)")
    print("Speech: \(meta.transcriptionEngine ?? "none (no audio)")")
    print("Report: \(result.feedbackMarkdownURL.path)")
    print("Latest: \(result.latestSymlinkURL.path)")
} catch {
    stderrPrint("Error: \(error.localizedDescription)")
    exit(1)
}
