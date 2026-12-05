import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

struct DisplayOption: Sendable, Equatable {
    let displayID: CGDirectDisplayID
    let width: Int
    let height: Int
    let label: String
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

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {}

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

@MainActor
final class ScreenRecorder {
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var delegate: RecordingDelegate?
    private var currentOutputURL: URL?

    var onUnexpectedError: (@MainActor (any Error) -> Void)?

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

    func startRecording(
        displayID: CGDirectDisplayID?,
        captureMic: Bool,
        captureSystemAudio: Bool,
        excludedWindowIDs: Set<CGWindowID> = []
    ) async throws -> URL {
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
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        let config = SCStreamConfiguration()
        config.capturesAudio = captureSystemAudio
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = captureMic
        config.microphoneCaptureDeviceID = nil
        config.showsCursor = true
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
        recConfig.videoCodecType = .h264

        let recDelegate = RecordingDelegate()
        recDelegate.onUnexpectedFailure = { [weak self] error in
            Task { @MainActor [weak self] in
                self?.cleanupState()
                self?.onUnexpectedError?(error)
            }
        }

        let recOutput = SCRecordingOutput(configuration: recConfig, delegate: recDelegate)
        let captureStream = SCStream(filter: filter, configuration: config, delegate: recDelegate)
        try captureStream.addRecordingOutput(recOutput)
        try await captureStream.startCapture()

        self.stream = captureStream
        self.recordingOutput = recOutput
        self.delegate = recDelegate
        self.currentOutputURL = outputURL

        return outputURL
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
        recordingOutput = nil
        delegate = nil
        currentOutputURL = nil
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
