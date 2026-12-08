import AVFoundation
import CoreGraphics
import CoreVideo
@testable import FeedbackCore
import Foundation
import XCTest

/// Exercises the AVFoundation pipeline (no ffmpeg) on a generated H.264 video.
final class MediaTests: XCTestCase {

    /// Writes a 10 fps, 640x360 video (4 s unless `seconds` says otherwise): gray, a dark box appears at 2.0 s.
    /// With `withAudio` it also has one 1 s AAC audio track.
    private func makeVideo(at url: URL, seconds: Int = 4, withAudio: Bool = false) async throws {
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
        var audioInput: AVAssetWriterInput?
        if withAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 1
            ])
            audio.expectsMediaDataInRealTime = false
            writer.add(audio)
            audioInput = audio
        }
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for i in 0..<(seconds * Int(fps)) {
            // One tenth of a second of sound per frame (the first second), so neither input waits for the other
            if let audioInput, i < 10 {
                while !audioInput.isReadyForMoreMediaData {
                    try await Task.sleep(for: .milliseconds(5))
                }
                XCTAssertTrue(audioInput.append(try makeToneBuffer(frequency: 440, sampleRate: 44_100, firstFrame: i * 4_410, frames: 4_410)))
                // Finished as soon as its sound ends: an open input with no more data makes the writer hold the video back
                if i == 9 { audioInput.markAsFinished() }
            }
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
        if let audioInput, seconds * Int(fps) < 10 { audioInput.markAsFinished() }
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

    /// The real disk with chosen faults, keyed by file name (for a replace: the name of the finished file).
    private struct FaultyDisk: RecordingFileOperations {
        /// Moves and replaces of these files throw and change nothing.
        var refusedMoves: Set<String> = []
        /// Moves and replaces of these files really happen but still throw.
        var movedButThrew: Set<String> = []
        /// Moves and replaces of these files "succeed" but the moved file is gone afterwards.
        var vanishing: Set<String> = []
        var cannotCreateFolders = false
        var cannotMark = false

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
        func createEmptyFile(_ url: URL) throws {
            if cannotMark { throw CocoaError(.fileWriteNoPermission) }
            guard FileManager.default.createFile(atPath: url.path, contents: Data()) else { throw CocoaError(.fileWriteUnknown) }
        }
        func replace(_ original: URL, with finished: URL) throws {
            let name = finished.lastPathComponent
            if refusedMoves.contains(name) { throw CocoaError(.fileWriteNoPermission) }
            if vanishing.contains(name) { try FileManager.default.removeItem(at: finished); return }
            try DiskFileOperations().replace(original, with: finished)
            if movedButThrew.contains(name) { throw CocoaError(.fileWriteUnknown) }
        }
    }

    /// The real disk, noting what the publisher does and what was on disk at the moment of each step.
    private final class SpyDisk: RecordingFileOperations, @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        var events: [String] { lock.lock(); defer { lock.unlock() }; return log }
        private func note(_ event: String) { lock.lock(); log.append(event); lock.unlock() }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        func createDirectory(_ url: URL) throws { try DiskFileOperations().createDirectory(url) }
        func move(_ from: URL, to: URL) throws {
            note("move")
            try DiskFileOperations().move(from, to: to)
        }
        func replace(_ original: URL, with finished: URL) throws {
            note("replace original-there=\(exists(original)) finished-there=\(exists(finished))")
            try DiskFileOperations().replace(original, with: finished)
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

        // The replace is refused: the original is untouched and still the old recording, the finished file is
        // returned where it is
        let refused = try pair("refused")
        var refusing = FaultyDisk()
        refusing.refusedMoves = ["refused-finished.mp4"]
        let kept = try RecordingPublisher.publish(refused.finished, replacing: refused.original, files: refusing)
        XCTAssertEqual(kept, refused.finished)
        XCTAssertEqual(try Data(contentsOf: kept), Data([2]))
        XCTAssertEqual(try Data(contentsOf: refused.original), Data([1]))

        // The replace happened but reported an error: the result is where the file really is
        let lying = try pair("lying")
        var movedButThrew = FaultyDisk()
        movedButThrew.movedButThrew = ["lying-finished.mp4"]
        let moved = try RecordingPublisher.publish(lying.finished, replacing: lying.original, files: movedButThrew)
        XCTAssertEqual(moved, lying.original)
        XCTAssertEqual(try Data(contentsOf: moved), Data([2]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lying.finished.path))

        // The finished file vanishes during the replace: the original is never lost, and the result exists
        // (the caller checks what is at the returned place)
        let vanished = try pair("vanished")
        var vanishing = FaultyDisk()
        vanishing.vanishing = ["vanished-finished.mp4"]
        let left = try RecordingPublisher.publish(vanished.finished, replacing: vanished.original, files: vanishing)
        XCTAssertEqual(left, vanished.original)
        XCTAssertEqual(try Data(contentsOf: left), Data([1]))

        // The finished file is missing: nothing is touched and it is an error
        let missing = try pair("missing")
        try FileManager.default.removeItem(at: missing.finished)
        XCTAssertThrowsError(try RecordingPublisher.publish(missing.finished, replacing: missing.original))
        XCTAssertEqual(try Data(contentsOf: missing.original), Data([1]))
    }

    func testPublishingReplacesInOneStepAndNeverRemovesTheOriginalFirst() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-publish-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("rec.mp4")
        let finished = dir.appendingPathComponent("rec-finished.mp4")
        try Data([1]).write(to: original)
        try Data([2]).write(to: finished)

        let spy = SpyDisk()
        let published = try RecordingPublisher.publish(finished, replacing: original, files: spy)
        // One atomic replace, made while the original is still there: there is no step where it has been removed
        // and the finished file is not in place yet, and no copy or move that could be interrupted half way
        XCTAssertEqual(spy.events, ["replace original-there=true finished-there=true"])
        XCTAssertEqual(published, original)
        XCTAssertEqual(try Data(contentsOf: original), Data([2]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: finished.path))
    }

    func testRecoveryMarksItsFolderBeforeMovingAnythingAndFailsClosedWithoutIt() throws {
        let f = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let kept = RecordingRecovery.preserve(video: f.video, audioFiles: [(.microphone, f.mic)], in: f.root)
        let keptVideo = try XCTUnwrap(kept.video)
        XCTAssertTrue(RecordingRecovery.isRecoveredFolder(of: keptVideo))
        XCTAssertEqual(try Data(contentsOf: keptVideo.deletingLastPathComponent().appendingPathComponent(".reelbrief-recovered")), Data())
        XCTAssertFalse(RecordingRecovery.isRecoveredFolder(of: f.mic), "an ordinary folder is not marked")

        // A folder that cannot be marked is unusable: nothing is moved into it
        let g = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: g.dir) }
        var noMarker = FaultyDisk()
        noMarker.cannotMark = true
        let left = RecordingRecovery.preserve(video: g.video, audioFiles: [(.microphone, g.mic)], in: g.root, files: noMarker)
        XCTAssertEqual(left.video, g.video)
        XCTAssertEqual(left.audio, [g.mic])
        XCTAssertEqual(left.leftBehind, [g.mic])
        XCTAssertTrue(FileManager.default.fileExists(atPath: g.video.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: g.mic.path))
    }

    func testPublishingNeverReplacesTheOriginalWithAShortenedVideo() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-verify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("rec.mp4")
        try await makeVideo(at: original)   // 4 s
        let originalBytes = try Data(contentsOf: original)

        // Right audio and title, but the video is cut to 1 s: refused, the original is untouched
        let shortened = dir.appendingPathComponent("short.mp4")
        try await makeVideo(at: shortened, seconds: 1, withAudio: true)
        try AudioTrackNames.setAudioHandlerNames([AudioTrackNames.microphone], in: shortened)
        do {
            _ = try await RecordingPublisher.publishVerified(shortened, replacing: original, audioTitles: [AudioTrackNames.microphone])
            XCTFail("a shortened video must not be published")
        } catch {
            // expected
        }
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)

        // Right video, wrong title: refused as well
        let misnamed = dir.appendingPathComponent("misnamed.mp4")
        try await makeVideo(at: misnamed, withAudio: true)
        do {
            _ = try await RecordingPublisher.publishVerified(misnamed, replacing: original, audioTitles: [AudioTrackNames.microphone])
            XCTFail("unnamed sound must not be published")
        } catch {
            // expected
        }
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)

        // A full-length, correctly named candidate takes the original's place
        let good = dir.appendingPathComponent("good.mp4")
        try await makeVideo(at: good, withAudio: true)
        try AudioTrackNames.setAudioHandlerNames([AudioTrackNames.microphone], in: good)
        let goodBytes = try Data(contentsOf: good)
        let published = try await RecordingPublisher.publishVerified(good, replacing: original, audioTitles: [AudioTrackNames.microphone])
        XCTAssertEqual(published, original)
        XCTAssertEqual(try Data(contentsOf: original), goodBytes)
    }

    func testRecoveredFolderOnlyTranscribesATrackTitledMicrophone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-marked-\(UUID().uuidString)")
        let marked = dir.appendingPathComponent("marked")
        let plain = dir.appendingPathComponent("plain")
        for folder in [marked, plain] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(FileManager.default.createFile(atPath: marked.appendingPathComponent(RecordingRecovery.markerName).path, contents: Data()))

        // One track with a generic name, as ScreenCaptureKit writes it
        let inMarked = marked.appendingPathComponent("raw.mp4")
        let inPlain = plain.appendingPathComponent("raw.mp4")
        try await makeAudioTracksFile(at: inMarked, frequencies: [440])
        try FileManager.default.copyItem(at: inMarked, to: inPlain)

        let markedSource = RecordingRecovery.speechSource(forInput: inMarked)
        let plainSource = RecordingRecovery.speechSource(forInput: inPlain)
        let markedGeneric = await MediaReader.speechAudio(in: inMarked, source: markedSource)
        let plainGeneric = await MediaReader.speechAudio(in: inPlain, source: plainSource)
        XCTAssertEqual(markedGeneric, .noMicrophone)
        XCTAssertEqual(plainGeneric, .available, "outside a recovered folder the legacy rule applies")
        do {
            try await MediaReader.extractAudioWAV(from: inMarked, to: marked.appendingPathComponent("a.wav"), source: markedSource)
            XCTFail("a generic track in a recovered folder must not be transcribed")
        } catch {
            // expected
        }

        // A track titled Microphone is still the voice there
        try AudioTrackNames.setAudioHandlerNames([AudioTrackNames.microphone], in: inMarked)
        let markedTitled = await MediaReader.speechAudio(in: inMarked, source: markedSource)
        XCTAssertEqual(markedTitled, .available)
    }

    // MARK: - Recovery of a video the recorder may still be writing

    func testRecoveryDoesNotMoveAVideoTheRecorderMayStillBeWriting() throws {
        let f = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: f.dir) }

        let result = RecordingRecovery.preserve(
            video: f.video, audioFiles: [(.microphone, f.mic), (.computerSound, f.sound)], in: f.root,
            videoMayStillBeWritten: true
        )
        // The video stays exactly where it was written, and is reported there and as possibly still being written
        XCTAssertEqual(result.video, f.video)
        XCTAssertTrue(result.videoMayStillBeWritten)
        XCTAssertEqual(try Data(contentsOf: f.video), Data([1]))
        // The finished sound files are kept in the recovery folder
        XCTAssertEqual(result.audio.count, 2)
        XCTAssertTrue(result.audio.allSatisfy { $0.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == f.root.standardizedFileURL })
        XCTAssertTrue(result.locations.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertTrue(result.leftBehind.isEmpty)

        // With no sound, nothing is created at all
        let g = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: g.dir) }
        let alone = RecordingRecovery.preserve(video: g.video, audioFiles: [], in: g.root, videoMayStillBeWritten: true)
        XCTAssertEqual(alone.video, g.video)
        XCTAssertTrue(alone.videoMayStillBeWritten)
        XCTAssertFalse(FileManager.default.fileExists(atPath: g.root.path))

        // A video that is not there is not claimed to be left anywhere
        let h = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: h.dir) }
        let gone = RecordingRecovery.preserve(
            video: h.dir.appendingPathComponent("no.mp4"), audioFiles: [(.microphone, h.mic)], in: h.root,
            videoMayStillBeWritten: true
        )
        XCTAssertNil(gone.video)
        XCTAssertFalse(gone.videoMayStillBeWritten)
        XCTAssertEqual(gone.audio.count, 1)

        // Settled video: moved as before
        let k = try makeRecoveryFiles()
        defer { try? FileManager.default.removeItem(at: k.dir) }
        let moved = RecordingRecovery.preserve(video: k.video, audioFiles: [], in: k.root)
        XCTAssertNotEqual(moved.video, k.video)
        XCTAssertFalse(moved.videoMayStillBeWritten)
        XCTAssertFalse(FileManager.default.fileExists(atPath: k.video.path))
    }

    func testRecoveryTitlesCallOnlyAPlayableVideoSaved() {
        let video = URL(fileURLWithPath: "/tmp/rec.mp4")
        let sound = URL(fileURLWithPath: "/tmp/Microphone.m4a")
        let playable = RecoveredRecording(video: video, audio: [sound], leftBehind: [], videoPlayable: true)
        XCTAssertEqual(playable.notificationTitle, "Recording Saved, Not Finished")
        XCTAssertEqual(playable.summary, "Recording kept, not finished")

        let partial = playable.with(videoPlayable: false)
        XCTAssertEqual(partial.notificationTitle, "Recording May Be Incomplete")
        XCTAssertEqual(partial.summary, "Recording kept, may be incomplete")

        let soundOnly = RecoveredRecording(video: nil, audio: [sound], leftBehind: [])
        XCTAssertEqual(soundOnly.notificationTitle, "Only the Sound Was Saved")

        let nothing = RecoveredRecording(video: nil, audio: [], leftBehind: [])
        XCTAssertEqual(nothing.notificationTitle, "Recording Not Saved")
        XCTAssertEqual(nothing.summary, "Recording lost")
    }

    // MARK: - Playable video, or partial data

    func testPlayableVideoIsToldApartFromPartialData() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-playable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let video = dir.appendingPathComponent("video.mp4")
        try await makeVideo(at: video)
        let playable = await MediaReader.isPlayableVideo(video)
        XCTAssertTrue(playable)

        // Cut off before the track list at the end of the file was written
        let whole = try Data(contentsOf: video)
        let cut = dir.appendingPathComponent("cut.mp4")
        try whole.prefix(whole.count / 2).write(to: cut)
        let cutPlayable = await MediaReader.isPlayableVideo(cut)
        XCTAssertFalse(cutPlayable)

        // Sound only: not a video
        let audioOnly = dir.appendingPathComponent("audio-only.mp4")
        try await makeAudioTracksFile(at: audioOnly, frequencies: [440])
        let audioPlayable = await MediaReader.isPlayableVideo(audioOnly)
        XCTAssertFalse(audioPlayable)

        // Nothing readable at all
        let empty = dir.appendingPathComponent("empty.mp4")
        try Data().write(to: empty)
        let junk = dir.appendingPathComponent("junk.mp4")
        try Data((0..<2_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: junk)
        for url in [empty, junk, dir.appendingPathComponent("missing.mp4")] {
            let result = await MediaReader.isPlayableVideo(url)
            XCTAssertFalse(result, url.lastPathComponent)
        }
    }

    // MARK: - A file that cannot be read is not "no microphone"

    func testUnreadableFileIsToldApartFromNoMicrophone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Cannot be read: damaged, empty, or gone
        let junk = dir.appendingPathComponent("junk.mp4")
        try Data((0..<2_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: junk)
        let empty = dir.appendingPathComponent("empty.mp4")
        try Data().write(to: empty)
        for url in [junk, empty, dir.appendingPathComponent("missing.mp4")] {
            for source in [SpeechTrackSource.importedFile, .labeledMicrophone, .recordedLanes([.microphone])] {
                let outcome = await MediaReader.speechAudio(in: url, source: source)
                guard case .unreadable = outcome else {
                    XCTFail("\(url.lastPathComponent) must be reported as unreadable, got \(outcome)")
                    continue
                }
            }
            let has = await MediaReader.hasSpeechAudio(url)
            XCTAssertFalse(has)
        }

        // Readable, and there is no microphone: a video without sound, and computer sound only
        let silent = dir.appendingPathComponent("silent.mp4")
        try await makeVideo(at: silent)
        let silentOutcome = await MediaReader.speechAudio(in: silent)
        XCTAssertEqual(silentOutcome, .noMicrophone)

        let soundOnly = dir.appendingPathComponent("sound-only.mp4")
        try await makeAudioTracksFile(at: soundOnly, frequencies: [1_000])
        try AudioTrackNames.setAudioHandlerNames([AudioTrackNames.computerSound], in: soundOnly)
        let soundOutcome = await MediaReader.speechAudio(in: soundOnly)
        XCTAssertEqual(soundOutcome, .noMicrophone)

        // Readable with a microphone
        let both = dir.appendingPathComponent("both.mp4")
        try await makeAudioTracksFile(at: both, frequencies: [440, 1_000])
        try AudioTrackNames.setAudioHandlerNames([AudioTrackNames.microphone, AudioTrackNames.computerSound], in: both)
        let bothOutcome = await MediaReader.speechAudio(in: both)
        XCTAssertEqual(bothOutcome, .available)
    }

    // MARK: - The raw video of a recording that could not be finished

    func testMixedSoundOfARawVideoIsNeverTranscribed() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-mixed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // What ScreenCaptureKit writes: one audio track, not named for what it holds
        let url = dir.appendingPathComponent("raw.mp4")
        try await makeAudioTracksFile(at: url, frequencies: [440])
        let before = await MediaReader.speechAudio(in: url, source: .importedFile)
        XCTAssertEqual(before, .available, "the command-line rule takes an unnamed track")

        XCTAssertTrue(try AudioTrackNames.markAudioAsMixed(in: url))
        XCTAssertEqual(AudioTrackNames.audioHandlerNames(in: url), [AudioTrackNames.mixedSound])
        let after = await MediaReader.speechAudio(in: url, source: .importedFile)
        XCTAssertEqual(after, .noMicrophone)
        do {
            try await MediaReader.extractAudioWAV(from: url, to: dir.appendingPathComponent("audio.wav"))
            XCTFail("Mixed sound must not be extracted for transcription")
        } catch {
            // expected: there is no microphone audio
        }
        XCTAssertNil(MediaReader.speechTrackIndex(names: [AudioTrackNames.mixedSound]))
        XCTAssertNil(MediaReader.speechTrackIndex(names: ["MIXED SOUND ", AudioTrackNames.computerSound]))
        XCTAssertEqual(MediaReader.speechTrackIndex(names: [AudioTrackNames.mixedSound, AudioTrackNames.microphone]), 1)

        // No sound at all: nothing to mark, nothing changes
        let silent = dir.appendingPathComponent("silent.mp4")
        try await makeVideo(at: silent)
        XCTAssertFalse(try AudioTrackNames.markAudioAsMixed(in: silent))
    }

    // MARK: - Which capture a callback belongs to

    func testCaptureLifecycleOnlyAllowsOneCaptureAtATime() throws {
        var lifecycle = CaptureLifecycle()
        XCTAssertNil(lifecycle.current)
        let first = try XCTUnwrap(lifecycle.begin())
        XCTAssertNil(lifecycle.begin(), "no second capture while one is starting")
        XCTAssertEqual(lifecycle.requestStop(), .refused, "nothing to stop while it is still starting")
        XCTAssertTrue(lifecycle.started(first))
        XCTAssertNil(lifecycle.begin(), "no second capture while one is recording")
        XCTAssertFalse(lifecycle.started(first), "it only starts once")

        XCTAssertEqual(lifecycle.requestStop(), .stop(first))
        XCTAssertEqual(lifecycle.requestStop(), .refused, "already stopping")
        XCTAssertNil(lifecycle.begin(), "no second capture while one is stopping")
        XCTAssertTrue(lifecycle.finish(first))
        XCTAssertEqual(lifecycle.requestStop(), .refused, "nothing recording")

        let second = try XCTUnwrap(lifecycle.begin())
        XCTAssertNotEqual(first, second)
        // A start that failed gives the slot back
        XCTAssertTrue(lifecycle.finish(second))
        XCTAssertNotNil(lifecycle.begin())
    }

    func testAnEarlierCapturesCallbacksNeverTouchTheCurrentOne() throws {
        var lifecycle = CaptureLifecycle()
        let old = try XCTUnwrap(lifecycle.begin())
        lifecycle.started(old)
        XCTAssertEqual(lifecycle.requestStop(), .stop(old))
        lifecycle.finish(old)

        let current = try XCTUnwrap(lifecycle.begin())
        lifecycle.started(current)
        // The old capture's late failure and its late finish do nothing to the new one
        XCTAssertFalse(lifecycle.isCurrent(old))
        XCTAssertFalse(lifecycle.beginRecovery(old))
        XCTAssertFalse(lifecycle.finish(old))
        XCTAssertEqual(lifecycle.phase, .recording(current))
        XCTAssertTrue(lifecycle.isCurrent(current))
    }

    func testRecoveryKeepsTheCaptureBusyUntilItIsDone() throws {
        var lifecycle = CaptureLifecycle()
        let id = try XCTUnwrap(lifecycle.begin())
        lifecycle.started(id)
        XCTAssertTrue(lifecycle.beginRecovery(id))
        XCTAssertFalse(lifecycle.beginRecovery(id), "a second failure report is ignored")
        XCTAssertTrue(lifecycle.isRecovering)
        // Record is refused, and a Stop joins the same recovery instead of finding nothing to stop
        XCTAssertNil(lifecycle.begin())
        XCTAssertEqual(lifecycle.requestStop(), .joinRecovery(id))
        XCTAssertEqual(lifecycle.requestStop(), .joinRecovery(id))
        XCTAssertTrue(lifecycle.isRecovering)

        XCTAssertTrue(lifecycle.finish(id))
        let next = try XCTUnwrap(lifecycle.begin())
        XCTAssertNotEqual(id, next)
        // The finished recovery cannot end the new capture
        XCTAssertFalse(lifecycle.finish(id))
        XCTAssertEqual(lifecycle.phase, .starting(next))
    }

    func testAFailureWhileStoppingIsLeftToTheStop() throws {
        var lifecycle = CaptureLifecycle()
        let id = try XCTUnwrap(lifecycle.begin())
        // Not recording yet: a failure is not acted on (the capture checks for it once it has started)
        XCTAssertFalse(lifecycle.beginRecovery(id))
        lifecycle.started(id)
        XCTAssertEqual(lifecycle.requestStop(), .stop(id))
        XCTAssertFalse(lifecycle.beginRecovery(id), "the stop handles it, recovery must not start as well")
        XCTAssertEqual(lifecycle.phase, .stopping(id))
    }

    // MARK: - Keeping the user's files

    func testKeptVideoKeepsMicrophoneFileWhenTheyCannotBeCombined() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-keep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let video = dir.appendingPathComponent("screen.mp4")
        try await makeVideo(at: video)
        // Not real audio: combining must fail, and the file must still survive
        let audio = dir.appendingPathComponent("mic.m4a")
        try Data("not really audio".utf8).write(to: audio)
        let log = dir.appendingPathComponent("device.log")
        try Data("log line".utf8).write(to: log)

        var config = ProcessingConfig(videoURL: video, projectDirectory: dir, keepRawVideo: true,
                                      separateAudioURL: audio, deviceLogURL: log)
        config.recordingStartedAt = Date()
        let result = try await SessionProcessor().process(config: config)

        let kept = try XCTUnwrap(SessionProcessor.keptVideo(in: result.sessionDirectory))
        XCTAssertEqual(kept.pathExtension, "mp4")
        XCTAssertFalse(FileManager.default.fileExists(atPath: video.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.sessionDirectory.appendingPathComponent("ReelBrief_\(result.sessionDirectory.lastPathComponent).mov").path),
                       "no half-written combined video is left behind")

        let folderFiles = try FileManager.default.contentsOfDirectory(at: result.sessionDirectory, includingPropertiesForKeys: nil)
        let audioCopies = ([audio] + folderFiles).filter { $0.lastPathComponent.hasSuffix(".m4a") && FileManager.default.fileExists(atPath: $0.path) }
        XCTAssertEqual(audioCopies.count, 1)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(audioCopies.first), encoding: .utf8), "not really audio")

        // The device log is the user's too: kept recordings leave it alone
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "log line")
    }

    func testWithoutKeepingTheInputsAreDeleted() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-nokeep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let video = dir.appendingPathComponent("screen.mp4")
        try await makeVideo(at: video)
        let audio = dir.appendingPathComponent("mic.m4a")
        try Data("x".utf8).write(to: audio)
        let log = dir.appendingPathComponent("device.log")
        try Data("x".utf8).write(to: log)

        var config = ProcessingConfig(videoURL: video, projectDirectory: dir, keepRawVideo: false,
                                      separateAudioURL: audio, deviceLogURL: log)
        config.recordingStartedAt = Date()
        let result = try await SessionProcessor().process(config: config)

        XCTAssertNil(SessionProcessor.keptVideo(in: result.sessionDirectory))
        for url in [video, audio, log] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    func testKeptVideoKeepsItsFileType() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-keepext-\(UUID().uuidString)")
        let session = dir.appendingPathComponent("2026-12-07_16-12-05")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let video = dir.appendingPathComponent("capture.webm")
        try Data("video".utf8).write(to: video)
        let config = ProcessingConfig(videoURL: video, projectDirectory: dir, keepRawVideo: true)
        try await SessionProcessor.keepRecording(config: config, sessionDirectory: session, words: [])

        XCTAssertTrue(FileManager.default.fileExists(atPath: session.appendingPathComponent("ReelBrief_2026-12-07_16-12-05.webm").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: video.path))
    }

    func testKeepingFailsLoudlyWhenTheVideoCannotBeSaved() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-keepfail-\(UUID().uuidString)")
        let session = dir.appendingPathComponent("2026-12-07_16-12-05")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // The video is not there: neither moving nor copying can work
        let config = ProcessingConfig(videoURL: dir.appendingPathComponent("gone.mp4"), projectDirectory: dir, keepRawVideo: true)
        do {
            try await SessionProcessor.keepRecording(config: config, sessionDirectory: session, words: [])
            XCTFail("a lost video must not be reported as kept")
        } catch {}
    }

    func testUniqueFileURLCountsUpFromTwo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-unique-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("clip.mp4")
        XCTAssertEqual(SessionProcessor.uniqueFileURL(url), url)
        try Data().write(to: url)
        XCTAssertEqual(SessionProcessor.uniqueFileURL(url).lastPathComponent, "clip-2.mp4")
        try Data().write(to: dir.appendingPathComponent("clip-2.mp4"))
        XCTAssertEqual(SessionProcessor.uniqueFileURL(url).lastPathComponent, "clip-3.mp4")
    }
}
