import AVFoundation
import CoreGraphics
import CoreVideo
@testable import FeedbackCore
import Foundation
import XCTest

final class PerformanceTests: XCTestCase {
    func testIOSSyslogNormalizerThroughputAndCorrectness() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let refDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 0, minute: 46, second: 20))!

        var lines: [String] = []
        lines.reserveCapacity(5000)
        for i in 0..<5000 {
            let sec = i % 60
            let micros = (i * 197) % 1_000_000
            if i % 250 == 0 {
                lines.append("[connected:00000000-0000000000000000]")
            } else if i % 7 == 0 {
                lines.append(String(
                    format: "Dec 30 00:46:%02d.%06d MyApp(com.example.myapp)[412] <Error>: Failed \"save\" #%d at C:\\path\\file",
                    sec, micros, i
                ))
            } else {
                lines.append(String(
                    format: "Dec 30 00:46:%02d.%06d MyAppHelper()[73] <Notice>: album sync tick %d",
                    sec, micros, i
                ))
            }
        }
        let input = lines.joined(separator: "\n")

        let start = CFAbsoluteTimeGetCurrent()
        let ndjson = IOSSyslogNormalizer.normalize(contents: input, referenceDate: refDate, timeZone: tz)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        let outLines = ndjson.split(separator: "\n")
        XCTAssertEqual(outLines.count, 5000 - 20)
        XCTAssertTrue(outLines.first?.contains("\"timestamp\":\"2026-12-30 00:46:01.") == true)
        XCTAssertLessThan(elapsedMs, 1000.0, "IOSSyslogNormalizer took \(String(format: "%.1f", elapsedMs)) ms")
        print(String(format: "[perf] IOSSyslogNormalizer 5,000 lines: %.1f ms", elapsedMs))
    }

    func testLogSlicerFastTimestampExactSubsecondAccuracy() {
        var cal = Calendar(identifier: .gregorian)
        let samples: [(String, Int, Int, Int, Int, Int, Int, Double, Int)] = [
            ("2026-12-30 00:46:18.311954+0800", 2026, 12, 30, 0, 46, 18, 0.311954, 8 * 3600),
            ("2026-07-15 14:22:05.004500-0500", 2026, 7, 15, 14, 22, 5, 0.004500, -5 * 3600),
            ("2026-01-01 00:00:00.000001+0000", 2026, 1, 1, 0, 0, 0, 0.000001, 0),
            ("2026-11-01 01:30:45.123456+0530", 2026, 11, 1, 1, 30, 45, 0.123456, 5 * 3600 + 30 * 60),
            ("2026-03-08 03:15:00.999000-0700", 2026, 3, 8, 3, 15, 0, 0.999000, -7 * 3600)
        ]
        for (raw, y, mo, d, h, mi, s, frac, offset) in samples {
            cal.timeZone = TimeZone(secondsFromGMT: offset)!
            let base = cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
            let expected = base.timeIntervalSince1970 + frac
            let actual = LogSlicer.parseFastIOSTimestamp(raw)
            XCTAssertNotNil(actual, "fast parser returned nil for \(raw)")
            // Preserves full microsecond precision (DateFormatter truncates to milliseconds).
            XCTAssertEqual(actual ?? 0, expected, accuracy: 1e-6, "mismatch for \(raw)")
        }
    }

    func testLogSlicerParsingThroughputAndFiltering() {
        var iosLines: [String] = []
        iosLines.reserveCapacity(5000)
        for i in 0..<5000 {
            let sec = i % 60
            let micros = (i * 131) % 1_000_000
            if i % 5 == 0 {
                iosLines.append(String(
                    format: "{\"timestamp\":\"2026-12-30 01:30:%02d.%06d+0800\",\"messageType\":\"Error\",\"subsystem\":\"app.example\",\"processImagePath\":\"/Example\",\"eventMessage\":\"Request failed: HTTP 500 #%d\"}",
                    sec, micros, i
                ))
            } else {
                iosLines.append(String(
                    format: "{\"timestamp\":\"2026-12-30 01:30:%02d.%06d+0800\",\"messageType\":\"Debug\",\"subsystem\":\"\",\"processImagePath\":\"/SpringBoard\",\"eventMessage\":\"noisy event %d\"}",
                    sec, micros, i
                ))
            }
        }
        let iosInput = iosLines.joined(separator: "\n")

        let iosStart = CFAbsoluteTimeGetCurrent()
        let iosEntries = LogSlicer.parse(contents: iosInput, platform: .iosNdjson, recordingStartEpoch: nil)
        let iosMs = (CFAbsoluteTimeGetCurrent() - iosStart) * 1000.0
        XCTAssertEqual(iosEntries.count, 1000)
        XCTAssertTrue(iosEntries.allSatisfy(\.isError))
        XCTAssertLessThan(iosMs, 1000.0)
        print(String(format: "[perf] LogSlicer iOS NDJSON 5,000 lines: %.1f ms", iosMs))

        var androidLines: [String] = []
        androidLines.reserveCapacity(5000)
        for i in 0..<5000 {
            if i % 5 == 0 {
                androidLines.append(String(format: "1798566057.%06d  1000  1000 E ExampleApp: HTTP 500 error #%d", i * 100, i))
            } else {
                androidLines.append(String(format: "1798566057.%06d  1000  1000 D SurfaceFlinger: frame %d", i * 100, i))
            }
        }
        let androidInput = androidLines.joined(separator: "\n")

        let androidStart = CFAbsoluteTimeGetCurrent()
        let androidEntries = LogSlicer.parse(contents: androidInput, platform: .androidLogcat, recordingStartEpoch: nil)
        let androidMs = (CFAbsoluteTimeGetCurrent() - androidStart) * 1000.0
        XCTAssertEqual(androidEntries.count, 1000)
        XCTAssertTrue(androidEntries.allSatisfy(\.isError))
        XCTAssertLessThan(androidMs, 1000.0)
        print(String(format: "[perf] LogSlicer Android logcat 5,000 lines: %.1f ms", androidMs))
    }

    func testImageDiffThroughputAndEquivalence() {
        let w = LumaFrame.defaultWidth
        let h = LumaFrame.defaultHeight
        let pxA = [UInt8](repeating: 180, count: w * h)
        var pxB = pxA
        let chA = [UInt8](repeating: 4, count: w * h)
        var chB = chA
        for y in 30..<60 {
            for x in 60..<110 {
                pxB[y * w + x] = 40
                chB[y * w + x] = 45
            }
        }
        let frameA = LumaFrame(timeSec: 0, width: w, height: h, pixels: pxA, chroma: chA)
        let frameB = LumaFrame(timeSec: 1, width: w, height: h, pixels: pxB, chroma: chB)
        let lumaOnlyA = LumaFrame(timeSec: 0, width: w, height: h, pixels: pxA)
        let lumaOnlyB = LumaFrame(timeSec: 1, width: w, height: h, pixels: pxB)

        let start = CFAbsoluteTimeGetCurrent()
        var lastScore: ImageDiffScore = .zero
        var lastRegion: NormalizedRect?
        for i in 0..<500 {
            if i % 2 == 0 {
                lastScore = ImageDiff.computeDiff(frameA, frameB)
                lastRegion = ImageDiff.changedRegion(frameA, frameB)
            } else {
                lastScore = ImageDiff.computeDiff(lumaOnlyA, lumaOnlyB)
                lastRegion = ImageDiff.changedRegion(lumaOnlyA, lumaOnlyB)
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        XCTAssertGreaterThan(lastScore.meanDiff, 0.05)
        XCTAssertNotNil(lastRegion)
        print(String(format: "[perf] ImageDiff 500x computeDiff+changedRegion: %.1f ms", elapsedMs))
    }

    func testFrameExtractorReusesAssetAndResetsTolerance() async throws {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("reelbrief-extractor-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        // Write a tiny 1-second 320x240 MP4 video.
        let writer = try AVAssetWriter(outputURL: tmpURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 240
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 240
            ]
        )
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for i in 0..<10 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buf = pb!
            CVPixelBufferLockBaseAddress(buf, [])
            let ptr = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
            let bytes = CVPixelBufferGetBytesPerRow(buf) * 240
            memset(ptr, Int32((i * 25) % 255), bytes)
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: Int64(i), timescale: 10))
        }
        input.markAsFinished()
        await withCheckedContinuation { cont in
            writer.finishWriting { cont.resume() }
        }
        XCTAssertEqual(writer.status, .completed)

        let extractor = MediaReader.makeFrameExtractor(for: tmpURL)
        // Include an out-of-bounds time (5.0s) followed by valid in-range times to confirm tolerance reset.
        let extracted = try await extractor.frames(at: [0.0, 5.0, 0.5])
        XCTAssertNotNil(extracted[0.0])
        XCTAssertNotNil(extracted[0.5])
        let single = try await MediaReader.frames(from: tmpURL, at: [0.5])
        XCTAssertEqual(extracted[0.5]?.width, single[0.5]?.width)
        XCTAssertEqual(extracted[0.5]?.height, single[0.5]?.height)
    }
}
