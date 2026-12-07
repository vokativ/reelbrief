import AVFoundation
import CoreGraphics
import CoreVideo
import FeedbackCore
import Foundation
import XCTest

/// Exercises the AVFoundation pipeline (no ffmpeg) on a generated H.264 video.
final class MediaTests: XCTestCase {

    /// Writes a 4 s, 10 fps, 640x360 video: gray, a dark box appears at 2.0 s.
    private func makeVideo(at url: URL) async throws {
        let width = 640, height = 360, fps: Int32 = 10
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for i in 0..<(4 * Int(fps)) {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            let t = Double(i) / Double(fps)
            var boxes: [(CGRect, (CGFloat, CGFloat, CGFloat))] = []
            if t >= 2.0 {
                boxes.append((CGRect(x: 400, y: 250, width: 200, height: 80), (0.1, 0.1, 0.15)))
            }
            let image = makeImage(width: width, height: height, background: (0.92, 0.92, 0.92), boxes: boxes)
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            let pb = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pb, [])
            let ctx = CGContext(
                data: CVPixelBufferGetBaseAddress(pb),
                width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, writer.error?.localizedDescription ?? "")
    }

    func testScanFindsTheChangeAndFramesAreReadable() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rb-media-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await makeVideo(at: url)

        let duration = try await MediaReader.duration(of: url)
        XCTAssertEqual(duration, 4.0, accuracy: 0.15)
        let size = try await MediaReader.videoSize(of: url)
        XCTAssertEqual(size, CGSize(width: 640, height: 360))

        let frames = try await MediaReader.scanLuma(from: url, interval: 0.25)
        XCTAssertGreaterThanOrEqual(frames.count, 15)
        XCTAssertNotNil(frames.first?.chroma)
        // Fixed grid: 0, 0.25, 0.5 ...
        XCTAssertEqual(frames[4].timeSec, 1.0, accuracy: 0.001)

        let transitions = VisualTimeline.detectTransitions(in: frames, sensitivity: .medium)
        XCTAssertEqual(transitions.count, 1)
        XCTAssertEqual(transitions[0].beforeTimeSec, 1.75, accuracy: 0.26)
        XCTAssertEqual(transitions[0].region.x, 400.0 / 640.0, accuracy: 0.05)

        let images = try await MediaReader.frames(from: url, at: [0.5, 3.0])
        XCTAssertEqual(images[0.5]?.width, 640)
        let a = try ImageDiff.lumaFrame(for: XCTUnwrap(images[0.5]))
        let b = try ImageDiff.lumaFrame(for: XCTUnwrap(images[3.0]))
        XCTAssertTrue(ImageDiff.isVisualChange(ImageDiff.computeDiff(a, b), sensitivity: .medium))
    }

    func testAudioExtractionToMono16kWav() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1 s stereo 44.1 kHz sine wave in an m4a container
        let source = dir.appendingPathComponent("tone.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        do {
            let file = try AVAudioFile(forWriting: source, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
            buffer.frameLength = 44_100
            for ch in 0..<2 {
                for i in 0..<44_100 {
                    buffer.floatChannelData![ch][i] = Float(sin(Double(i) * 2 * .pi * 440 / 44_100)) * 0.3
                }
            }
            try file.write(from: buffer)
        }

        let wav = dir.appendingPathComponent("audio.wav")
        try await MediaReader.extractAudioWAV(from: source, to: wav)
        let out = try AVAudioFile(forReading: wav)
        XCTAssertEqual(out.fileFormat.sampleRate, 16_000)
        XCTAssertEqual(out.fileFormat.channelCount, 1)
        XCTAssertEqual(Double(out.length) / 16_000, 1.0, accuracy: 0.1)
    }

    func testVideoWithoutAudioIsDetected() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rb-media-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await makeVideo(at: url)
        let hasAudio = await MediaReader.hasAudioTrack(url)
        XCTAssertFalse(hasAudio)
    }
}
