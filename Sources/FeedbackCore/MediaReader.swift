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

    /// Whether the file has audio that can be transcribed: a microphone track (see `speechTrackIndex`).
    /// A recording with only computer sound has none.
    public static func hasSpeechAudio(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { return false }
        return speechTrackIndex(names: audioTrackNames(of: url, trackCount: tracks.count)) != nil
    }

    // MARK: - Audio

    /// Which audio track holds the voice. Tracks are named by the recorder (see `AudioTrackNames`):
    /// the track named `Microphone` wins; otherwise the first track that is not named `Computer sound`
    /// (a file with one unnamed track, e.g. a phone-mode WAV, uses that one). `nil` when nothing qualifies,
    /// e.g. the Microphone switch was off and only computer sound was recorded. Computer sound is never transcribed.
    public static func speechTrackIndex(names: [String?]) -> Int? {
        let normalized = names.map { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if let index = normalized.firstIndex(of: AudioTrackNames.microphone.lowercased()) { return index }
        return normalized.firstIndex { $0 != AudioTrackNames.computerSound.lowercased() }
    }

    /// Names of the audio tracks in file order (`nil` = unnamed). Only MP4/MOV files carry them.
    private static func audioTrackNames(of url: URL, trackCount: Int) -> [String?] {
        let names = url.isFileURL ? AudioTrackNames.audioHandlerNames(in: url) : []
        guard names.count == trackCount else { return Array(repeating: nil, count: trackCount) }
        return names.map { $0.isEmpty ? nil : $0 }
    }

    /// Decodes the microphone track of `url` into a 16 kHz mono 16-bit WAV (what Whisper expects).
    /// Computer sound is not read, so videos, music and calls that played during recording are not transcribed.
    public static func extractAudioWAV(from url: URL, to wavURL: URL, sampleRate: Double = 16_000) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw FeedbackError.mediaFailed("The recording has no audio. Was the microphone on?")
        }
        guard let index = speechTrackIndex(names: audioTrackNames(of: url, trackCount: audioTracks.count)) else {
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

        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let frameCount = AVAudioFrameCount(length / 2)
            guard frameCount > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
                  let dest = buffer.int16ChannelData?[0] else { continue }
            let status = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: Int(frameCount) * 2, destination: dest)
            guard status == kCMBlockBufferNoErr else { continue }
            buffer.frameLength = frameCount
            try file.write(from: buffer)
        }

        if reader.status == .failed {
            throw FeedbackError.mediaFailed(reader.error?.localizedDescription ?? "Audio decode failed")
        }
    }

    // MARK: - Frames

    /// Grabs exact full-resolution frames at the given times (seconds).
    public static func frames(from url: URL, at times: [Double]) async throws -> [Double: CGImage] {
        guard !times.isEmpty else { return [:] }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)

        var result: [Double: CGImage] = [:]
        for t in times {
            let time = CMTime(seconds: max(0, t), preferredTimescale: 600)
            do {
                let (image, _) = try await generator.image(at: time)
                result[t] = image
            } catch {
                // Retry with loose tolerance (e.g. right at the end of the file)
                generator.requestedTimeToleranceBefore = .positiveInfinity
                generator.requestedTimeToleranceAfter = .positiveInfinity
                if let (image, _) = try? await generator.image(at: time) {
                    result[t] = image
                }
                generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
                generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
            }
        }
        return result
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
        let ySrc = yBase.assumingMemoryBound(to: UInt8.self)
        let cSrc = cBase.assumingMemoryBound(to: UInt8.self)

        // Sample a 4x4 grid inside each destination cell (fast and smooth enough for change detection)
        let taps = 4
        for dy in 0..<height {
            let y0 = dy * srcH / height
            let y1 = max(y0 + 1, (dy + 1) * srcH / height)
            for dx in 0..<width {
                let x0 = dx * srcW / width
                let x1 = max(x0 + 1, (dx + 1) * srcW / width)
                var ySum = 0
                var cSum = 0
                for ty in 0..<taps {
                    let sy = min(srcH - 1, y0 + (y1 - y0) * ty / taps)
                    let yRow = ySrc + sy * yStride
                    let cy = min(cH - 1, sy * cH / max(1, srcH))
                    let cRow = cSrc + cy * cStride
                    for tx in 0..<taps {
                        let sx = min(srcW - 1, x0 + (x1 - x0) * tx / taps)
                        ySum += Int(yRow[sx])
                        let cx = min(cW - 1, sx * cW / max(1, srcW))
                        let cb = Int(cRow[cx * 2]) - 128
                        let cr = Int(cRow[cx * 2 + 1]) - 128
                        cSum += abs(cb) + abs(cr)
                    }
                }
                let n = taps * taps
                luma[dy * width + dx] = UInt8(ySum / n)
                chroma[dy * width + dx] = UInt8(min(255, cSum / n))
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

/// How recordings name their audio tracks. The name is the track's handler name in the MP4/MOV file
/// (`hdlr` atom: what `ffprobe` shows as the stream's `handler_name`), so every reader finds it.
public enum AudioTrackNames {
    public static let microphone = "Microphone"
    public static let computerSound = "Computer sound"

    /// Handler names of the audio tracks, in file order. Empty for anything that is not a readable MP4/MOV.
    public static func audioHandlerNames(in url: URL) -> [String] {
        guard let slots = try? audioSlots(in: url) else { return [] }
        return slots.map { slot in
            let (text, _) = decode(slot.bytes)
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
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
        while position + 8 <= end {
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
            guard size >= headerSize, position + size <= end else { return nil }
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
    private static func boxes(in bytes: [UInt8], range: Range<Int>) -> [(type: String, payload: Range<Int>)] {
        var result: [(type: String, payload: Range<Int>)] = []
        var position = range.lowerBound
        while position + 8 <= range.upperBound {
            var size = Int(bigEndian(bytes, position, 4))
            var headerSize = 8
            if size == 1 {
                guard position + 16 <= range.upperBound else { break }
                size = Int(clamping: bigEndian(bytes, position + 8, 8))
                headerSize = 16
            } else if size == 0 {
                size = range.upperBound - position
            }
            guard size >= headerSize, position + size <= range.upperBound else { break }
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
