import AppKit
import AVFoundation
import CoreMedia
import FeedbackCore
import Foundation
import ScreenCaptureKit

struct DisplayOption: Sendable, Equatable {
    let displayID: CGDirectDisplayID
    let width: Int
    let height: Int
    let label: String
}

/// What the app needs to line up clicks with the recorded video.
struct RecordingStartInfo: Sendable {
    let outputURL: URL
    /// The recorded display in global AppKit coordinates (points, bottom-left origin).
    let displayFrame: CGRect
    /// Video size in pixels.
    let videoSize: CGSize
    /// Name of the single app being recorded, if any.
    let onlyAppName: String?
}

enum ScreenRecorderError: LocalizedError {
    case alreadyRecording
    case notRecording
    case noDisplayAvailable
    case recordingFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A recording is already in progress."
        case .notRecording:
            return "No active recording to stop."
        case .noDisplayAvailable:
            return "No shareable display was found. Check Screen Recording permissions in System Settings."
        case .recordingFailed(let message):
            return "Recording failed: \(message)"
        }
    }
}

private final class RecordingDelegate: NSObject, SCRecordingOutputDelegate, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var failureError: (any Error)?
    private var finishContinuation: CheckedContinuation<Void, any Error>?

    var onUnexpectedFailure: (@Sendable (any Error) -> Void)?
    var onDidStartRecording: (@Sendable (Date) -> Void)?

    func waitForFinish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            lock.lock()
            if let error = failureError {
                lock.unlock()
                continuation.resume(throwing: error)
                return
            }
            if finished {
                lock.unlock()
                continuation.resume(returning: ())
                return
            }
            finishContinuation = continuation
            lock.unlock()
        }
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        let now = Date()
        lock.lock()
        let callback = onDidStartRecording
        lock.unlock()
        callback?(now)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        lock.lock()
        finished = true
        let cont = finishContinuation
        finishContinuation = nil
        lock.unlock()
        cont?.resume(returning: ())
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        handleFailure(error)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        handleFailure(error)
    }

    private func handleFailure(_ error: any Error) {
        lock.lock()
        failureError = error
        let cont = finishContinuation
        finishContinuation = nil
        let callback = onUnexpectedFailure
        lock.unlock()

        if let cont {
            cont.resume(throwing: error)
        } else {
            callback?(error)
        }
    }
}

/// Hands live screen frames and microphone audio to the analyzer (on ScreenCaptureKit's queue).
private final class LiveAnalysisOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let analyzer: LiveSessionAnalyzer
    init(analyzer: LiveSessionAnalyzer) { self.analyzer = analyzer }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            // Only frames with new pixels (ScreenCaptureKit also sends "nothing changed" frames)
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: raw) == .complete else { return }
            analyzer.appendVideo(sampleBuffer)
        case .microphone:
            analyzer.appendMicrophone(sampleBuffer)
        default:
            break
        }
    }
}

@MainActor
final class ScreenRecorder {
    private var stream: SCStream?
    private var liveOutput: LiveAnalysisOutput?
    private let liveQueue = DispatchQueue(label: "com.reelbrief.live-analysis", qos: .userInitiated)
    private var recordingOutput: SCRecordingOutput?
    private var delegate: RecordingDelegate?
    private var currentOutputURL: URL?

    var onUnexpectedError: (@MainActor (any Error) -> Void)?
    /// Called when the first frame is written (more precise start time than when capture was requested).
    var onDidStartRecording: (@MainActor (Date) -> Void)?

    var isRecording: Bool {
        stream != nil
    }

    func listDisplays() async throws -> [DisplayOption] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screenNames = Self.displayNamesByID()
        return content.displays.enumerated().map { index, display in
            let name = screenNames[display.displayID] ?? "Display \(index + 1)"
            let label = "\(name) (\(display.width)×\(display.height))"
            return DisplayOption(
                displayID: display.displayID,
                width: display.width,
                height: display.height,
                label: label
            )
        }
    }

    /// Apps that can be recorded on their own ("Only this app").
    func listRecordableApps() async throws -> [(bundleID: String, name: String)] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var apps: [(String, String)] = []
        for window in content.windows where window.windowLayer == 0 && window.frame.width > 80 && window.frame.height > 60 {
            guard let app = window.owningApplication, !app.bundleIdentifier.isEmpty,
                  app.bundleIdentifier != ownID, seen.insert(app.bundleIdentifier).inserted else { continue }
            apps.append((app.bundleIdentifier, app.applicationName))
        }
        return apps.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    func startRecording(
        displayID: CGDirectDisplayID?,
        captureMic: Bool,
        captureSystemAudio: Bool,
        excludedWindowIDs: Set<CGWindowID> = [],
        onlyAppBundleID: String? = nil,
        liveAnalyzer: LiveSessionAnalyzer? = nil
    ) async throws -> RecordingStartInfo {
        guard stream == nil else {
            throw ScreenRecorderError.alreadyRecording
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = Self.resolveDisplay(preferredID: displayID, in: content.displays) else {
            throw ScreenRecorderError.noDisplayAvailable
        }

        let scale = Self.backingScaleFactor(for: display.displayID)
        let pixelWidth = max(2, (Int(Double(display.width) * scale) / 2) * 2)
        let pixelHeight = max(2, (Int(Double(display.height) * scale) / 2) * 2)

        let excludedWindows = content.windows.filter { excludedWindowIDs.contains($0.windowID) }
        let filter: SCContentFilter
        var onlyAppName: String?
        if let bundleID = onlyAppBundleID,
           let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) {
            // Only this app's windows (including its dialogs and menus); everything else stays black
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: excludedWindows)
            onlyAppName = app.applicationName
        } else {
            filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        }
        let config = SCStreamConfiguration()
        config.capturesAudio = captureSystemAudio
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = captureMic
        config.microphoneCaptureDeviceID = nil
        config.showsCursor = true
        // Draw a ring where the user clicks, so clicks are visible in kept videos too
        config.showMouseClicks = true
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let filename = "reelbrief-recording-\(formatter.string(from: Date())).mp4"
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: outputURL)

        let recConfig = SCRecordingOutputConfiguration()
        recConfig.outputURL = outputURL
        recConfig.outputFileType = .mp4
        recConfig.videoCodecType = Self.preferredCodec(available: recConfig.availableVideoCodecTypes)

        let recDelegate = RecordingDelegate()
        recDelegate.onDidStartRecording = { [weak self] date in
            liveAnalyzer?.setRecordingStart(date)
            Task { @MainActor [weak self] in
                self?.onDidStartRecording?(date)
            }
        }
        recDelegate.onUnexpectedFailure = { [weak self] error in
            Task { @MainActor [weak self] in
                self?.cleanupState()
                self?.onUnexpectedError?(error)
            }
        }

        let recOutput = SCRecordingOutput(configuration: recConfig, delegate: recDelegate)
        let captureStream = SCStream(filter: filter, configuration: config, delegate: recDelegate)
        try captureStream.addRecordingOutput(recOutput)
        // Optional: analyse while recording. If this can't be added, everything is done afterwards as before.
        if let liveAnalyzer {
            let live = LiveAnalysisOutput(analyzer: liveAnalyzer)
            do {
                try captureStream.addStreamOutput(live, type: .screen, sampleHandlerQueue: liveQueue)
                if captureMic {
                    try captureStream.addStreamOutput(live, type: .microphone, sampleHandlerQueue: liveQueue)
                }
                self.liveOutput = live
            } catch {
                try? captureStream.removeStreamOutput(live, type: .screen)
            }
        }
        try await captureStream.startCapture()

        self.stream = captureStream
        self.recordingOutput = recOutput
        self.delegate = recDelegate
        self.currentOutputURL = outputURL

        let displayFrame = Self.screenFrame(for: display.displayID)
            ?? CGRect(x: 0, y: 0, width: Double(display.width), height: Double(display.height))
        return RecordingStartInfo(
            outputURL: outputURL,
            displayFrame: displayFrame,
            videoSize: CGSize(width: pixelWidth, height: pixelHeight),
            onlyAppName: onlyAppName
        )
    }

    func stopRecording() async throws -> URL {
        guard let captureStream = stream,
              let recDelegate = delegate,
              let outputURL = currentOutputURL else {
            throw ScreenRecorderError.notRecording
        }

        defer {
            cleanupState()
        }

        try await captureStream.stopCapture()
        try await recDelegate.waitForFinish()
        return outputURL
    }

    private func cleanupState() {
        stream = nil
        liveOutput = nil
        recordingOutput = nil
        delegate = nil
        currentOutputURL = nil
    }

    /// Default: the smallest format this Mac's hardware encoder can record — AV1 once a Mac offers it
    /// (none do yet: Apple silicon decodes AV1 but has no AV1 encoder), else HEVC, else H.264.
    /// `videoCodec = "h264"` (Settings → "Most compatible video") forces H.264.
    static func preferredCodec(available: [AVVideoCodecType]) -> AVVideoCodecType {
        if UserDefaults.standard.string(forKey: "videoCodec") == "h264" { return .h264 }
        if let av1 = available.first(where: { $0.rawValue == "av01" }) { return av1 }
        if available.contains(.hevc) { return .hevc }
        return .h264
    }

    private static func resolveDisplay(
        preferredID: CGDirectDisplayID?,
        in displays: [SCDisplay]
    ) -> SCDisplay? {
        if let preferredID,
           let matched = displays.first(where: { $0.displayID == preferredID }) {
            return matched
        }
        return displays.first
    }

    private static func screenFrame(for displayID: CGDirectDisplayID) -> CGRect? {
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == displayID {
                return screen.frame
            }
        }
        return nil
    }

    private static func backingScaleFactor(for displayID: CGDirectDisplayID) -> Double {
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == displayID {
                return Double(screen.backingScaleFactor)
            }
        }
        return 2.0
    }

    private static func displayNamesByID() -> [CGDirectDisplayID: String] {
        var map: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                map[CGDirectDisplayID(num.uint32Value)] = screen.localizedName
            }
        }
        return map
    }
}
