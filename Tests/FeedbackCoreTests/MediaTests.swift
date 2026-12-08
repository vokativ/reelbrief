import AVFoundation
import CoreGraphics
import CoreVideo
@testable import FeedbackCore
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

    /// Writes an MP4 with one 1 s AAC audio track per frequency, in that order. Track `k` starts at
    /// `startChunks[k]` tenths of a second (its first sample's time stamp), default 0.
    private func makeAudioTracksFile(at url: URL, frequencies: [Double], startChunks: [Int] = []) async throws {
        let sampleRate = 44_100.0
        let starts = frequencies.indices.map { $0 < startChunks.count ? startChunks[$0] : 0 }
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

        // Appended in time order, so no input waits for another that has not been fed yet
        let chunk = 4_410
        for index in 0..<(10 + (starts.max() ?? 0)) {
            for (track, (input, frequency)) in zip(inputs, frequencies).enumerated() where (starts[track]..<(starts[track] + 10)).contains(index) {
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

    // MARK: - Trusted track identity (labels missing or unreliable)

    func testRecordedLanesPickTheMicrophoneWithoutLabels() {
        let mic = AudioTrackNames.microphone
        let sound = AudioTrackNames.computerSound
        // Labels could not be written: the recorder's own lane list decides
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [nil, nil], source: .recordedLanes([.microphone, .computerSound])), 0)
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [nil, nil], source: .recordedLanes([.computerSound, .microphone])), 1)
        // Microphone off, or its lane failed: a lone unlabeled track is computer sound, never the voice
        XCTAssertNil(MediaReader.speechTrackIndex(names: [nil], source: .recordedLanes([.computerSound])))
        XCTAssertNil(MediaReader.speechTrackIndex(names: [], source: .recordedLanes([])))
        // The file does not hold what the recorder wrote
        XCTAssertNil(MediaReader.speechTrackIndex(names: [nil], source: .recordedLanes([.microphone, .computerSound])))
        // A label that contradicts the recorder rejects the file
        XCTAssertNil(MediaReader.speechTrackIndex(names: [sound, mic], source: .recordedLanes([.microphone, .computerSound])))
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [mic, sound], source: .recordedLanes([.microphone, .computerSound])), 0)
        // Strict rule: only a labeled microphone
        XCTAssertNil(MediaReader.speechTrackIndex(names: [nil], source: .labeledMicrophone))
        XCTAssertNil(MediaReader.speechTrackIndex(names: [sound], source: .labeledMicrophone))
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [sound, mic], source: .labeledMicrophone), 1)
        // Imported files keep the legacy guess
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [nil], source: .importedFile), 0)
    }

    func testGenericTrackNamesDeferToTheRecordedLaneOrder() {
        let mic = AudioTrackNames.microphone
        let sound = AudioTrackNames.computerSound
        let both: [AudioLane] = [.microphone, .computerSound]
        let swapped: [AudioLane] = [.computerSound, .microphone]
        // Whatever the encoder wrote as handler name ("SoundHandler", "Core Media Audio", ...) says nothing about the lane
        XCTAssertEqual(MediaReader.speechTrackIndex(names: ["Core Media Audio", "Core Media Audio"], source: .recordedLanes(both)), 0)
        XCTAssertEqual(MediaReader.speechTrackIndex(names: ["SoundHandler", "SoundHandler"], source: .recordedLanes(swapped)), 1)
        XCTAssertEqual(MediaReader.speechTrackIndex(names: ["SoundHandler", nil], source: .recordedLanes(swapped)), 1)
        // A partly generic file still follows the lane order
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [mic, "Core Media Audio"], source: .recordedLanes(both)), 0)
        XCTAssertEqual(MediaReader.speechTrackIndex(names: ["Core Media Audio", mic], source: .recordedLanes(swapped)), 1)
        // The lone track is computer sound whatever its name: never the voice
        XCTAssertNil(MediaReader.speechTrackIndex(names: ["Core Media Audio"], source: .recordedLanes([.computerSound])))
        // The file does not hold what the recorder wrote
        XCTAssertNil(MediaReader.speechTrackIndex(names: ["SoundHandler"], source: .recordedLanes(both)))
        // A real label of the other lane is a contradiction, wherever it sits and however it is spelled
        XCTAssertNil(MediaReader.speechTrackIndex(names: [sound, "SoundHandler"], source: .recordedLanes(both)))
        XCTAssertNil(MediaReader.speechTrackIndex(names: ["SoundHandler", mic], source: .recordedLanes(both)))
        XCTAssertNil(MediaReader.speechTrackIndex(names: [" computer SOUND ", nil], source: .recordedLanes(both)))
        XCTAssertNil(MediaReader.speechTrackIndex(names: [mic, mic], source: .recordedLanes(both)))
    }

    func testUnlabeledComputerSoundIsNotTranscribedWhenTheRecorderKnowsWhatItWrote() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-tracks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Naming failed: one unlabeled track. The legacy guess would take it; the recorder knows it is computer sound
        let url = dir.appendingPathComponent("unlabeled-sound.mp4")
        try await makeAudioTracksFile(at: url, frequencies: [1_000])
        let guessed = await MediaReader.hasSpeechAudio(url, source: .importedFile)
        XCTAssertTrue(guessed)
        let trustedSound = await MediaReader.hasSpeechAudio(url, source: .recordedLanes([.computerSound]))
        XCTAssertFalse(trustedSound)
        let strict = await MediaReader.hasSpeechAudio(url, source: .labeledMicrophone)
        XCTAssertFalse(strict)
        do {
            try await MediaReader.extractAudioWAV(from: url, to: dir.appendingPathComponent("a.wav"), source: .recordedLanes([.computerSound]))
            XCTFail("Computer sound must not be extracted")
        } catch {
            // expected
        }
    }

    func testUnlabeledTracksUseTheRecordedMicrophoneLane() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-tracks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Computer sound (1000 Hz) first, microphone (440 Hz) second, no labels at all
        let url = dir.appendingPathComponent("unlabeled-two.mp4")
        try await makeAudioTracksFile(at: url, frequencies: [1_000, 440])
        let wav = dir.appendingPathComponent("audio.wav")
        try await MediaReader.extractAudioWAV(from: url, to: wav, source: .recordedLanes([.computerSound, .microphone]))
        XCTAssertEqual(try toneFrequency(ofWAV: wav), 440, accuracy: 440 * 0.05)
    }

    func testProcessingDefaultsToTheStrictSpeechRule() {
        let config = ProcessingConfig(videoURL: URL(fileURLWithPath: "/tmp/x.mp4"), projectDirectory: URL(fileURLWithPath: "/tmp"))
        XCTAssertEqual(config.speechTracks, .labeledMicrophone)
    }

    // MARK: - Timeline of the microphone WAV

    func testSilenceFramesFillGapsButNotJitter() {
        let rate = 16_000.0
        // Starts 1 s late: 16 000 frames of silence first
        XCTAssertEqual(MediaReader.silenceFrames(before: 1.0, writtenFrames: 0, sampleRate: rate), 16_000)
        // A 0.5 s hole after 2 s of audio
        XCTAssertEqual(MediaReader.silenceFrames(before: 2.5, writtenFrames: 32_000, sampleRate: rate), 8_000)
        // Time stamp jitter of a couple of frames, overlaps, and nonsense are left alone
        XCTAssertEqual(MediaReader.silenceFrames(before: 1.0001, writtenFrames: 16_000, sampleRate: rate), 0)
        XCTAssertEqual(MediaReader.silenceFrames(before: 0.5, writtenFrames: 16_000, sampleRate: rate), 0)
        XCTAssertEqual(MediaReader.silenceFrames(before: 0, writtenFrames: 0, sampleRate: rate), 0)
        XCTAssertEqual(MediaReader.silenceFrames(before: -0.02, writtenFrames: 0, sampleRate: rate), 0)
        XCTAssertEqual(MediaReader.silenceFrames(before: .infinity, writtenFrames: 0, sampleRate: rate), 0)
        XCTAssertEqual(MediaReader.silenceFrames(before: 1e12, writtenFrames: 0, sampleRate: rate), 0)
    }

    /// The microphone track starts 1.0 s into the recording: the WAV must start with 1.0 s of silence.
    func testWavKeepsTheMicrophoneStartOffset() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-offset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Computer sound speaks from 0 s, the microphone (440 Hz) only from 1.0 s
        let url = dir.appendingPathComponent("late-microphone.mp4")
        try await makeAudioTracksFile(at: url, frequencies: [1_000, 440], startChunks: [0, 10])
        let wav = dir.appendingPathComponent("audio.wav")
        try await MediaReader.extractAudioWAV(from: url, to: wav, source: .recordedLanes([.computerSound, .microphone]))

        let file = try AVAudioFile(forReading: wav)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        let rate = file.processingFormat.sampleRate
        let first = try XCTUnwrap((0..<Int(buffer.frameLength)).first { abs(samples[$0]) > 0.1 })
        XCTAssertEqual(Double(first) / rate, 1.0, accuracy: 0.1)
        XCTAssertEqual(Double(file.length) / rate, 2.0, accuracy: 0.15)
    }

    // MARK: - Malformed MP4 boxes

    private func box(_ type: String, _ payload: [UInt8] = []) -> [UInt8] {
        let size = UInt32(8 + payload.count)
        return withUnsafeBytes(of: size.bigEndian) { Array($0) } + Array(type.utf8) + payload
    }

    /// A box that says its (64-bit) size is the largest possible number.
    private func boxWithHugeSize(_ type: String) -> [UInt8] {
        [0, 0, 0, 1] + Array(type.utf8) + [UInt8](repeating: 0xFF, count: 8)
    }

    func testOutOfRangeBoxSizesAreRejectedWithoutTrapping() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-boxes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Top level: a box whose extended size is 2^64 - 1
        let topLevel = dir.appendingPathComponent("top.mp4")
        try Data(box("ftyp", Array("isom".utf8) + [0, 0, 0, 0]) + boxWithHugeSize("moov")).write(to: topLevel)
        XCTAssertEqual(AudioTrackNames.audioHandlerNames(in: topLevel), [])
        XCTAssertThrowsError(try AudioTrackNames.setAudioHandlerNames(["Microphone"], in: topLevel))

        // Inside moov: a trak whose extended size is 2^64 - 1
        let nested = dir.appendingPathComponent("nested.mp4")
        try Data(box("ftyp", Array("isom".utf8) + [0, 0, 0, 0]) + box("moov", boxWithHugeSize("trak"))).write(to: nested)
        XCTAssertEqual(AudioTrackNames.audioHandlerNames(in: nested), [])

        // The nested parser itself, also with a 32-bit size beyond the end and an extended size smaller than its header
        XCTAssertEqual(AudioTrackNames.boxes(in: boxWithHugeSize("trak"), range: 0..<16).count, 0)
        XCTAssertEqual(AudioTrackNames.boxes(in: [0xFF, 0xFF, 0xFF, 0xFF] + Array("trak".utf8), range: 0..<8).count, 0)
        XCTAssertEqual(AudioTrackNames.boxes(in: [0, 0, 0, 1] + Array("trak".utf8) + [0, 0, 0, 0, 0, 0, 0, 4], range: 0..<16).count, 0)
        // A well-formed box is still found
        XCTAssertEqual(AudioTrackNames.boxes(in: box("trak", [1, 2, 3]), range: 0..<11).map { $0.type }, ["trak"])
    }

    // MARK: - Which requested lanes made it into the recording

    func testRecordedAudioReportsMissingLanes() {
        let all = RecordedAudio(outcomes: [(.microphone, .written), (.computerSound, .written)])
        XCTAssertEqual(all.lanes, [.microphone, .computerSound])
        XCTAssertNil(all.missingNotice)
        XCTAssertEqual(all.speechTracks, .recordedLanes([.microphone, .computerSound]))

        // Nothing arrived from the microphone: not a failure, but the user is told
        let silent = RecordedAudio(outcomes: [(.microphone, .noAudio), (.computerSound, .written)])
        XCTAssertEqual(silent.lanes, [.computerSound])
        XCTAssertEqual(silent.missing, [MissingAudioLane(lane: .microphone, outcome: .noAudio)])
        XCTAssertTrue(silent.failedLanes.isEmpty)
        XCTAssertEqual(silent.missingNotice, "No microphone was picked up.")
        XCTAssertTrue(silent.requestedMicrophone)
        XCTAssertTrue(all.requestedMicrophone)
        XCTAssertFalse(RecordedAudio(outcomes: [(.computerSound, .written)]).requestedMicrophone)
        // ...and what is left is never read as speech
        XCTAssertNil(MediaReader.speechTrackIndex(names: [nil], source: silent.speechTracks))

        // A write error is a failure, kept apart from "nothing arrived"
        let broken = RecordedAudio(outcomes: [(.microphone, .failed("disk full")), (.computerSound, .noAudio)])
        XCTAssertEqual(broken.failedLanes.map(\.lane), [.microphone])
        XCTAssertEqual(broken.missingNotice, "The microphone could not be saved and no computer sound was picked up.")
        XCTAssertTrue(broken.lanes.isEmpty)
    }

    func testRecoveryKeepsTheVideoAndSoundFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-recover-\(UUID().uuidString)")
        let root = dir.appendingPathComponent("recovered")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = dir.appendingPathComponent("rec.mp4")
        let mic = dir.appendingPathComponent("mic.m4a")
        try Data([1]).write(to: video)
        try Data([2]).write(to: mic)

        let kept = RecordingRecovery.preserve(video: video, audioFiles: [(.microphone, mic)], in: root)
        XCTAssertTrue(kept.leftBehind.isEmpty)
        let keptVideo = try XCTUnwrap(kept.video)
        XCTAssertEqual(try Data(contentsOf: keptVideo), Data([1]))
        XCTAssertEqual(keptVideo.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL, root.standardizedFileURL)
        let keptMic = keptVideo.deletingLastPathComponent().appendingPathComponent("Microphone.m4a")
        XCTAssertEqual(try Data(contentsOf: keptMic), Data([2]))
        XCTAssertEqual(kept.audio, [keptMic])
        XCTAssertEqual(kept.locations, [keptVideo, keptMic])
        XCTAssertFalse(FileManager.default.fileExists(atPath: video.path))

        // A second recovery with the same name gets its own folder
        try Data([3]).write(to: video)
        let again = RecordingRecovery.preserve(video: video, audioFiles: [], in: root)
        XCTAssertNotEqual(again.video?.deletingLastPathComponent(), keptVideo.deletingLastPathComponent())

        // A folder that cannot be created leaves everything where it was, and says so
        try Data([4]).write(to: video)
        try Data([5]).write(to: mic)
        let blocked = RecordingRecovery.preserve(video: video, audioFiles: [(.microphone, mic)], in: dir.appendingPathComponent("rec.mp4"))
        XCTAssertEqual(blocked.video, video)
        XCTAssertEqual(blocked.audio, [mic])
        XCTAssertEqual(blocked.leftBehind, [mic])
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.path))
    }

    // MARK: - Recovery and publishing report only files that exist (faulty disk)

    /// The real disk with chosen faults, keyed by file name.
    private struct FaultyDisk: RecordingFileOperations {
        /// Moves of these files throw and move nothing.
        var refusedMoves: Set<String> = []
        /// Moves of these files really happen but still throw.
        var movedButThrew: Set<String> = []
        /// Moves of these files "succeed" but the file is gone afterwards.
        var vanishing: Set<String> = []
        /// Removing these files throws and removes nothing.
        var undeletable: Set<String> = []
        var cannotCreateFolders = false

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        func createDirectory(_ url: URL) throws {
            if cannotCreateFolders { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        func move(_ from: URL, to: URL) throws {
            let name = from.lastPathComponent
            if refusedMoves.contains(name) { throw CocoaError(.fileWriteNoPermission) }
            if vanishing.contains(name) { try FileManager.default.removeItem(at: from); return }
            try FileManager.default.moveItem(at: from, to: to)
            if movedButThrew.contains(name) { throw CocoaError(.fileWriteUnknown) }
        }
        func remove(_ url: URL) throws {
            if undeletable.contains(url.lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        }
    }

    private func makeRecoveryFiles() throws -> (dir: URL, root: URL, video: URL, mic: URL, sound: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-faulty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let video = dir.appendingPathComponent("rec.mp4")
        let mic = dir.appendingPathComponent("mic.m4a")
        let sound = dir.appendingPathComponent("sound.m4a")
        try Data([1]).write(to: video)
        try Data([2]).write(to: mic)
        try Data([3]).write(to: sound)
        return (dir, dir.appendingPathComponent("recovered"), video, mic, sound)
    }

    func testRecoveryNeverReportsFilesThatAreNotThere() throws {
        let f = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let audio: [(lane: AudioLane, url: URL)] = [(.microphone, f.mic), (.computerSound, f.sound)]

        // Nothing exists: nothing is advertised, and no folder is made
        let gone = RecordingRecovery.preserve(
            video: f.dir.appendingPathComponent("no.mp4"),
            audioFiles: [(.microphone, f.dir.appendingPathComponent("no.m4a"))],
            in: f.root
        )
        XCTAssertNil(gone.video)
        XCTAssertEqual(gone.locations, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.path))

        // No video survived, but the sound did: it is still kept and reported
        try FileManager.default.removeItem(at: f.video)
        let soundOnly = RecordingRecovery.preserve(video: f.video, audioFiles: audio, in: f.root)
        XCTAssertNil(soundOnly.video)
        XCTAssertEqual(soundOnly.audio.count, 2)
        XCTAssertTrue(soundOnly.locations.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testRecoveryJudgesAFailedMoveByWhereTheFileReallyIs() throws {
        let f = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let audio: [(lane: AudioLane, url: URL)] = [(.microphone, f.mic), (.computerSound, f.sound)]

        // The video cannot be moved: it stays, and is reported where it is. One sound file moved even though the
        // move reported an error: it is reported at its new place. The other sound file vanished: it is not reported.
        var disk = FaultyDisk()
        disk.refusedMoves = ["rec.mp4"]
        disk.movedButThrew = ["mic.m4a"]
        disk.vanishing = ["sound.m4a"]
        let result = RecordingRecovery.preserve(video: f.video, audioFiles: audio, in: f.root, files: disk)
        XCTAssertEqual(result.video, f.video)
        XCTAssertEqual(result.audio.count, 1)
        let movedMic = try XCTUnwrap(result.audio.first)
        XCTAssertEqual(movedMic.lastPathComponent, "Microphone.m4a")
        XCTAssertNotEqual(movedMic, f.mic)
        XCTAssertTrue(result.leftBehind.isEmpty)
        XCTAssertTrue(result.locations.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        // A sound file that cannot be moved is left behind, and still reported
        let g = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: g.dir) }
        var stuck = FaultyDisk()
        stuck.refusedMoves = ["sound.m4a"]
        let partial = RecordingRecovery.preserve(video: g.video, audioFiles: [(.microphone, g.mic), (.computerSound, g.sound)], in: g.root, files: stuck)
        XCTAssertEqual(partial.leftBehind, [g.sound])
        XCTAssertEqual(partial.audio.count, 2)
        XCTAssertNotEqual(partial.video, g.video)

        // No folder at all: everything stays put and is reported where it is
        let h = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        var noFolders = FaultyDisk()
        noFolders.cannotCreateFolders = true
        let untouched = RecordingRecovery.preserve(video: h.video, audioFiles: [(.microphone, h.mic)], in: h.root, files: noFolders)
        XCTAssertEqual(untouched.video, h.video)
        XCTAssertEqual(untouched.audio, [h.mic])
        XCTAssertEqual(untouched.leftBehind, [h.mic])
    }

    func testPublishingNeverLosesTheFinishedOrTheOriginalRecording() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-publish-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func pair(_ tag: String) throws -> (original: URL, finished: URL) {
            let original = dir.appendingPathComponent("\(tag)-original.mp4")
            let finished = dir.appendingPathComponent("\(tag)-finished.mp4")
            try Data([1]).write(to: original)
            try Data([2]).write(to: finished)
            return (original, finished)
        }

        // Normal: the finished file takes the original's place
        let ok = try pair("ok")
        let published = try RecordingPublisher.publish(ok.finished, replacing: ok.original)
        XCTAssertEqual(published, ok.original)
        XCTAssertEqual(try Data(contentsOf: published), Data([2]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ok.finished.path))

        // The original cannot be removed: the finished file stays where it is, the original is untouched
        let stuck = try pair("stuck")
        var undeletable = FaultyDisk()
        undeletable.undeletable = ["stuck-original.mp4"]
        let beside = try RecordingPublisher.publish(stuck.finished, replacing: stuck.original, files: undeletable)
        XCTAssertEqual(beside, stuck.finished)
        XCTAssertEqual(try Data(contentsOf: stuck.original), Data([1]))
        XCTAssertEqual(try Data(contentsOf: beside), Data([2]))

        // The move fails: the finished file is returned where it is
        let refused = try pair("refused")
        var refusing = FaultyDisk()
        refusing.refusedMoves = ["refused-finished.mp4"]
        let kept = try RecordingPublisher.publish(refused.finished, replacing: refused.original, files: refusing)
        XCTAssertEqual(kept, refused.finished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))

        // The move happened but reported an error: the result is where the file really is
        let lying = try pair("lying")
        var movedButThrew = FaultyDisk()
        movedButThrew.movedButThrew = ["lying-finished.mp4"]
        let moved = try RecordingPublisher.publish(lying.finished, replacing: lying.original, files: movedButThrew)
        XCTAssertEqual(moved, lying.original)
        XCTAssertEqual(try Data(contentsOf: moved), Data([2]))

        // The finished file is missing: nothing is touched and it is an error
        let missing = try pair("missing")
        try FileManager.default.removeItem(at: missing.finished)
        XCTAssertThrowsError(try RecordingPublisher.publish(missing.finished, replacing: missing.original))
        XCTAssertEqual(try Data(contentsOf: missing.original), Data([1]))
    }
}
