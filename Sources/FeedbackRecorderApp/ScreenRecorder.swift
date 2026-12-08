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
    /// The recording that failed by itself is still being kept; a new one can start when that is done.
    case stillSavingPrevious
    case notRecording
    case noDisplayAvailable
    /// The app chosen under "Only this app" is not open (or has no window to capture). Nothing was started:
    /// recording the whole screen instead is the user's explicit choice (call again with `onlyAppBundleID: nil`).
    case selectedAppNotRunning(bundleID: String)
    case recordingFailed(String)
    /// The screen was recorded, but the finished recording could not be put together (the recorder did not stop in
    /// time, a sound track could not be saved or labeled, the final file could not be written, or it took too long).
    /// Whatever survived (the video and the separate sound files) is in `recovered`. It must NOT be processed as a
    /// brief: its sound tracks are not verified.
    case finishingFailed(reason: String, recovered: RecoveredRecording)

    /// What was kept, when the recording could not be finished.
    var recoveredRecording: RecoveredRecording? {
        if case .finishingFailed(_, let recovered) = self { return recovered }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A recording is already in progress."
        case .stillSavingPrevious:
            return "ReelBrief is still saving the last recording. Try again in a moment."
        case .notRecording:
            return "No active recording to stop."
        case .noDisplayAvailable:
            return "No shareable display was found. Check Screen Recording permissions in System Settings."
        case .selectedAppNotRunning:
            return "The app you chose to record isn't open. Open it again, or choose what to record."
        case .recordingFailed(let message):
            return "Recording failed: \(message)"
        case .finishingFailed(let reason, let recovered):
            var text = "ReelBrief couldn't finish your recording (\(reason))."
            if let video = recovered.video {
                if recovered.videoMayStillBeWritten {
                    text += " The screen recorder may still be saving the video, so ReelBrief left it at \(video.path)."
                    text += recovered.videoPlayable ? " It plays so far." : " It may be incomplete and might not play."
                } else if recovered.videoPlayable {
                    text += " Your video is saved at \(video.path)."
                } else {
                    text += " Your video is at \(video.path), but it may be incomplete and might not play."
                }
            } else if recovered.audio.isEmpty {
                text += " Nothing could be kept."
            }
            if !recovered.audio.isEmpty {
                let folder = recovered.video?.deletingLastPathComponent()
                if let folder, recovered.audio.allSatisfy({ $0.deletingLastPathComponent() == folder }) {
                    text += " The sound is saved next to it as separate files."
                } else {
                    text += " The sound is saved at \(recovered.audio.map(\.path).joined(separator: " and "))."
                }
            }
            return text
        }
    }
}

/// What `ScreenRecorder.stopRecording()` returns.
struct RecordingStopResult: Sendable {
    let videoURL: URL
    /// Which of the requested sound tracks are in the video (in file order), and which are missing and why.
    /// Every track in the video carries its title ("Microphone", "Computer sound"): a video whose tracks could not
    /// be titled and checked is never returned here, it is kept as a recovery instead.
    let audio: RecordedAudio

    /// For `ProcessingConfig.speechTracks`: which track is the microphone, as the recorder wrote it.
    var speechTracks: SpeechTrackSource { audio.speechTracks }
}

/// Resumes a continuation exactly once, from whichever of several callbacks (a result or a timeout) comes first.
private final class OneShot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?

    init(_ continuation: CheckedContinuation<T, any Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) { take()?.resume(returning: value) }
    func resume(throwing error: any Error) { take()?.resume(throwing: error) }

    private func take() -> CheckedContinuation<T, any Error>? {
        lock.lock()
        defer { lock.unlock() }
        let result = continuation
        continuation = nil
        return result
    }
}

/// Finishes `writer`; `false` when it did not complete within `timeout` seconds (the writer is then cancelled).
private func finishWriting(_ writer: AVAssetWriter, timeout: TimeInterval) async -> Bool {
    let completed = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, any Error>) in
        let once = OneShot(continuation)
        writer.finishWriting { once.resume(returning: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(returning: false) }
    }
    guard completed == true else {
        if writer.status == .writing { writer.cancelWriting() }
        return false
    }
    return writer.status == .completed
}

/// Listens to one capture's recording output and stream. Every callback carries that capture's identity.
private final class RecordingDelegate: NSObject, SCRecordingOutputDelegate, SCStreamDelegate, @unchecked Sendable {
    let captureID: CaptureID
    private let lock = NSLock()
    /// ScreenCaptureKit said the video file is complete.
    private var finished = false
    /// ScreenCaptureKit said the video file failed: it is not writing it any more.
    private var outputFailure: (any Error)?
    /// The stream stopped with an error. The video file may still be being finished.
    private var streamFailure: (any Error)?
    private var failureCallback: (@Sendable (CaptureID, any Error) -> Void)?
    private var startCallback: (@Sendable (CaptureID, Date) -> Void)?

    init(captureID: CaptureID) {
        self.captureID = captureID
    }

    func setCallbacks(
        onUnexpectedFailure: @escaping @Sendable (CaptureID, any Error) -> Void,
        onDidStartRecording: @escaping @Sendable (CaptureID, Date) -> Void
    ) {
        lock.lock()
        failureCallback = onUnexpectedFailure
        startCallback = onDidStartRecording
        lock.unlock()
    }

    /// The failure reported so far, if any.
    var failure: (any Error)? {
        lock.lock()
        defer { lock.unlock() }
        return outputFailure ?? streamFailure
    }

    /// ScreenCaptureKit is done with the video file: it finished it or gave up on it.
    private var isSettled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished || outputFailure != nil
    }

    /// The failure and finished flag, read together under the lock (synchronous: NSLock is unavailable in async code).
    private var finishState: (error: (any Error)?, done: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (outputFailure ?? streamFailure, finished)
    }

    /// Waits until ScreenCaptureKit has finished the video file; fails on an error and after `timeout` seconds.
    func waitForFinish(timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let (error, done) = finishState
            if let error { throw error }
            if done { return }
            guard Date() < deadline else {
                throw ScreenRecorderError.recordingFailed("The screen recorder did not finish saving the video in time.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Gives ScreenCaptureKit up to `timeout` seconds to finish or give up on the video file.
    /// `false` means it did neither: it may still be writing, and the file must not be moved.
    func waitUntilSettled(timeout: TimeInterval, pollEvery interval: Duration = .milliseconds(50)) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isSettled {
            guard Date() < deadline, (try? await Task.sleep(for: interval)) != nil else { return isSettled }
        }
        return true
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        let now = Date()
        lock.lock()
        let callback = startCallback
        lock.unlock()
        callback?(captureID, now)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        lock.lock()
        finished = true
        lock.unlock()
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        lock.lock()
        outputFailure = error
        let callback = failureCallback
        lock.unlock()
        callback?(captureID, error)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.lock()
        streamFailure = error
        let callback = failureCallback
        lock.unlock()
        callback?(captureID, error)
    }
}

/// How one audio file ended.
private enum AudioTrackResult {
    /// No audio ever arrived.
    case empty
    case written(url: URL, firstSampleTime: CMTime)
    /// Audio arrived but the file could not be written; the reason is for the user.
    case failed(String)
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
    /// Why writing stopped, once it did. Audio had arrived by then: this is a failure, not an empty lane.
    private var failureReason: String?

    init(url: URL) {
        self.url = url
        try? FileManager.default.removeItem(at: url)
    }

    /// Called on ScreenCaptureKit's audio queue for every buffer of this stream.
    func append(_ sample: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, failureReason == nil,
              CMSampleBufferGetNumSamples(sample) > 0,
              CMSampleBufferDataIsReady(sample) else { return }
        if writer == nil, let reason = start(with: sample) {
            failureReason = reason
            NSLog("ReelBrief: audio track writer failed to start: \(reason)")
            return
        }
        guard let writer, let input else { return }
        if writer.status == .failed {
            failureReason = writer.error?.localizedDescription ?? "unknown error"
            NSLog("ReelBrief: audio track write failed: \(failureReason ?? "")")
            return
        }
        guard input.isReadyForMoreMediaData else { return }
        if !input.append(sample) {
            failureReason = writer.error?.localizedDescription ?? "unknown error"
            NSLog("ReelBrief: audio track write failed: \(failureReason ?? "")")
        }
    }

    /// Creates the file from the first buffer's format (the two streams differ in rate and channels).
    /// Returns why it could not, `nil` when it is ready. Lock held.
    private func start(with sample: CMSampleBuffer) -> String? {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else {
            return "the audio format is not known"
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: description.mSampleRate,
            AVNumberOfChannelsKey: max(1, min(2, Int(description.mChannelsPerFrame)))
        ]
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { return "the audio file could not be set up" }
            writer.add(input)
            guard writer.startWriting() else {
                return writer.error?.localizedDescription ?? "the audio file could not be started"
            }
            // The file's time 0 is this buffer; the offset to the video is worked out when recording stops
            let start = CMSampleBufferGetPresentationTimeStamp(sample)
            writer.startSession(atSourceTime: start)
            self.writer = writer
            self.input = input
            self.firstSampleTime = start
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private enum Closed {
        case empty
        case failed(String)
        case open(AVAssetWriter, AVAssetWriterInput, CMTime)
    }

    private func close() -> Closed {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        if let failureReason {
            if let writer, writer.status == .writing { writer.cancelWriting() }
            return .failed(failureReason)
        }
        guard let writer, let input, let firstSampleTime else { return .empty }
        return .open(writer, input, firstSampleTime)
    }

    /// Closes the file and says how it ended.
    func finish() async -> AudioTrackResult {
        switch close() {
        case .empty:
            return .empty
        case .failed(let reason):
            return .failed(reason)
        case .open(let writer, let input, let firstSampleTime):
            input.markAsFinished()
            guard await finishWriting(writer, timeout: 30) else {
                let reason = writer.error?.localizedDescription ?? "saving it took too long"
                NSLog("ReelBrief: audio track not saved: \(reason)")
                return .failed(reason)
            }
            return .written(url: url, firstSampleTime: firstSampleTime)
        }
    }
}

/// The audio files closed at the end of a recording.
private struct FinishedAudio {
    let tracks: [AudioTrackMuxer.Track]
    /// One entry per requested lane, in file order (microphone first).
    let outcomes: [(lane: AudioLane, outcome: AudioLaneOutcome)]
    /// The completed audio files, for keeping next to a recovered video.
    let files: [(lane: AudioLane, url: URL)]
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
    func finishAudioTracks() async -> FinishedAudio {
        let start = videoStart
        var tracks: [AudioTrackMuxer.Track] = []
        var outcomes: [(lane: AudioLane, outcome: AudioLaneOutcome)] = []
        var files: [(lane: AudioLane, url: URL)] = []
        for (writer, lane) in [(microphone, AudioLane.microphone), (computerSound, AudioLane.computerSound)] {
            guard let writer else { continue }
            switch await writer.finish() {
            case .empty:
                outcomes.append((lane, .noAudio))
            case .failed(let reason):
                outcomes.append((lane, .failed(reason)))
            case .written(let url, let firstSampleTime):
                var offset = start.map { CMTimeSubtract(firstSampleTime, $0) } ?? .zero
                // The streams share one clock; an offset of many seconds means a stream's timestamps are not on it
                if abs(offset.seconds) > 10 {
                    NSLog("ReelBrief: \(lane.title) starts \(offset.seconds) s from the video; not shifting it")
                    offset = .zero
                }
                tracks.append(AudioTrackMuxer.Track(url: url, title: lane.title, offset: offset))
                outcomes.append((lane, .written))
                files.append((lane, url))
            }
        }
        return FinishedAudio(tracks: tracks, outcomes: outcomes, files: files)
    }

    /// Whether microphone or computer sound is being recorded (and so needs its own track).
    var recordsAudio: Bool { microphone != nil || computerSound != nil }

    /// Whether the screen recorder's own file holds computer sound: its one audio track is then a mix of it and the
    /// microphone, which must never be taken for the voice.
    var rawVideoHasMixedSound: Bool { computerSound != nil }

    private var keptFiles: Set<URL> = []

    /// Files that `removeTemporaryFiles` must leave alone (a recording that could not be finished keeps them).
    func keepTemporaryFiles(_ urls: [URL]) {
        lock.lock()
        keptFiles.formUnion(urls)
        lock.unlock()
    }

    func removeTemporaryFiles() {
        lock.lock()
        let kept = keptFiles
        lock.unlock()
        for writer in [microphone, computerSound] {
            if let url = writer?.url, !kept.contains(url) { try? FileManager.default.removeItem(at: url) }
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
    /// The new file is built beside the original and only takes its place after it has been checked: one video track,
    /// all the audio tracks, about the same length, and every audio track carrying its title. If anything fails the
    /// original is left untouched (and the new file removed). Returns where the finished video is.
    static func replaceAudio(in videoURL: URL, with tracks: [Track]) async throws -> URL {
        let combinedURL = videoURL.deletingLastPathComponent()
            .appendingPathComponent("reelbrief-tracks-\(UUID().uuidString).mp4")
        var keepCombined = false
        defer { if !keepCombined { try? FileManager.default.removeItem(at: combinedURL) } }

        let writer = try AVAssetWriter(outputURL: combinedURL, fileType: .mp4)
        var lanes = [try await makeLane(source: videoURL, mediaType: .video, offset: .zero, writer: writer)]
        for track in tracks {
            lanes.append(try await makeLane(source: track.url, mediaType: .audio, offset: track.offset, writer: writer))
        }
        try await MuxJob(writer: writer, lanes: lanes).run()

        if !tracks.isEmpty {
            // A recording whose tracks cannot be told apart in the file is not a finished recording: other
            // readers would have to guess which track is the voice
            let titles = tracks.map(\.title)
            do {
                try AudioTrackNames.setAudioHandlerNames(titles, in: combinedURL)
            } catch {
                throw ScreenRecorderError.recordingFailed("The sound tracks could not be named: \(error.localizedDescription)")
            }
            guard AudioTrackNames.audioHandlerNames(in: combinedURL) == titles else {
                throw ScreenRecorderError.recordingFailed("The sound tracks could not be named")
            }
        }
        let finished = try RecordingPublisher.publish(combinedURL, replacing: videoURL)
        keepCombined = finished == combinedURL
        // Whatever is at the returned place must be the file that was built, never the old one passed off as it
        let audioTracks = try await AVURLAsset(url: finished).loadTracks(withMediaType: .audio)
        guard audioTracks.count == tracks.count,
              tracks.isEmpty || AudioTrackNames.audioHandlerNames(in: finished) == tracks.map(\.title) else {
            throw ScreenRecorderError.recordingFailed("The finished file could not be put in place")
        }
        return finished
    }

    /// Checks the new file before it takes the place of the original.
    private static func verify(_ combinedURL: URL, against sourceURL: URL, audioTrackCount: Int) async throws {
        let sourceVideo = try await AVURLAsset(url: sourceURL).loadTracks(withMediaType: .video).first
        let sourceSeconds = try await sourceVideo?.load(.timeRange).duration.seconds ?? 0
        let combined = AVURLAsset(url: combinedURL)
        let video = try await combined.loadTracks(withMediaType: .video)
        let audio = try await combined.loadTracks(withMediaType: .audio)
        guard video.count == 1, audio.count == audioTrackCount, let outputVideo = video.first else {
            throw ScreenRecorderError.recordingFailed("The finished file does not have the expected tracks")
        }
        let seconds = try await outputVideo.load(.timeRange).duration.seconds
        guard seconds.isFinite, seconds > 0, seconds >= sourceSeconds * 0.98 - 0.1 else {
            throw ScreenRecorderError.recordingFailed("The finished file is shorter than the recording")
        }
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

    /// A copy that makes no progress for this long is given up on.
    private static let stallLimit: TimeInterval = 30
    /// Writing the end of the file (the index of the tracks) is given this long.
    private static let finishLimit: TimeInterval = 60

    func run() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.copyAll()
                    continuation.resume(returning: ())
                } catch {
                    for lane in self.lanes where lane.reader.status == .reading { lane.reader.cancelReading() }
                    if self.writer.status == .writing { self.writer.cancelWriting() }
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
        var lastProgress = Date()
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
                        throw ScreenRecorderError.recordingFailed(writer.error?.localizedDescription ?? "Could not write a sample")
                    }
                    progressed = true
                }
            }
            if writer.status == .failed {
                throw ScreenRecorderError.recordingFailed(writer.error?.localizedDescription ?? "Could not write the recording")
            }
            if progressed {
                lastProgress = Date()
            } else {
                if Date().timeIntervalSince(lastProgress) > Self.stallLimit {
                    throw ScreenRecorderError.recordingFailed("Putting the sound tracks together stopped making progress.")
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }

        for lane in lanes where lane.reader.status == .failed {
            throw ScreenRecorderError.recordingFailed(lane.reader.error?.localizedDescription ?? "Could not read the recording")
        }
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        guard finished.wait(timeout: .now() + Self.finishLimit) == .success else {
            throw ScreenRecorderError.recordingFailed("Finishing the file took too long.")
        }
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

/// Everything that belongs to one capture. Dropped when that capture is over.
private struct ActiveCapture {
    let id: CaptureID
    let stream: SCStream
    let output: CaptureOutput
    let recordingOutput: SCRecordingOutput
    let delegate: RecordingDelegate
    let outputURL: URL
}

@MainActor
final class ScreenRecorder {
    /// Which capture is current. Callbacks and waits of any other capture are ignored; a new one cannot begin
    /// until the current one is completely over (including the time its recovery takes).
    private var lifecycle = CaptureLifecycle()
    private var capture: ActiveCapture?
    private let liveQueue = DispatchQueue(label: "com.reelbrief.live-analysis", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "com.reelbrief.audio-tracks", qos: .userInitiated)
    /// Set while a capture that failed by itself is being kept. A Stop that arrives meanwhile awaits it.
    private var recoveryTask: Task<ScreenRecorderError, Never>?
    /// A Stop took over reporting the recovery's result, so `onUnexpectedError` must not report it a second time.
    private var recoveryJoined = false

    /// Called when a capture failed by itself and what it recorded has been kept (always a `.finishingFailed`).
    /// Not called when a Stop is waiting for that result: it gets it as its error instead.
    var onUnexpectedError: (@MainActor (any Error) -> Void)?
    /// Called when the first frame is written (more precise start time than when capture was requested).
    var onDidStartRecording: (@MainActor (Date) -> Void)?

    /// Whether a capture is starting, recording, stopping or being recovered (a new one cannot start).
    var isRecording: Bool {
        lifecycle.current != nil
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
        guard let id = lifecycle.begin() else {
            throw lifecycle.isRecovering ? ScreenRecorderError.stillSavingPrevious : ScreenRecorderError.alreadyRecording
        }
        do {
            return try await beginCapture(
                id: id,
                displayID: displayID,
                captureMic: captureMic,
                captureSystemAudio: captureSystemAudio,
                excludedWindowIDs: excludedWindowIDs,
                onlyAppBundleID: onlyAppBundleID,
                liveAnalyzer: liveAnalyzer
            )
        } catch {
            lifecycle.finish(id)
            throw error
        }
    }

    private func beginCapture(
        id: CaptureID,
        displayID: CGDirectDisplayID?,
        captureMic: Bool,
        captureSystemAudio: Bool,
        excludedWindowIDs: Set<CGWindowID>,
        onlyAppBundleID: String?,
        liveAnalyzer: LiveSessionAnalyzer?
    ) async throws -> RecordingStartInfo {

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
        if let bundleID = onlyAppBundleID {
            // Never fall back to the whole display: that would record windows the user did not choose
            guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) else {
                throw ScreenRecorderError.selectedAppNotRunning(bundleID: bundleID)
            }
            // Only this app's windows (including its dialogs and menus); everything else stays black.
            // For `including:` the exceptions are windows of the included apps, so windows of other apps
            // (ReelBrief's own pill) must not be passed: they are left out already, and listing them would bring them in.
            let exceptions = excludedWindows.filter { $0.owningApplication?.processID == app.processID }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: exceptions)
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
        // Never reuse a name: an earlier recording that could not be finished may still be where it was written
        let stampNow = formatter.string(from: Date())
        var outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("reelbrief-recording-\(stampNow).mp4")
        var copy = 2
        while FileManager.default.fileExists(atPath: outputURL.path) {
            outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("reelbrief-recording-\(stampNow)-\(copy).mp4")
            copy += 1
        }

        let recConfig = SCRecordingOutputConfiguration()
        recConfig.outputURL = outputURL
        recConfig.outputFileType = .mp4
        recConfig.videoCodecType = Self.preferredCodec(available: recConfig.availableVideoCodecTypes)

        let recDelegate = RecordingDelegate(captureID: id)
        recDelegate.setCallbacks(
            onUnexpectedFailure: { [weak self] captureID, error in
                Task { @MainActor [weak self] in
                    self?.recoverAfterUnexpectedFailure(captureID, error)
                }
            },
            onDidStartRecording: { [weak self] captureID, date in
                liveAnalyzer?.setRecordingStart(date)
                Task { @MainActor [weak self] in
                    guard let self, self.lifecycle.isCurrent(captureID) else { return }
                    self.onDidStartRecording?(date)
                }
            }
        )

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

        capture = ActiveCapture(
            id: id, stream: captureStream, output: output, recordingOutput: recOutput,
            delegate: recDelegate, outputURL: outputURL
        )
        lifecycle.started(id)
        // A failure reported while the capture was still starting was ignored (it was not recording yet)
        if let early = recDelegate.failure {
            Task { @MainActor [weak self] in self?.recoverAfterUnexpectedFailure(id, early) }
        }

        let displayFrame = Self.screenFrame(for: display.displayID)
            ?? CGRect(x: 0, y: 0, width: Double(display.width), height: Double(display.height))
        return RecordingStartInfo(
            outputURL: outputURL,
            displayFrame: displayFrame,
            videoSize: CGSize(width: pixelWidth, height: pixelHeight),
            onlyAppName: onlyAppName
        )
    }

    func stopRecording() async throws -> RecordingStopResult {
        let id: CaptureID
        switch lifecycle.requestStop() {
        case .refused:
            throw ScreenRecorderError.notRecording
        case .joinRecovery:
            // The capture already failed and is being kept: this Stop gets that result, nothing is stopped twice
            guard let recovery = recoveryTask else { throw ScreenRecorderError.notRecording }
            recoveryJoined = true
            throw await recovery.value
        case .stop(let captureID):
            id = captureID
        }
        guard let active = capture, active.id == id else {
            lifecycle.finish(id)
            throw ScreenRecorderError.notRecording
        }
        let output = active.output
        let outputURL = active.outputURL

        defer {
            finishCapture(active)
        }

        do {
            try await Self.stopCapture(active.stream)
            try await active.delegate.waitForFinish(timeout: 60)
        } catch {
            // The screen recorder is slow or failed, but what was captured is still on disk. Give it a short, bounded
            // chance to finish the video; the sound files are closed either way. Then keep everything where the user
            // can find it (never process it, never delete it); a video the recorder may still be writing is not moved
            let settled = await active.delegate.waitUntilSettled(timeout: 15)
            let finished = await output.finishAudioTracks()
            throw await keepRecording(active, files: finished.files, reason: Self.reason(for: error), videoSettled: settled)
        }

        // ScreenCaptureKit's file holds microphone and computer sound mixed into one track.
        // Swap that for the two separately recorded tracks (microphone first).
        guard output.recordsAudio else {
            return RecordingStopResult(videoURL: outputURL, audio: RecordedAudio(outcomes: []))
        }
        let finished = await output.finishAudioTracks()
        let audio = RecordedAudio(outcomes: finished.outcomes)

        // A sound track that could not be saved is not dropped quietly: the original (with its mixed sound)
        // stays untouched and is handed back to the user
        if let failed = audio.failedLanes.first {
            let what = failed.lane == .microphone ? "the microphone" : "the computer sound"
            throw await keepRecording(active, files: finished.files, reason: "\(what) could not be saved", videoSettled: true)
        }
        do {
            let videoURL = try await AudioTrackMuxer.replaceAudio(in: outputURL, with: finished.tracks)
            // The new file may sit beside the original if it could not take its place; the original is not needed then
            if videoURL != outputURL { try? FileManager.default.removeItem(at: outputURL) }
            return RecordingStopResult(videoURL: videoURL, audio: audio)
        } catch {
            throw await keepRecording(active, files: finished.files, reason: Self.reason(for: error), videoSettled: true)
        }
    }

    private static func reason(for error: any Error) -> String {
        if case ScreenRecorderError.recordingFailed(let message) = error { return message }
        return error.localizedDescription
    }

    /// Keeps the recording that could not be finished (and the sound files saved for it) where the user can find it.
    /// Only files that exist are reported. `videoSettled` says ScreenCaptureKit is done with the video file:
    /// if not, it may still be writing it, so the video stays where it is (the sound files are still kept).
    /// A raw video that holds computer sound has its mixed audio track marked, so the command line never
    /// transcribes it as speech (the microphone is in the separate `Microphone` sound file).
    private func keepRecording(
        _ active: ActiveCapture,
        files: [(lane: AudioLane, url: URL)],
        reason: String,
        videoSettled: Bool
    ) async -> ScreenRecorderError {
        let videoURL = active.outputURL
        let markMixedSound = active.output.rawVideoHasMixedSound
        if videoSettled, markMixedSound {
            do { try AudioTrackNames.markAudioAsMixed(in: videoURL) }
            catch { NSLog("ReelBrief: could not mark the mixed sound of \(videoURL.lastPathComponent): \(error.localizedDescription)") }
        }
        let kept = RecordingRecovery.preserve(
            video: videoURL, audioFiles: files, in: RecordingRecovery.defaultFolder, videoMayStillBeWritten: !videoSettled
        )
        active.output.keepTemporaryFiles(kept.leftBehind)
        var playable = false
        if let video = kept.video {
            playable = await MediaReader.isPlayableVideo(video)
            if !videoSettled, markMixedSound {
                // Marked once the recorder is done with it; before that the file has no track list to read
                let delegate = active.delegate
                Task.detached(priority: .utility) {
                    if await delegate.waitUntilSettled(timeout: 1800, pollEvery: .seconds(1)) {
                        _ = try? AudioTrackNames.markAudioAsMixed(in: video)
                    }
                }
            }
        }
        return .finishingFailed(reason: reason, recovered: kept.with(videoPlayable: playable))
    }

    /// Stops the stream; gives up waiting after 20 seconds.
    private static func stopCapture(_ stream: SCStream) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let once = OneShot(continuation)
            stream.stopCapture { error in
                if let error { once.resume(throwing: error) } else { once.resume(returning: ()) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
                once.resume(throwing: ScreenRecorderError.recordingFailed("The screen recorder did not stop in time."))
            }
        }
    }

    /// The capture `id` died while recording. What was captured is kept like any recording that could not be finished:
    /// the sound files are closed, and the video and sound go to the recovery folder. Nothing is deleted or processed.
    /// Until that is done the capture stays current: Record is refused, and Stop waits for this same result.
    /// A failure that is not for the current recording capture (an earlier capture's, or one a Stop already handles) is ignored.
    private func recoverAfterUnexpectedFailure(_ id: CaptureID, _ error: any Error) {
        guard let active = capture, active.id == id, lifecycle.beginRecovery(id) else { return }
        recoveryJoined = false
        recoveryTask = Task { @MainActor [self] () -> ScreenRecorderError in
            let settled = await active.delegate.waitUntilSettled(timeout: 15)
            let finished = await active.output.finishAudioTracks()
            let failure = await keepRecording(active, files: finished.files, reason: Self.reason(for: error), videoSettled: settled)
            active.output.removeTemporaryFiles()   // not what recovery kept
            // Over: a new recording may start from here on
            capture = nil
            recoveryTask = nil
            lifecycle.finish(id)
            if !recoveryJoined { onUnexpectedError?(failure) }
            return failure
        }
    }

    private func finishCapture(_ active: ActiveCapture) {
        active.output.removeTemporaryFiles()
        if capture?.id == active.id { capture = nil }
        lifecycle.finish(active.id)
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
