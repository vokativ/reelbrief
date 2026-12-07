import AVFoundation
import CoreMedia
import CoreVideo
@testable import FeedbackCore
import Foundation
import XCTest

/// The live (while-recording) analysis must give the same answers as the after-recording pipeline.
final class LiveAnalyzerTests: XCTestCase {

    /// Host-clock origin used by the fake "ScreenCaptureKit" samples (any big number works).
    private let hostStart = 5_000.0

    private func bgraBuffer(width: Int, height: Int, boxOn: Bool) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
        let buffer = try XCTUnwrap(pb)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let inBox = boxOn && x >= 400 && x < 600 && y >= 30 && y < 110
                let p = base + y * stride + x * 4
                let v: UInt8 = inBox ? 25 : 235
                p[0] = v; p[1] = v; p[2] = v; p[3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private func sample(_ buffer: CVPixelBuffer, at seconds: Double) throws -> CMSampleBuffer {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 600),
                                        decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer,
                                                 formatDescription: try XCTUnwrap(format),
                                                 sampleTiming: &timing, sampleBufferOut: &out)
        return try XCTUnwrap(out)
    }

    /// Like ScreenCaptureKit: frames only when something changes (here at 0 s and when a box appears at 2 s).
    func testLiveScreenScanFindsTheSameChangeAsTheFileScan() async throws {
        let live = LiveSessionAnalyzer(interval: 0.25)
        live.setRecordingStart(hostSeconds: hostStart)
        let plain = try bgraBuffer(width: 640, height: 360, boxOn: false)
        let box = try bgraBuffer(width: 640, height: 360, boxOn: true)
        live.appendVideo(try sample(plain, at: hostStart + 0.02))
        live.appendVideo(try sample(plain, at: hostStart + 1.0))   // repeated frame
        live.appendVideo(try sample(box, at: hostStart + 2.0))

        let result = await live.finish(durationSec: 4.0)
        XCTAssertNil(result.transcript)
        XCTAssertGreaterThanOrEqual(result.frames.count, 15)
        XCTAssertLessThanOrEqual(result.frames.last!.timeSec, 4.0)
        // Frames are on the recording's clock, in order
        XCTAssertEqual(result.frames.first!.timeSec, 0.02, accuracy: 0.01)
        XCTAssertEqual(zip(result.frames, result.frames.dropFirst()).filter { $0.timeSec >= $1.timeSec }.count, 0)

        let transitions = VisualTimeline.detectTransitions(in: result.frames, sensitivity: .medium)
        XCTAssertEqual(transitions.count, 1)
        XCTAssertEqual(transitions.first!.afterTimeSec, 2.0, accuracy: 0.3)
        XCTAssertNotNil(transitions.first!.region, "the changed box should be localised")
    }

    func testBGRAThumbnailMatchesTheYCbCrOneForGray() throws {
        // Brightness must mean the same thing whichever pixel format the frames arrive in
        let plain = try bgraBuffer(width: 640, height: 360, boxOn: false)
        let thumb = LiveSessionAnalyzer.thumbnail(of: plain)
        XCTAssertEqual(Int(thumb.pixels[0]), 235, accuracy: 1)
        XCTAssertEqual(Int(thumb.chroma?[0] ?? 99), 0, accuracy: 1)   // gray has no colour
    }

    /// Feeds spoken audio through the live speech engine in 20 ms chunks, like the microphone does,
    /// and compares with transcribing the same audio file after the fact.
    func testLiveSpeechMatchesFileTranscription() async throws {
        guard SpeechTranscription.isAppleSpeechAvailable,
              await SpeechTranscription.appleSupports(languageIdentifier: "en-US") else {
            throw XCTSkip("Apple on-device speech isn't available on this Mac")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let aiff = dir.appendingPathComponent("speech.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", aiff.path,
                         "The checkout button does nothing when I click it. Flag this. Also the price label overlaps the icon."]
        try say.run()
        say.waitUntilExit()
        try XCTSkipIf(say.terminationStatus != 0, "`say` couldn't make test audio")

        // Worst case order, as when recording starts: the engine is still getting ready and the recording
        // clock isn't known yet while the first audio arrives. Nothing may be lost.
        let live = LiveSessionAnalyzer()
        live.beginSpeech(languageIdentifier: "en-US", vocabularyHints: [])
        let file = try AVAudioFile(forReading: aiff)
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate * 0.02)
        var position: AVAudioFramePosition = 0
        while position < file.length {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk))
            try file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            let seconds = 1.0 + Double(position) / format.sampleRate
            live.appendMicrophone(try audioSample(buffer, at: hostStart + seconds))
            position += AVAudioFramePosition(buffer.frameLength)
        }
        // The microphone started 1.0 s into the recording
        live.setRecordingStart(hostSeconds: hostStart)
        let duration = 1.0 + Double(file.length) / format.sampleRate
        let result = await live.finish(durationSec: duration)
        let liveWords = try XCTUnwrap(result.transcript?.words)

        let fileOutput = try await SpeechTranscription.transcribe(
            audioURL: aiff, engine: .apple, languageIdentifier: "en-US", vocabularyHints: [],
            whisperPath: "", whisperModelURL: nil, workingDir: dir
        )
        func normalized(_ words: [TranscriptWord]) -> [String] {
            words.map { $0.text.lowercased().trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        }
        XCTAssertEqual(normalized(liveWords), normalized(fileOutput.words))
        XCTAssertTrue(normalized(liveWords).contains("checkout"))
        // Same words, shifted by the 1.0 s the microphone started late
        let first = try XCTUnwrap(liveWords.first), fileFirst = try XCTUnwrap(fileOutput.words.first)
        XCTAssertEqual(first.startSec - fileFirst.startSec, 1.0, accuracy: 0.15)
        // The voice command is still recognised from live words
        XCTAssertEqual(NoteSegmenter.extractVoiceFlags(from: liveWords).flagTimes.count, 1)
    }

    private func audioSample(_ buffer: AVAudioPCMBuffer, at seconds: Double) throws -> CMSampleBuffer {
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: buffer.format.streamDescription, layoutSize: 0,
                                       layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                       formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(buffer.format.sampleRate)),
                                        presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 48_000),
                                        decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                             refcon: nil, formatDescription: try XCTUnwrap(format),
                             sampleCount: CMItemCount(buffer.frameLength), sampleTimingEntryCount: 1,
                             sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                             sampleBufferOut: &out)
        let sample = try XCTUnwrap(out)
        let status = CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil,
                                                                    blockBufferMemoryAllocator: nil, flags: 0,
                                                                    bufferList: buffer.audioBufferList)
        XCTAssertEqual(status, noErr)
        return sample
    }
}
