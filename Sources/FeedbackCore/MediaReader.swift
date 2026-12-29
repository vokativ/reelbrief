import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// Reads recordings with Apple's built-in AVFoundation, so no ffmpeg is needed on macOS.
public enum MediaReader {

    // MARK: - Duration & Size

    public static func duration(of url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            let seconds = duration.seconds
            guard seconds.isFinite, seconds >= 0 else {
                throw FeedbackError.mediaFailed("Invalid duration in \(url.lastPathComponent)")
            }
            return seconds
        } catch let error as FeedbackError {
            throw error
        } catch {
            throw FeedbackError.mediaFailed(error.localizedDescription)
        }
    }

    /// Pixel size of the first video track (after its preferred transform).
    public static func videoSize(of url: URL) async throws -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    /// Whether a file has audio that may be transcribed, told apart from a file that could not be read at all.
    public enum SpeechAudio: Sendable, Equatable {
        /// The voice track chosen by `source` (see `SpeechTrackSource`) is there.
        case available
        /// The file was read and has no track that may be transcribed (no audio, or only computer sound).
        case noMicrophone
        /// The file's tracks could not be read (a damaged or unfinished file, a disk error): this says nothing
        /// about the microphone.
        case unreadable(String)
    }

    /// Looks for the voice track of the file chosen by `source`. A recording with only computer sound has none.
    public static func speechAudio(in url: URL, source: SpeechTrackSource = .importedFile) async -> SpeechAudio {
        let asset = AVURLAsset(url: url)
        let tracks: [AVAssetTrack]
        do {
            guard try await asset.load(.isReadable) else { return .unreadable("the file could not be opened") }
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            return .unreadable(error.localizedDescription)
        }
        guard !tracks.isEmpty else { return .noMicrophone }
        return speechTrackIndex(names: audioTrackNames(of: url, trackCount: tracks.count), source: source) != nil
            ? .available : .noMicrophone
    }

    /// Whether the file has audio that can be transcribed (`speechAudio(in:source:)`); unreadable counts as no.
    public static func hasSpeechAudio(_ url: URL, source: SpeechTrackSource = .importedFile) async -> Bool {
        await speechAudio(in: url, source: source) == .available
    }

    /// Whether the file plays as a video: AVFoundation loads a video track and the length is more than zero.
    /// A file that was cut off (the track list is written last), audio-only, or empty is not.
    public static func isPlayableVideo(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        do {
            guard try await asset.loadTracks(withMediaType: .video).first != nil else { return false }
            let seconds = try await asset.load(.duration).seconds
            return seconds.isFinite && seconds > 0
        } catch {
            return false
        }
    }

    // MARK: - Audio

    /// Which audio track holds the voice in a file that was not written by the recorder (an imported video,
    /// a phone-mode WAV): the track named `Microphone` wins; otherwise the first track that is not named
    /// `Computer sound` or `Mixed sound` (a file with one unnamed track uses that one). `nil` when nothing qualifies.
    /// Computer sound is never transcribed, and neither is a track the recorder marked as microphone and computer
    /// sound together (the raw video of a recording that could not be finished). This guesses for unlabeled
    /// files, so it is NOT used for ReelBrief's own captures: those go through `speechTrackIndex(names:source:)`
    /// with what the recorder knows.
    public static func speechTrackIndex(names: [String?]) -> Int? {
        let normalized = names.map { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if let index = normalized.firstIndex(of: AudioTrackNames.microphone.lowercased()) { return index }
        let notVoice: Set<String> = [AudioTrackNames.computerSound.lowercased(), AudioTrackNames.mixedSound.lowercased()]
        return normalized.firstIndex { !notVoice.contains($0 ?? "") }
    }

    /// Which audio track holds the voice, for the given way of knowing (`SpeechTrackSource`).
    /// `names` are the tracks' handler names in file order (`nil` = unnamed). `nil` result = nothing may be transcribed.
    public static func speechTrackIndex(names: [String?], source: SpeechTrackSource) -> Int? {
        let microphone = AudioTrackNames.microphone.lowercased()
        let normalized = names.map { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        switch source {
        case .importedFile:
            return speechTrackIndex(names: names)
        case .labeledMicrophone:
            return normalized.firstIndex(of: microphone)
        case .recordedLanes(let lanes):
            // The file must hold exactly the tracks the recorder wrote, or its order tells nothing
            guard lanes.count == names.count, let index = lanes.firstIndex(of: .microphone) else { return nil }
            // A label contradicts the recorder only when it is the title of a *different* lane (computer sound where
            // the recorder wrote the microphone). Empty and generic names ("Core Media Audio", "SoundHandler": whatever
            // the encoder wrote) say nothing, so the recorder's own lane order decides.
            for (lane, label) in zip(lanes, normalized) {
                guard let label, let named = AudioLane.allCases.first(where: { $0.title.lowercased() == label }) else { continue }
                if named != lane { return nil }
            }
            return index
        }
    }

    /// Names of the audio tracks in file order (`nil` = unnamed). Only MP4/MOV files carry them.
    private static func audioTrackNames(of url: URL, trackCount: Int) -> [String?] {
        let names = url.isFileURL ? AudioTrackNames.audioHandlerNames(in: url) : []
        guard names.count == trackCount else { return Array(repeating: nil, count: trackCount) }
        return names.map { $0.isEmpty ? nil : $0 }
    }

    /// How many silent frames to write before a buffer that starts at `pts` seconds (asset time), when
    /// `writtenFrames` frames are already in the output. Decoder timestamps jitter by a frame or two, so only
    /// real gaps (over 10 ms) are filled; overlaps and timestamps that make no sense are ignored.
    static func silenceFrames(before pts: Double, writtenFrames: Int64, sampleRate: Double) -> Int64 {
        guard pts.isFinite, pts > 0, pts < 86_400 else { return 0 }
        let gap = (pts * sampleRate).rounded() - Double(writtenFrames)
        guard gap > sampleRate * 0.01 else { return 0 }
        return Int64(gap)
    }

    /// Decodes the voice track of `url` into a 16 kHz mono 16-bit WAV (what Whisper expects), keeping its
    /// timeline: audio that starts late, or has gaps, is preceded by silence so word times match the video.
    /// Computer sound is not read, so videos, music and calls that played during recording are not transcribed.
    /// `source` says how the voice track is found; the default only suits imported files.
    public static func extractAudioWAV(
        from url: URL,
        to wavURL: URL,
        sampleRate: Double = 16_000,
        source: SpeechTrackSource = .importedFile
    ) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw FeedbackError.mediaFailed("The recording has no audio. Was the microphone on?")
        }
        guard let index = speechTrackIndex(names: audioTrackNames(of: url, trackCount: audioTracks.count), source: source) else {
            throw FeedbackError.mediaFailed("The recording has no microphone audio. Was the microphone on?")
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw FeedbackError.mediaFailed(error.localizedDescription)
        }

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: audioTracks[index], outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw FeedbackError.mediaFailed("Cannot read audio from \(url.lastPathComponent)")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw FeedbackError.mediaFailed(reader.error?.localizedDescription ?? "Audio reader failed to start")
        }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw FeedbackError.mediaFailed("Could not create audio format")
        }

        try? FileManager.default.removeItem(at: wavURL)
        let file = try AVAudioFile(
            forWriting: wavURL,
            settings: format.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        var writtenFrames: Int64 = 0
        func writeSilence(_ frames: Int64) throws {
            var remaining = frames
            let chunk = AVAudioFrameCount(max(1, min(Int64(sampleRate), remaining)))
            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                  let data = silence.int16ChannelData?[0] else { return }
            data.update(repeating: 0, count: Int(chunk))
            while remaining > 0 {
                silence.frameLength = AVAudioFrameCount(min(Int64(chunk), remaining))
                try file.write(from: silence)
                remaining -= Int64(silence.frameLength)
            }
            writtenFrames += frames
        }

        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let frameCount = AVAudioFrameCount(length / 2)
            guard frameCount > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
                  let dest = buffer.int16ChannelData?[0] else { continue }
            let status = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: Int(frameCount) * 2, destination: dest)
            guard status == kCMBlockBufferNoErr else { continue }
            // Where this buffer sits on the recording's timeline (time 0 = the video's first frame)
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if pts.isNumeric {
                let gap = silenceFrames(before: pts.seconds, writtenFrames: writtenFrames, sampleRate: sampleRate)
                if gap > 0 { try writeSilence(gap) }
            }
            buffer.frameLength = frameCount
            try file.write(from: buffer)
            writtenFrames += Int64(frameCount)
        }

        if reader.status == .failed {
            throw FeedbackError.mediaFailed(reader.error?.localizedDescription ?? "Audio decode failed")
        }
    }

    // MARK: - Frames

    /// Reusable frame extractor that parses the video asset once across multiple calls.
    public final class FrameExtractor {
        private let generator: AVAssetImageGenerator
        private static let tightTolerance = CMTime(value: 1, timescale: 60)

        public init(url: URL) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = Self.tightTolerance
            generator.requestedTimeToleranceAfter = Self.tightTolerance
            self.generator = generator
        }

        public func frames(at times: [Double]) async throws -> [Double: CGImage] {
            guard !times.isEmpty else { return [:] }
            var result: [Double: CGImage] = [:]
            result.reserveCapacity(times.count)
            for t in times {
                let time = CMTime(seconds: max(0, t), preferredTimescale: 600)
                do {
                    let (image, _) = try await generator.image(at: time)
                    result[t] = image
                } catch {
                    // Retry with loose tolerance (e.g. right at the end of the file), then always restore.
                    generator.requestedTimeToleranceBefore = .positiveInfinity
                    generator.requestedTimeToleranceAfter = .positiveInfinity
                    defer {
                        generator.requestedTimeToleranceBefore = Self.tightTolerance
                        generator.requestedTimeToleranceAfter = Self.tightTolerance
                    }
                    if let (image, _) = try? await generator.image(at: time) {
                        result[t] = image
                    }
                }
            }
            return result
        }
    }

    public static func makeFrameExtractor(for url: URL) -> FrameExtractor {
        FrameExtractor(url: url)
    }

    /// Grabs exact full-resolution frames at the given times (seconds).
    public static func frames(from url: URL, at times: [Double]) async throws -> [Double: CGImage] {
        guard !times.isEmpty else { return [:] }
        return try await FrameExtractor(url: url).frames(at: times)
    }

    public static func frame(from url: URL, at time: Double) async throws -> CGImage {
        guard let image = try await frames(from: url, at: [time])[time] else {
            throw FeedbackError.mediaFailed("Could not read a frame at \(String(format: "%.2f", time))s")
        }
        return image
    }

    // MARK: - Fast Luma Scan

    /// Decodes the video once, in order, and keeps a small grayscale thumbnail every `interval` seconds.
    /// Reads the luma (Y) plane directly, so it is fast even for 4K/5K recordings.
    public static func scanLuma(
        from url: URL,
        interval: Double,
        width: Int = LumaFrame.defaultWidth,
        height: Int = LumaFrame.defaultHeight,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> [LumaFrame] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw FeedbackError.mediaFailed("The recording has no video track")
        }
        let totalDuration = (try? await asset.load(.duration).seconds) ?? 0

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw FeedbackError.mediaFailed(error.localizedDescription)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw FeedbackError.mediaFailed("Cannot decode video track")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw FeedbackError.mediaFailed(reader.error?.localizedDescription ?? "Video reader failed to start")
        }

        // Fixed time grid (0, interval, 2*interval, ...). Each slot holds the frame that was on screen at that
        // moment, i.e. the last decoded frame with pts <= slot time. Screen recordings have a variable frame
        // rate (ScreenCaptureKit only emits frames when something changes), so slots can repeat a frame.
        var frames: [LumaFrame] = []
        var nextSlot = 0.0
        var previousSample: CMSampleBuffer?
        var previousPixels: LumaFrame?

        func pixels(of sample: CMSampleBuffer) -> LumaFrame? {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return nil }
            return downsample(pixelBuffer, width: width, height: height)
        }

        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard pts.isFinite, CMSampleBufferGetImageBuffer(sample) != nil else { continue }

            if nextSlot < pts - 1e-6 {
                // Slots before this frame show the previous frame (decode it lazily, only when needed)
                if previousPixels == nil, let previousSample {
                    previousPixels = pixels(of: previousSample)
                }
                let fill = previousPixels ?? pixels(of: sample)
                if let fill {
                    while nextSlot < pts - 1e-6 {
                        frames.append(fill.withTime(nextSlot))
                        nextSlot += interval
                    }
                }
                if totalDuration > 0 {
                    onProgress?(min(1.0, pts / totalDuration))
                }
            }
            previousSample = sample
            previousPixels = nil
        }

        if reader.status == .failed {
            throw FeedbackError.mediaFailed(reader.error?.localizedDescription ?? "Video decode failed")
        }

        // Remaining slots up to the end of the recording show the last frame
        if let previousSample, let last = pixels(of: previousSample) {
            let end = max(totalDuration, nextSlot)
            while nextSlot <= end - 0.05 || frames.isEmpty {
                frames.append(last.withTime(nextSlot))
                nextSlot += interval
            }
        }
        return frames
    }

    /// Box-averages the Y (brightness) plane and the CbCr (color) plane of a 420 bi-planar buffer
    /// down to `width` x `height`.
    static func downsample(_ buffer: CVPixelBuffer, width: Int, height: Int) -> LumaFrame {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        var luma = [UInt8](repeating: 0, count: width * height)
        guard CVPixelBufferIsPlanar(buffer), CVPixelBufferGetPlaneCount(buffer) >= 2,
              let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else {
            return LumaFrame(timeSec: 0, width: width, height: height, pixels: luma)
        }
        var chroma = [UInt8](repeating: 0, count: width * height)

        let srcW = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let srcH = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let cW = CVPixelBufferGetWidthOfPlane(buffer, 1)
        let cH = CVPixelBufferGetHeightOfPlane(buffer, 1)
        let cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        guard srcW > 0, srcH > 0, cW > 0, cH > 0 else {
            return LumaFrame(timeSec: 0, width: width, height: height, pixels: luma, chroma: chroma)
        }
        let ySrc = yBase.assumingMemoryBound(to: UInt8.self)
        let cSrc = cBase.assumingMemoryBound(to: UInt8.self)

        // Sample a 4x4 grid inside each destination cell (fast and smooth enough for change detection)
        let taps = 4
        let n = taps * taps

        // Precompute horizontal sample indices once per frame instead of dividing inside the inner loop.
        var sxTable = [Int](repeating: 0, count: width * taps)
        var cxTable = [Int](repeating: 0, count: width * taps)
        for dx in 0..<width {
            let x0 = dx * srcW / width
            let x1 = max(x0 + 1, (dx + 1) * srcW / width)
            let span = x1 - x0
            let base = dx * taps
            for tx in 0..<taps {
                let sx = min(srcW - 1, x0 + span * tx / taps)
                sxTable[base + tx] = sx
                cxTable[base + tx] = min(cW - 1, sx * cW / srcW) * 2
            }
        }

        luma.withUnsafeMutableBufferPointer { lumaPtr in
            chroma.withUnsafeMutableBufferPointer { chromaPtr in
                sxTable.withUnsafeBufferPointer { sxPtr in
                    cxTable.withUnsafeBufferPointer { cxPtr in
                        for dy in 0..<height {
                            let y0 = dy * srcH / height
                            let y1 = max(y0 + 1, (dy + 1) * srcH / height)
                            let ySpan = y1 - y0
                            let sy0 = min(srcH - 1, y0)
                            let sy1 = min(srcH - 1, y0 + ySpan / 4)
                            let sy2 = min(srcH - 1, y0 + (ySpan * 2) / 4)
                            let sy3 = min(srcH - 1, y0 + (ySpan * 3) / 4)

                            let yRow0 = ySrc + sy0 * yStride
                            let yRow1 = ySrc + sy1 * yStride
                            let yRow2 = ySrc + sy2 * yStride
                            let yRow3 = ySrc + sy3 * yStride

                            let cRow0 = cSrc + min(cH - 1, sy0 * cH / srcH) * cStride
                            let cRow1 = cSrc + min(cH - 1, sy1 * cH / srcH) * cStride
                            let cRow2 = cSrc + min(cH - 1, sy2 * cH / srcH) * cStride
                            let cRow3 = cSrc + min(cH - 1, sy3 * cH / srcH) * cStride

                            let dstRow = dy * width
                            for dx in 0..<width {
                                let base = dx * taps
                                let sx0 = sxPtr[base]
                                let sx1 = sxPtr[base + 1]
                                let sx2 = sxPtr[base + 2]
                                let sx3 = sxPtr[base + 3]

                                let ySum =
                                    Int(yRow0[sx0]) + Int(yRow0[sx1]) + Int(yRow0[sx2]) + Int(yRow0[sx3]) +
                                    Int(yRow1[sx0]) + Int(yRow1[sx1]) + Int(yRow1[sx2]) + Int(yRow1[sx3]) +
                                    Int(yRow2[sx0]) + Int(yRow2[sx1]) + Int(yRow2[sx2]) + Int(yRow2[sx3]) +
                                    Int(yRow3[sx0]) + Int(yRow3[sx1]) + Int(yRow3[sx2]) + Int(yRow3[sx3])

                                let cx0 = cxPtr[base]
                                let cx1 = cxPtr[base + 1]
                                let cx2 = cxPtr[base + 2]
                                let cx3 = cxPtr[base + 3]

                                let cSum =
                                    abs(Int(cRow0[cx0]) - 128) + abs(Int(cRow0[cx0 + 1]) - 128) +
                                    abs(Int(cRow0[cx1]) - 128) + abs(Int(cRow0[cx1 + 1]) - 128) +
                                    abs(Int(cRow0[cx2]) - 128) + abs(Int(cRow0[cx2 + 1]) - 128) +
                                    abs(Int(cRow0[cx3]) - 128) + abs(Int(cRow0[cx3 + 1]) - 128) +
                                    abs(Int(cRow1[cx0]) - 128) + abs(Int(cRow1[cx0 + 1]) - 128) +
                                    abs(Int(cRow1[cx1]) - 128) + abs(Int(cRow1[cx1 + 1]) - 128) +
                                    abs(Int(cRow1[cx2]) - 128) + abs(Int(cRow1[cx2 + 1]) - 128) +
                                    abs(Int(cRow1[cx3]) - 128) + abs(Int(cRow1[cx3 + 1]) - 128) +
                                    abs(Int(cRow2[cx0]) - 128) + abs(Int(cRow2[cx0 + 1]) - 128) +
                                    abs(Int(cRow2[cx1]) - 128) + abs(Int(cRow2[cx1 + 1]) - 128) +
                                    abs(Int(cRow2[cx2]) - 128) + abs(Int(cRow2[cx2 + 1]) - 128) +
                                    abs(Int(cRow2[cx3]) - 128) + abs(Int(cRow2[cx3 + 1]) - 128) +
                                    abs(Int(cRow3[cx0]) - 128) + abs(Int(cRow3[cx0 + 1]) - 128) +
                                    abs(Int(cRow3[cx1]) - 128) + abs(Int(cRow3[cx1 + 1]) - 128) +
                                    abs(Int(cRow3[cx2]) - 128) + abs(Int(cRow3[cx2 + 1]) - 128) +
                                    abs(Int(cRow3[cx3]) - 128) + abs(Int(cRow3[cx3 + 1]) - 128)

                                lumaPtr[dstRow + dx] = UInt8(ySum / n)
                                chromaPtr[dstRow + dx] = UInt8(min(255, cSum / n))
                            }
                        }
                    }
                }
            }
        }
        return LumaFrame(timeSec: 0, width: width, height: height, pixels: luma, chroma: chroma)
    }
}

/// A small thumbnail of the screen at one moment (brightness + colorfulness).
public struct LumaFrame: Sendable, Equatable {
    public static let defaultWidth = 160
    public static let defaultHeight = 90

    public let timeSec: Double
    public let width: Int
    public let height: Int
    /// Brightness (luma), 0...255.
    public let pixels: [UInt8]
    /// How colorful each pixel is (0 = gray). Catches changes that keep brightness but change color,
    /// e.g. a gray button turning blue, or a pale yellow banner on a light gray page.
    public let chroma: [UInt8]?

    public init(timeSec: Double, width: Int, height: Int, pixels: [UInt8], chroma: [UInt8]? = nil) {
        self.timeSec = timeSec
        self.width = width
        self.height = height
        self.pixels = pixels
        self.chroma = chroma
    }

    func withTime(_ time: Double) -> LumaFrame {
        LumaFrame(timeSec: time, width: width, height: height, pixels: pixels, chroma: chroma)
    }
}

/// One of the two audio streams the recorder keeps as separate tracks.
public enum AudioLane: String, Sendable, Equatable, CaseIterable {
    case microphone
    case computerSound

    /// The track's title in the file (see `AudioTrackNames`).
    public var title: String {
        switch self {
        case .microphone: return AudioTrackNames.microphone
        case .computerSound: return AudioTrackNames.computerSound
        }
    }
}

/// How the voice track of a recording is identified. Never guesses for ReelBrief's own captures.
public enum SpeechTrackSource: Sendable, Equatable {
    /// Only a track labeled `Microphone` counts. An unlabeled file has no voice track.
    case labeledMicrophone
    /// The recorder knows what it wrote: the file's audio tracks are exactly these lanes, in this order. Missing or
    /// generic track names don't matter; a track titled as a different lane rejects the file. Without a microphone
    /// lane, nothing is transcribed.
    case recordedLanes([AudioLane])
    /// A file ReelBrief did not write (command-line import, phone-mode WAV): the labeled microphone,
    /// else the first track that is not computer sound.
    case importedFile
}

/// What became of one requested audio lane when the recording stopped.
public enum AudioLaneOutcome: Sendable, Equatable {
    /// Its track was saved.
    case written
    /// Nothing arrived for it (e.g. no permission, or the device was silent): there is no track.
    case noAudio
    /// Audio arrived but could not be saved (encoder or disk error).
    case failed(String)
}

/// A requested lane that is not in the finished recording.
public struct MissingAudioLane: Sendable, Equatable {
    public let lane: AudioLane
    public let outcome: AudioLaneOutcome
}

/// Which of the requested audio lanes are in the finished recording, in file order.
public struct RecordedAudio: Sendable, Equatable {
    /// Lanes that have a track, in the order the tracks are in the file.
    public let lanes: [AudioLane]
    /// Requested lanes without a track, and why.
    public let missing: [MissingAudioLane]

    /// `outcomes` are the requested lanes in the order their tracks belong in the file (microphone first).
    public init(outcomes: [(lane: AudioLane, outcome: AudioLaneOutcome)]) {
        lanes = outcomes.filter { $0.outcome == .written }.map { $0.lane }
        missing = outcomes.filter { $0.outcome != .written }.map { MissingAudioLane(lane: $0.lane, outcome: $0.outcome) }
    }

    /// Lanes whose audio arrived but could not be saved.
    public var failedLanes: [MissingAudioLane] {
        missing.filter { if case .failed = $0.outcome { return true } else { return false } }
    }

    /// Whether a microphone track was asked for (it is in the recording, or it is among the missing lanes).
    public var requestedMicrophone: Bool {
        lanes.contains(.microphone) || missing.contains { $0.lane == .microphone }
    }

    /// What to give `ProcessingConfig.speechTracks`: the recorder's own knowledge of which track is the voice.
    public var speechTracks: SpeechTrackSource { .recordedLanes(lanes) }

    /// Plain-language note about requested sound that is not in the recording; `nil` when nothing is missing.
    public var missingNotice: String? {
        guard !missing.isEmpty else { return nil }
        let parts = missing.map { entry -> String in
            let what = entry.lane == .microphone ? "microphone" : "computer sound"
            if case .failed = entry.outcome { return "the \(what) could not be saved" }
            return "no \(what) was picked up"
        }
        let text = parts.joined(separator: " and ")
        return text.prefix(1).uppercased() + text.dropFirst() + "."
    }
}


/// The file operations that finishing and recovering a recording need. Tests make them fail on purpose.
public protocol RecordingFileOperations: Sendable {
    func exists(_ url: URL) -> Bool
    func createDirectory(_ url: URL) throws
    func move(_ from: URL, to: URL) throws
    /// Puts `finished` in the place of `original` in one atomic step (both are in the same folder): at every moment
    /// `original` is either the old file or the finished one, never missing. Throws and changes nothing when it cannot.
    func replace(_ original: URL, with finished: URL) throws
    /// Creates an empty file at `url` (fails if it cannot).
    func createEmptyFile(_ url: URL) throws
}

public extension RecordingFileOperations {
    func createEmptyFile(_ url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            throw FeedbackError.mediaFailed("Could not create \(url.lastPathComponent)")
        }
    }
}

/// The real disk.
public struct DiskFileOperations: RecordingFileOperations {
    public init() {}
    public func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    public func createDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    public func move(_ from: URL, to: URL) throws { try FileManager.default.moveItem(at: from, to: to) }
    /// `rename(2)`: replaces the destination atomically, on the same volume.
    public func replace(_ original: URL, with finished: URL) throws {
        guard rename(finished.path, original.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

/// What survives of a recording that could not be finished. Every URL here was checked to exist.
public struct RecoveredRecording: Sendable, Equatable {
    /// The video, `nil` when no video file survived.
    public let video: URL?
    /// The separate sound files that survive, wherever they are now.
    public let audio: [URL]
    /// The sound files that could not be moved and are still where they were written.
    public let leftBehind: [URL]
    /// Whether `video` loads as a video with a length (`MediaReader.isPlayableVideo`). Anything else is partial data.
    public let videoPlayable: Bool
    /// The screen recorder may still be writing `video` (it did not report that it was done), so ReelBrief left it
    /// where it was written instead of moving it.
    public let videoMayStillBeWritten: Bool

    public init(
        video: URL?, audio: [URL], leftBehind: [URL],
        videoPlayable: Bool = false, videoMayStillBeWritten: Bool = false
    ) {
        self.video = video
        self.audio = audio
        self.leftBehind = leftBehind
        self.videoPlayable = videoPlayable
        self.videoMayStillBeWritten = videoMayStillBeWritten
    }

    /// The same recovery, with the result of looking at the video.
    public func with(videoPlayable: Bool) -> RecoveredRecording {
        RecoveredRecording(
            video: video, audio: audio, leftBehind: leftBehind,
            videoPlayable: videoPlayable, videoMayStillBeWritten: videoMayStillBeWritten
        )
    }

    /// Everything the user should be shown: the video, then the sound files.
    public var locations: [URL] { (video.map { [$0] } ?? []) + audio }

    /// "Saved, Not Finished" is only for a video that plays. Partial data or sound alone is not called a saved recording.
    public var notificationTitle: String {
        if locations.isEmpty { return "Recording Not Saved" }
        if video == nil { return "Only the Sound Was Saved" }
        return videoPlayable ? "Recording Saved, Not Finished" : "Recording May Be Incomplete"
    }

    /// One line for the menu.
    public var summary: String {
        if locations.isEmpty { return "Recording lost" }
        if video == nil { return "Only the sound was kept" }
        return videoPlayable ? "Recording kept, not finished" : "Recording kept, may be incomplete"
    }
}

/// Keeps a recording that could not be finished where the user can find it.
public enum RecordingRecovery {
    /// `~/Movies/ReelBrief Recovered` (the temporary folder if there is no Movies folder).
    public static var defaultFolder: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return movies.appendingPathComponent("ReelBrief Recovered", isDirectory: true)
    }

    /// An empty file in every folder recovery creates, written before anything is moved in. A video in a folder with
    /// it is a recovered raw recording: its sound is never guessed to be speech (see `speechSource(forInput:)`).
    public static let markerName = ".reelbrief-recovered"

    /// Whether `video` sits in a folder that recovery created.
    public static func isRecoveredFolder(of video: URL) -> Bool {
        FileManager.default.fileExists(atPath: video.deletingLastPathComponent().appendingPathComponent(markerName).path)
    }

    /// How the command line finds the voice in `video`: only a track titled `Microphone` inside a recovered folder
    /// (its one mixed track may hold computer sound), the normal import rule anywhere else.
    public static func speechSource(forInput video: URL) -> SpeechTrackSource {
        isRecoveredFolder(of: video) ? .labeledMicrophone : .importedFile
    }

    /// Moves `video` and the finished audio files into their own new folder under `root` (audio files are named
    /// after their lane, e.g. `Microphone.m4a`). Whatever cannot be moved stays where it is. Nothing is ever deleted,
    /// and only files that exist are reported: a move that failed is judged by where the file really is afterwards.
    /// With `videoMayStillBeWritten` the video is not moved (the screen recorder could still be writing it, and a move
    /// to another volume would copy a half-written file): the finished sound files are kept and the video stays put.
    public static func preserve(
        video: URL,
        audioFiles: [(lane: AudioLane, url: URL)],
        in root: URL,
        videoMayStillBeWritten: Bool = false,
        files: any RecordingFileOperations = DiskFileOperations()
    ) -> RecoveredRecording {
        let presentVideo = files.exists(video) ? video : nil
        let presentAudio = audioFiles.filter { files.exists($0.url) }
        guard presentVideo != nil || !presentAudio.isEmpty else {
            return RecoveredRecording(video: nil, audio: [], leftBehind: [])
        }
        let stillWritten = videoMayStillBeWritten && presentVideo != nil
        if presentAudio.isEmpty && (presentVideo == nil || stillWritten) {
            return RecoveredRecording(video: presentVideo, audio: [], leftBehind: [], videoMayStillBeWritten: stillWritten)
        }

        let stem = video.deletingPathExtension().lastPathComponent
        var folder = root.appendingPathComponent(stem, isDirectory: true)
        var attempt = 2
        while files.exists(folder) {
            folder = root.appendingPathComponent("\(stem) \(attempt)", isDirectory: true)
            attempt += 1
        }
        do {
            try files.createDirectory(folder)
        } catch {
            let urls = presentAudio.map { $0.url }
            return RecoveredRecording(video: presentVideo, audio: urls, leftBehind: urls, videoMayStillBeWritten: stillWritten)
        }
        // Without the marker the folder is unusable: a recovered video must never look like an ordinary import
        do {
            try files.createEmptyFile(folder.appendingPathComponent(markerName))
        } catch {
            let urls = presentAudio.map { $0.url }
            return RecoveredRecording(video: presentVideo, audio: urls, leftBehind: urls, videoMayStillBeWritten: stillWritten)
        }

        /// Where `source` is after trying to move it to `target` (nil if it is nowhere).
        func relocate(_ source: URL, to target: URL) -> URL? {
            do {
                try files.move(source, to: target)
                return files.exists(target) ? target : (files.exists(source) ? source : nil)
            } catch {
                return files.exists(source) ? source : (files.exists(target) ? target : nil)
            }
        }

        let keptVideo = stillWritten
            ? presentVideo
            : presentVideo.flatMap { relocate($0, to: folder.appendingPathComponent(video.lastPathComponent)) }
        var keptAudio: [URL] = []
        var leftBehind: [URL] = []
        for file in presentAudio {
            guard let kept = relocate(file.url, to: folder.appendingPathComponent("\(file.lane.title).m4a")) else { continue }
            keptAudio.append(kept)
            if kept == file.url { leftBehind.append(kept) }
        }
        return RecoveredRecording(video: keptVideo, audio: keptAudio, leftBehind: leftBehind, videoMayStillBeWritten: stillWritten)
    }
}

/// Puts a finished recording where the unfinished one was, without ever losing either.
public enum RecordingPublisher {
    /// Replaces `original` with `finished` (built beside it, same folder) in one atomic step, so `original` exists
    /// the whole time and is only ever replaced by the finished file. Returns where the finished recording is now:
    /// `original`'s place when the replace worked, else `finished` itself (and `original` is untouched). The result
    /// always exists; throws only if both are gone. A replace that reports an error is judged by what is on disk
    /// afterwards. If `finished` vanished while `original` stayed, the caller gets `original`: it MUST check that the
    /// file at the returned place is the finished one.
    public static func publish(
        _ finished: URL,
        replacing original: URL,
        files: any RecordingFileOperations = DiskFileOperations()
    ) throws -> URL {
        guard files.exists(finished) else {
            throw FeedbackError.mediaFailed("The finished recording is missing")
        }
        // An error here changes nothing: it is judged by what is on disk
        try? files.replace(original, with: finished)
        if files.exists(finished) { return finished }
        if files.exists(original) { return original }
        throw FeedbackError.mediaFailed("The finished recording is missing")
    }

    /// `publish`, but only a candidate that was checked in full (`RecordingVerifier`) is ever put in place: one video
    /// track not shorter than `original`'s, the audio tracks titled `audioTitles` in order. Throws before touching
    /// `original` when the candidate fails; afterwards the file at the returned place is checked again.
    public static func publishVerified(
        _ candidate: URL,
        replacing original: URL,
        audioTitles: [String],
        files: any RecordingFileOperations = DiskFileOperations()
    ) async throws -> URL {
        let seconds = try await RecordingVerifier.verify(candidate, against: original, audioTitles: audioTitles)
        let finished = try publish(candidate, replacing: original, files: files)
        let after = try await RecordingVerifier.inspect(finished, audioTitles: audioTitles)
        guard after >= seconds * 0.99 - 0.05 else {
            throw FeedbackError.mediaFailed("The finished file could not be put in place")
        }
        return finished
    }
}

/// Checks a rebuilt recording before it may replace the one it was built from.
public enum RecordingVerifier {
    /// One video track, exactly the audio tracks titled `audioTitles` in order, and a length. Returns the video's seconds.
    public static func inspect(_ url: URL, audioTitles: [String]) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard video.count == 1, audio.count == audioTitles.count, let track = video.first else {
            throw FeedbackError.mediaFailed("The finished file does not have the expected tracks")
        }
        if !audioTitles.isEmpty {
            guard AudioTrackNames.audioHandlerNames(in: url) == audioTitles else {
                throw FeedbackError.mediaFailed("The finished file's sound tracks are not named as expected")
            }
        }
        let seconds = try await track.load(.timeRange).duration.seconds
        guard seconds.isFinite, seconds > 0 else {
            throw FeedbackError.mediaFailed("The finished file has no video length")
        }
        return seconds
    }

    /// `inspect`, and the video is not shorter than `source`'s (within the tolerance of a rebuilt file).
    @discardableResult
    public static func verify(_ candidate: URL, against source: URL, audioTitles: [String]) async throws -> Double {
        let sourceVideo = try await AVURLAsset(url: source).loadTracks(withMediaType: .video).first
        let sourceSeconds = try await sourceVideo?.load(.timeRange).duration.seconds ?? 0
        let seconds = try await inspect(candidate, audioTitles: audioTitles)
        guard seconds >= sourceSeconds * 0.98 - 0.1 else {
            throw FeedbackError.mediaFailed("The finished file is shorter than the recording")
        }
        return seconds
    }
}

/// Identifies one capture, from `begin()` until it is over.
public struct CaptureID: Hashable, Sendable {
    fileprivate let value: UInt64
}

/// Which capture the recorder is in, so a callback or a wait that belongs to an earlier capture can never act on
/// the current one, and no second capture starts while one is starting, stopping, or being recovered.
public struct CaptureLifecycle: Sendable {
    public enum Phase: Sendable, Equatable {
        case idle
        case starting(CaptureID)
        case recording(CaptureID)
        case stopping(CaptureID)
        /// The capture failed by itself and what it recorded is being kept.
        case recovering(CaptureID)
    }

    /// What a Stop request must do.
    public enum StopRequest: Sendable, Equatable {
        case stop(CaptureID)
        /// The capture is already being recovered: wait for that to finish (do not start another stop).
        case joinRecovery(CaptureID)
        /// Nothing to stop (idle, still starting, or already stopping).
        case refused
    }

    public private(set) var phase: Phase = .idle
    private var issued: UInt64 = 0

    public init() {}

    /// The capture that is not over, if any.
    public var current: CaptureID? {
        switch phase {
        case .idle: return nil
        case .starting(let id), .recording(let id), .stopping(let id), .recovering(let id): return id
        }
    }

    public func isCurrent(_ id: CaptureID) -> Bool { current == id }

    public var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    public var isRecovering: Bool {
        if case .recovering = phase { return true }
        return false
    }

    /// Starts a new capture. `nil` unless idle: one that is starting, running, stopping or being recovered blocks it.
    public mutating func begin() -> CaptureID? {
        guard phase == .idle else { return nil }
        issued += 1
        let id = CaptureID(value: issued)
        phase = .starting(id)
        return id
    }

    /// The capture is running. `false` if `id` is not the capture that is starting.
    @discardableResult
    public mutating func started(_ id: CaptureID) -> Bool {
        guard phase == .starting(id) else { return false }
        phase = .recording(id)
        return true
    }

    public mutating func requestStop() -> StopRequest {
        switch phase {
        case .recording(let id):
            phase = .stopping(id)
            return .stop(id)
        case .recovering(let id):
            return .joinRecovery(id)
        case .idle, .starting, .stopping:
            return .refused
        }
    }

    /// The capture failed by itself. `false` (ignore it) unless `id` is the capture that is recording: a failure
    /// reported by an earlier capture, or while a stop is already handling it, is not for the current one.
    public mutating func beginRecovery(_ id: CaptureID) -> Bool {
        guard phase == .recording(id) else { return false }
        phase = .recovering(id)
        return true
    }

    /// The capture is over (stopped, recovered, or failed to start). `false`, changing nothing, if `id` is not current.
    @discardableResult
    public mutating func finish(_ id: CaptureID) -> Bool {
        guard current == id else { return false }
        phase = .idle
        return true
    }
}

/// How recordings name their audio tracks. The name is the track's handler name in the MP4/MOV file
/// (`hdlr` atom: what `ffprobe` shows as the stream's `handler_name`), so every reader finds it.
public enum AudioTrackNames {
    public static let microphone = "Microphone"
    public static let computerSound = "Computer sound"
    /// What a recording that could not be finished calls its one audio track: the screen recorder's own file holds
    /// microphone and computer sound mixed together, so it is not a voice track.
    public static let mixedSound = "Mixed sound"

    /// Handler names of the audio tracks, in file order. Empty for anything that is not a readable MP4/MOV.
    public static func audioHandlerNames(in url: URL) -> [String] {
        guard let slots = try? audioSlots(in: url) else { return [] }
        return slots.map { slot in
            let (text, _) = decode(slot.bytes)
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Marks every audio track of a raw screen-recorder file as `Mixed sound`, so it is never taken for the voice.
    /// Returns whether there was an audio track to mark. Throws if the name could not be written.
    @discardableResult
    public static func markAudioAsMixed(in url: URL) throws -> Bool {
        let count = audioHandlerNames(in: url).count
        guard count > 0 else { return false }
        let names = Array(repeating: mixedSound, count: count)
        try setAudioHandlerNames(names, in: url)
        guard audioHandlerNames(in: url) == names else {
            throw FeedbackError.mediaFailed("The sound track could not be marked")
        }
        return true
    }

    /// Renames the audio tracks of an MP4/MOV in place, in file order (the new name replaces the one
    /// AVFoundation wrote, padded with zeros, so no atom changes size and no offsets move).
    /// Throws if the file has a different number of audio tracks or a name does not fit.
    public static func setAudioHandlerNames(_ names: [String], in url: URL) throws {
        let slots = try audioSlots(in: url)
        guard slots.count == names.count else {
            throw FeedbackError.mediaFailed("Expected \(names.count) audio tracks but found \(slots.count)")
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        for (slot, name) in zip(slots, names) {
            let text = Array(name.utf8)
            let pascal = decode(slot.bytes).pascal
            var bytes = pascal ? [UInt8(min(text.count, 255))] + text : text
            guard bytes.count <= slot.bytes.count else {
                throw FeedbackError.mediaFailed("The track name \"\(name)\" does not fit in the file")
            }
            bytes += [UInt8](repeating: 0, count: slot.bytes.count - bytes.count)
            try handle.seek(toOffset: slot.offset)
            try handle.write(contentsOf: Data(bytes))
        }
    }

    // MARK: MP4 atoms

    private struct Slot {
        /// File offset of the name bytes.
        let offset: UInt64
        let bytes: [UInt8]
    }

    /// The name area (after the 24 fixed bytes) of every `trak/mdia/hdlr` whose handler type is `soun`.
    private static func audioSlots(in url: URL) throws -> [Slot] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let (moov, moovOffset) = try readMoov(handle) else { return [] }

        var slots: [Slot] = []
        for trak in boxes(in: moov, range: 0..<moov.count) where trak.type == "trak" {
            for mdia in boxes(in: moov, range: trak.payload) where mdia.type == "mdia" {
                for hdlr in boxes(in: moov, range: mdia.payload) where hdlr.type == "hdlr" {
                    // version+flags (4), pre_defined (4), handler type (4), reserved (12), then the name
                    guard hdlr.payload.count >= 24 else { continue }
                    let typeStart = hdlr.payload.lowerBound + 8
                    guard String(decoding: moov[typeStart..<typeStart + 4], as: UTF8.self) == "soun" else { continue }
                    let nameStart = hdlr.payload.lowerBound + 24
                    slots.append(Slot(
                        offset: moovOffset + UInt64(nameStart),
                        bytes: Array(moov[nameStart..<hdlr.payload.upperBound])
                    ))
                }
            }
        }
        return slots
    }

    /// Text of a handler name, and whether it is stored QuickTime-style (length byte first).
    private static func decode(_ bytes: [UInt8]) -> (text: String, pascal: Bool) {
        let end = bytes.firstIndex(of: 0) ?? bytes.count
        let raw = Array(bytes[..<end])
        if let first = raw.first, Int(first) == raw.count - 1, first > 0 {
            return (String(decoding: raw.dropFirst(), as: UTF8.self), true)
        }
        return (String(decoding: raw, as: UTF8.self), false)
    }

    /// Reads the `moov` atom (the track list) without loading the media data.
    private static func readMoov(_ handle: FileHandle) throws -> ([UInt8], UInt64)? {
        let end = try handle.seekToEnd()
        var position: UInt64 = 0
        while end - position >= 8 {
            try handle.seek(toOffset: position)
            guard let data = try handle.read(upToCount: 16), data.count >= 8 else { return nil }
            let header = [UInt8](data)
            var size = UInt64(bigEndian(header, 0, 4))
            var headerSize: UInt64 = 8
            if size == 1 {
                guard header.count >= 16 else { return nil }
                size = bigEndian(header, 8, 8)
                headerSize = 16
            } else if size == 0 {
                size = end - position
            }
            // Sizes come from the file: compare against what is left instead of adding to the position
            guard size >= headerSize, size <= end - position else { return nil }
            if String(decoding: header[4..<8], as: UTF8.self) == "moov" {
                let length = Int(size - headerSize)
                try handle.seek(toOffset: position + headerSize)
                guard length > 0, let payload = try handle.read(upToCount: length), payload.count == length else { return nil }
                return ([UInt8](payload), position + headerSize)
            }
            position += size
        }
        return nil
    }

    /// The atoms directly inside `range`, with the range of each one's content.
    static func boxes(in bytes: [UInt8], range: Range<Int>) -> [(type: String, payload: Range<Int>)] {
        var result: [(type: String, payload: Range<Int>)] = []
        var position = range.lowerBound
        while range.upperBound - position >= 8 {
            var size = Int(bigEndian(bytes, position, 4))
            var headerSize = 8
            if size == 1 {
                guard range.upperBound - position >= 16 else { break }
                size = Int(clamping: bigEndian(bytes, position + 8, 8))
                headerSize = 16
            } else if size == 0 {
                size = range.upperBound - position
            }
            // Sizes come from the file: compare against what is left instead of adding to the position
            guard size >= headerSize, size <= range.upperBound - position else { break }
            let type = String(decoding: bytes[position + 4..<position + 8], as: UTF8.self)
            result.append((type: type, payload: position + headerSize..<position + size))
            position += size
        }
        return result
    }

    private static func bigEndian(_ bytes: [UInt8], _ start: Int, _ count: Int) -> UInt64 {
        bytes[start..<start + count].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }
}
