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

    public static func hasAudioTrack(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        return !tracks.isEmpty
    }

    // MARK: - Audio

    /// Decodes and mixes all audio tracks in `url` into a 16 kHz mono 16-bit WAV (what Whisper expects).
    public static func extractAudioWAV(from url: URL, to wavURL: URL, sampleRate: Double = 16_000) async throws {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw FeedbackError.mediaFailed("The recording has no audio. Was the microphone on?")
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
        let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: outputSettings)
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
