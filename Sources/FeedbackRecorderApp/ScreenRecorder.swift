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

/// One audio stream (microphone or computer sound) written to its own AAC file while recording.
/// ScreenCaptureKit's own recording mixes the two into a single track, so each one is kept here instead.
private final class AudioTrackWriter: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var firstSampleTime: CMTime?
    private var closed = false
    private var failed = false

    init(url: URL) {
        self.url = url
        try? FileManager.default.removeItem(at: url)
    }

    /// Called on ScreenCaptureKit's audio queue for every buffer of this stream.
    func append(_ sample: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, !failed,
              CMSampleBufferGetNumSamples(sample) > 0,
              CMSampleBufferDataIsReady(sample) else { return }
        if writer == nil, !start(with: sample) {
            failed = true
            return
        }
        guard let writer, let input, input.isReadyForMoreMediaData else { return }
        if !input.append(sample) {
            failed = true
            NSLog("ReelBrief: audio track write failed: \(writer.error?.localizedDescription ?? "unknown error")")
        }
    }

    /// Creates the file from the first buffer's format (the two streams differ in rate and channels). Lock held.
    private func start(with sample: CMSampleBuffer) -> Bool {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return false }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: description.mSampleRate,
            AVNumberOfChannelsKey: max(1, min(2, Int(description.mChannelsPerFrame)))
        ]
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { return false }
            writer.add(input)
            guard writer.startWriting() else {
                NSLog("ReelBrief: audio track writer failed to start: \(writer.error?.localizedDescription ?? "unknown error")")
                return false
            }
            // The file's time 0 is this buffer; the offset to the video is worked out when recording stops
            let start = CMSampleBufferGetPresentationTimeStamp(sample)
            writer.startSession(atSourceTime: start)
            self.writer = writer
            self.input = input
            self.firstSampleTime = start
            return true
        } catch {
            NSLog("ReelBrief: audio track writer failed: \(error.localizedDescription)")
            return false
        }
    }

    private func close() -> (AVAssetWriter, AVAssetWriterInput, CMTime)? {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        guard !failed, let writer, let input, let firstSampleTime else { return nil }
        return (writer, input, firstSampleTime)
    }

    /// Closes the file. `nil` when no audio arrived or the file could not be written.
    func finish() async -> (url: URL, firstSampleTime: CMTime)? {
        guard let (writer, input, firstSampleTime) = close() else { return nil }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            NSLog("ReelBrief: audio track not saved: \(writer.error?.localizedDescription ?? "unknown error")")
            return nil
        }
        return (url, firstSampleTime)
    }
}

/// Receives what the stream delivers besides the video file ScreenCaptureKit records itself:
/// microphone and computer sound go to separate files, and screen frames and microphone audio
/// go to the live analyzer (on ScreenCaptureKit's queues).
private final class CaptureOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let analyzer: LiveSessionAnalyzer?
    let microphone: AudioTrackWriter?
    let computerSound: AudioTrackWriter?
    private let lock = NSLock()
    private var firstFrameTime: CMTime?

    init(analyzer: LiveSessionAnalyzer?, microphone: AudioTrackWriter?, computerSound: AudioTrackWriter?) {
        self.analyzer = analyzer
        self.microphone = microphone
        self.computerSound = computerSound
    }

    /// When the first screen frame arrived: time 0 of the recorded video.
    private var videoStart: CMTime? {
        lock.lock()
        defer { lock.unlock() }
        return firstFrameTime
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            // Only frames with new pixels (ScreenCaptureKit also sends "nothing changed" frames)
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: raw) == .complete else { return }
            lock.lock()
            if firstFrameTime == nil { firstFrameTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer) }
            lock.unlock()
            analyzer?.appendVideo(sampleBuffer)
        case .microphone:
            microphone?.append(sampleBuffer)
            analyzer?.appendMicrophone(sampleBuffer)
        case .audio:
            computerSound?.append(sampleBuffer)
        default:
            break
        }
    }

    /// Closes the audio files. Microphone first, so it is the first audio track of the recording.
    func finishAudioTracks() async -> [AudioTrackMuxer.Track] {
        let start = videoStart
        var tracks: [AudioTrackMuxer.Track] = []
        for (writer, title) in [(microphone, AudioTrackNames.microphone), (computerSound, AudioTrackNames.computerSound)] {
            guard let writer, let done = await writer.finish() else { continue }
            var offset = start.map { CMTimeSubtract(done.firstSampleTime, $0) } ?? .zero
            // The streams share one clock; an offset of many seconds means a stream's timestamps are not on it
            if abs(offset.seconds) > 10 {
                NSLog("ReelBrief: \(title) starts \(offset.seconds) s from the video; not shifting it")
                offset = .zero
            }
            tracks.append(AudioTrackMuxer.Track(url: done.url, title: title, offset: offset))
        }
        return tracks
    }

    /// Whether microphone or computer sound is being recorded (and so needs its own track).
    var recordsAudio: Bool { microphone != nil || computerSound != nil }

    func removeTemporaryFiles() {
        for writer in [microphone, computerSound] {
            if let url = writer?.url { try? FileManager.default.removeItem(at: url) }
        }
    }
}

/// Builds the finished recording: ScreenCaptureKit's video, plus the microphone and computer sound as
/// two separate audio tracks (microphone first, never mixed), named in the file so readers can tell them apart.
private enum AudioTrackMuxer {
    struct Track: Sendable {
        let url: URL
        let title: String
        /// Where the track's first sample sits on the video's timeline.
        let offset: CMTime
    }

    /// Replaces the audio of `videoURL` (ScreenCaptureKit's mixed track) with `tracks`. Video is copied, not re-encoded.
    static func replaceAudio(in videoURL: URL, with tracks: [Track]) async throws {
        let combinedURL = videoURL.deletingLastPathComponent()
            .appendingPathComponent("reelbrief-tracks-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: combinedURL) }

        let writer = try AVAssetWriter(outputURL: combinedURL, fileType: .mp4)
        var lanes = [try await makeLane(source: videoURL, mediaType: .video, offset: .zero, writer: writer)]
        for track in tracks {
            lanes.append(try await makeLane(source: track.url, mediaType: .audio, offset: track.offset, writer: writer))
        }
        try await MuxJob(writer: writer, lanes: lanes).run()

        if !tracks.isEmpty {
            do {
                try AudioTrackNames.setAudioHandlerNames(tracks.map(\.title), in: combinedURL)
            } catch {
                // The order (microphone first) still tells the tracks apart
                NSLog("ReelBrief: could not name the audio tracks: \(error.localizedDescription)")
            }
        }
        _ = try FileManager.default.replaceItemAt(videoURL, withItemAt: combinedURL)
    }

    private static func makeLane(source: URL, mediaType: AVMediaType, offset: CMTime, writer: AVAssetWriter) async throws -> MuxLane {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: mediaType).first else {
            throw ScreenRecorderError.recordingFailed("\(source.lastPathComponent) has no \(mediaType.rawValue) track")
        }
        let formats = try await track.load(.formatDescriptions)
        let reader = try AVAssetReader(asset: asset)
        // nil settings: samples are passed on as they are, nothing is decoded or re-encoded
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw ScreenRecorderError.recordingFailed("Cannot read \(source.lastPathComponent)")
        }
        reader.add(output)

        let input = AVAssetWriterInput(mediaType: mediaType, outputSettings: nil, sourceFormatHint: formats.first)
        input.expectsMediaDataInRealTime = false
        if mediaType == .video {
            input.transform = try await track.load(.preferredTransform)
        }
        guard writer.canAdd(input) else {
            throw ScreenRecorderError.recordingFailed("Cannot write the \(mediaType.rawValue) track")
        }
        writer.add(input)
        return MuxLane(reader: reader, output: output, input: input, offset: offset)
    }
}

private final class MuxLane: @unchecked Sendable {
    let reader: AVAssetReader
    let output: AVAssetReaderTrackOutput
    let input: AVAssetWriterInput
    let offset: CMTime

    init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput, offset: CMTime) {
        self.reader = reader
        self.output = output
        self.input = input
        self.offset = offset
    }
}

/// Copies every lane's samples into one file, taking turns so the tracks stay interleaved.
private final class MuxJob: @unchecked Sendable {
    private let writer: AVAssetWriter
    private let lanes: [MuxLane]

    init(writer: AVAssetWriter, lanes: [MuxLane]) {
        self.writer = writer
        self.lanes = lanes
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.copyAll()
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func copyAll() throws {
        for lane in lanes where !lane.reader.startReading() {
            throw ScreenRecorderError.recordingFailed(lane.reader.error?.localizedDescription ?? "Could not read the recording")
        }
        guard writer.startWriting() else {
            throw ScreenRecorderError.recordingFailed(writer.error?.localizedDescription ?? "Could not write the recording")
        }
        writer.startSession(atSourceTime: .zero)

        var pending = Array(lanes.indices)
        while !pending.isEmpty {
            var progressed = false
            for index in pending.reversed() {
                let lane = lanes[index]
                while lane.input.isReadyForMoreMediaData {
                    guard let sample = lane.output.copyNextSampleBuffer() else {
                        lane.input.markAsFinished()
                        pending.removeAll { $0 == index }
                        progressed = true
                        break
                    }
                    guard let shifted = Self.shifted(sample, by: lane.offset), lane.input.append(shifted) else {
                        let message = writer.error?.localizedDescription ?? "Could not write a sample"
                        writer.cancelWriting()
                        throw ScreenRecorderError.recordingFailed(message)
                    }
                    progressed = true
                }
            }
            if writer.status == .failed {
                throw ScreenRecorderError.recordingFailed(writer.error?.localizedDescription ?? "Could not write the recording")
            }
            if !progressed { Thread.sleep(forTimeInterval: 0.005) }
        }

        for lane in lanes where lane.reader.status == .failed {
            writer.cancelWriting()
            throw ScreenRecorderError.recordingFailed(lane.reader.error?.localizedDescription ?? "Could not read the recording")
        }
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        guard writer.status == .completed else {
            throw ScreenRecorderError.recordingFailed(writer.error?.localizedDescription ?? "Could not finish the recording")
        }
    }

    /// The sample moved later on the timeline by `offset` (the sample itself when there is nothing to move).
    private static func shifted(_ sample: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        if offset == .zero { return sample }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return sample }
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(
            sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count
        ) == noErr else { return nil }
        for index in 0..<count {
            timing[index].presentationTimeStamp = CMTimeAdd(timing[index].presentationTimeStamp, offset)
            if timing[index].decodeTimeStamp.isValid {
                timing[index].decodeTimeStamp = CMTimeAdd(timing[index].decodeTimeStamp, offset)
            }
        }
        var shifted: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sample,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timing,
            sampleBufferOut: &shifted
        ) == noErr else { return nil }
        return shifted
    }
}

@MainActor
final class ScreenRecorder {
    private var stream: SCStream?
    private var captureOutput: CaptureOutput?
    private let liveQueue = DispatchQueue(label: "com.reelbrief.live-analysis", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "com.reelbrief.audio-tracks", qos: .userInitiated)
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
        // The microphone and computer sound are written to their own files (never mixed), screen frames
        // and microphone audio also go to the live analyzer. If the analyzer can't keep up, it is done afterwards as before.
        let stamp = formatter.string(from: Date())
        let microphoneWriter = captureMic
            ? AudioTrackWriter(url: FileManager.default.temporaryDirectory.appendingPathComponent("reelbrief-microphone-\(stamp)-\(UUID().uuidString).m4a"))
            : nil
        let computerSoundWriter = captureSystemAudio
            ? AudioTrackWriter(url: FileManager.default.temporaryDirectory.appendingPathComponent("reelbrief-computer-sound-\(stamp)-\(UUID().uuidString).m4a"))
            : nil
        let output = CaptureOutput(analyzer: liveAnalyzer, microphone: microphoneWriter, computerSound: computerSoundWriter)
        do {
            try captureStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: liveQueue)
            if captureMic {
                try captureStream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: audioQueue)
            }
            if captureSystemAudio {
                try captureStream.addStreamOutput(output, type: .audio, sampleHandlerQueue: audioQueue)
            }
        } catch {
            output.removeTemporaryFiles()
            throw error
        }
        do {
            try await captureStream.startCapture()
        } catch {
            output.removeTemporaryFiles()
            throw error
        }

        self.stream = captureStream
        self.captureOutput = output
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

        // ScreenCaptureKit's file holds microphone and computer sound mixed into one track.
        // Swap that for the two separately recorded tracks (microphone first).
        if let output = captureOutput, output.recordsAudio {
            let tracks = await output.finishAudioTracks()
            do {
                try await AudioTrackMuxer.replaceAudio(in: outputURL, with: tracks)
            } catch {
                throw ScreenRecorderError.recordingFailed(error.localizedDescription)
            }
        }
        return outputURL
    }

    private func cleanupState() {
        captureOutput?.removeTemporaryFiles()
        stream = nil
        captureOutput = nil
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
