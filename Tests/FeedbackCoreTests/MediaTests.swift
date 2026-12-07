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
        let hasAudio = await MediaReader.hasSpeechAudio(url)
        XCTAssertFalse(hasAudio)
    }

    // MARK: - Separate microphone / computer sound tracks

    /// 1 s of a sine tone as one PCM buffer (44.1 kHz, mono, 16-bit) starting at `firstFrame`.
    private func makeToneBuffer(frequency: Double, sampleRate: Double, firstFrame: Int, frames: Int) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        XCTAssertEqual(CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        ), noErr)
        let samples = (0..<frames).map { i -> Int16 in
            Int16(sin(Double(firstFrame + i) * 2 * .pi * frequency / sampleRate) * 12_000)
        }
        let byteCount = frames * 2
        var block: CMBlockBuffer?
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: byteCount, flags: 0, blockBufferOut: &block
        ), kCMBlockBufferNoErr)
        let dataBuffer = try XCTUnwrap(block)
        XCTAssertEqual(CMBlockBufferReplaceDataBytes(
            with: samples, blockBuffer: dataBuffer, offsetIntoDestination: 0, dataLength: byteCount
        ), kCMBlockBufferNoErr)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: dataBuffer, formatDescription: try XCTUnwrap(format),
            sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(firstFrame), timescale: Int32(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample
        ), noErr)
        return try XCTUnwrap(sample)
    }

    /// Writes an MP4 with one 1 s AAC audio track per frequency, in that order.
    private func makeAudioTracksFile(at url: URL, frequencies: [Double]) async throws {
        let sampleRate = 44_100.0
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var inputs: [AVAssetWriterInput] = []
        for _ in frequencies {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1
            ])
            input.expectsMediaDataInRealTime = false
            XCTAssertTrue(writer.canAdd(input))
            writer.add(input)
            inputs.append(input)
        }
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let chunk = 4_410
        for index in 0..<10 {
            for (input, frequency) in zip(inputs, frequencies) {
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(for: .milliseconds(5))
                }
                let buffer = try makeToneBuffer(frequency: frequency, sampleRate: sampleRate, firstFrame: index * chunk, frames: chunk)
                XCTAssertTrue(input.append(buffer))
            }
        }
        for input in inputs { input.markAsFinished() }
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, writer.error?.localizedDescription ?? "")
    }

    /// Pitch of a WAV that holds one pure tone, from its zero crossings (the first 0.1 s is skipped).
    private func toneFrequency(ofWAV url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        let rate = file.processingFormat.sampleRate
        let start = Int(0.1 * rate)
        let end = Int(buffer.frameLength)
        XCTAssertGreaterThan(end - start, Int(rate / 2))
        var crossings = 0
        for i in (start + 1)..<end where (samples[i - 1] < 0) != (samples[i] < 0) {
            crossings += 1
        }
        return Double(crossings) / 2 / (Double(end - start) / rate)
    }

    func testSpeechTrackSelection() {
        let mic = AudioTrackNames.microphone
        let sound = AudioTrackNames.computerSound
        // Microphone wins wherever it is, in any case
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [mic, sound]), 0)
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [sound, mic]), 1)
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [nil, "MICROPHONE"]), 1)
        // One unnamed track (phone-mode audio file) or several unnamed ones: the first
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [nil]), 0)
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [nil, nil]), 0)
        // Computer sound alone is never transcribed
        XCTAssertNil(MediaReader.speechTrackIndex(names: [sound]))
        XCTAssertNil(MediaReader.speechTrackIndex(names: []))
    }

    func testTranscriptionReadsOnlyTheMicrophoneTrack() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-tracks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Computer sound (1000 Hz) is the first track here, so only its name can pick the microphone (440 Hz)
        let url = dir.appendingPathComponent("two-tracks.mp4")
        try await makeAudioTracksFile(at: url, frequencies: [1_000, 440])
        try AudioTrackNames.setAudioHandlerNames([AudioTrackNames.computerSound, AudioTrackNames.microphone], in: url)
        XCTAssertEqual(AudioTrackNames.audioHandlerNames(in: url), [AudioTrackNames.computerSound, AudioTrackNames.microphone])

        let hasSpeech = await MediaReader.hasSpeechAudio(url)
        XCTAssertTrue(hasSpeech)
        let wav = dir.appendingPathComponent("audio.wav")
        try await MediaReader.extractAudioWAV(from: url, to: wav)
        XCTAssertEqual(try toneFrequency(ofWAV: wav), 440, accuracy: 440 * 0.05)
    }

    func testUnnamedTracksUseTheFirstOne() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-tracks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("unnamed.mp4")
        try await makeAudioTracksFile(at: url, frequencies: [440, 1_000])
        let wav = dir.appendingPathComponent("audio.wav")
        try await MediaReader.extractAudioWAV(from: url, to: wav)
        XCTAssertEqual(try toneFrequency(ofWAV: wav), 440, accuracy: 440 * 0.05)
    }

    func testComputerSoundAloneIsNotTranscribed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-tracks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("sound-only.mp4")
        try await makeAudioTracksFile(at: url, frequencies: [1_000])
        try AudioTrackNames.setAudioHandlerNames([AudioTrackNames.computerSound], in: url)

        let hasSpeech = await MediaReader.hasSpeechAudio(url)
        XCTAssertFalse(hasSpeech)
        do {
            try await MediaReader.extractAudioWAV(from: url, to: dir.appendingPathComponent("audio.wav"))
            XCTFail("Computer sound must not be extracted for transcription")
        } catch {
            // expected: there is no microphone audio
        }
    }
}
