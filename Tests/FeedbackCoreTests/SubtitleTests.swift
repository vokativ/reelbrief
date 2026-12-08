import XCTest
@testable import FeedbackCore

final class SubtitleTests: XCTestCase {
    private func words(_ text: String, start: Double, step: Double = 0.3) -> [TranscriptWord] {
        text.split(separator: " ").enumerated().map { i, w in
            TranscriptWord(startSec: start + Double(i) * step, endSec: start + Double(i) * step + 0.25, text: String(w))
        }
    }

    func testSrtFormatAndSentenceCues() {
        let w = words("The settings page is slow.", start: 1.0) + words("Why does export do nothing?", start: 4.0)
        let srt = SubtitleWriter.srt(words: w)
        XCTAssertTrue(srt.hasPrefix("1\n00:00:01,000 --> "))
        XCTAssertTrue(srt.contains("\n2\n00:00:04,000 --> "))
        XCTAssertTrue(srt.contains("The settings page is slow.\n"))
        XCTAssertTrue(srt.contains("Why does export do nothing?\n"))
    }

    func testLongSpeechIsSplitIntoShortTwoLineCues() {
        let long = Array(repeating: "word", count: 60).joined(separator: " ")
        let srt = SubtitleWriter.srt(words: words(long, start: 0, step: 0.2))
        for block in srt.components(separatedBy: "\n\n") where !block.isEmpty {
            let lines = block.split(separator: "\n")
            let textLines = lines.dropFirst(2)
            XCTAssertLessThanOrEqual(textLines.count, 2)
            XCTAssertTrue(textLines.allSatisfy { $0.count <= 42 }, block)
        }
    }

    func testOneVeryLongWordMakesNoBlankLine() {
        let word = String(repeating: "a", count: 50)
        let srt = SubtitleWriter.srt(words: [TranscriptWord(startSec: 0, endSec: 1, text: word)])
        XCTAssertFalse(srt.contains("\n\n\n"))
        XCTAssertEqual(srt, "1\n00:00:00,000 --> 00:00:01,000\n\(word)\n\n")
    }

    func testCuesNeverOverlapAndHourTimestamps() {
        XCTAssertEqual(SubtitleWriter.timestamp(3725.5), "01:02:05,500")
        let w = [TranscriptWord(startSec: 0, endSec: 2.0, text: "Hello."),
                 TranscriptWord(startSec: 1.5, endSec: 3.0, text: "Again.")]
        let srt = SubtitleWriter.srt(words: w)
        XCTAssertTrue(srt.contains("00:00:00,000 --> 00:00:01,500"))
    }

    func testCueUnder100msDoesNotOverlapNextCue() {
        let w = [TranscriptWord(startSec: 0.0, endSec: 0.04, text: "Hi."),
                 TranscriptWord(startSec: 0.05, endSec: 0.20, text: "There")]
        let srt = SubtitleWriter.srt(words: w)
        // "start --> end" lines of each cue (fixed-width timestamps compare as text)
        let ranges = srt.components(separatedBy: "\n").filter { $0.contains(" --> ") }
            .map { $0.components(separatedBy: " --> ") }
        XCTAssertEqual(ranges.count, 2)
        XCTAssertLessThanOrEqual(ranges[0][1], ranges[1][0])
    }

    func testWritesNextToVideoWithSameName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = try SubtitleWriter.write(words: words("Hi there.", start: 0), nextTo: dir.appendingPathComponent("Recording_1.mp4"))
        XCTAssertEqual(url?.lastPathComponent, "Recording_1.srt")
        XCTAssertNil(try SubtitleWriter.write(words: [], nextTo: dir.appendingPathComponent("x.mp4")))
    }
}

final class NamingTests: XCTestCase {
    func testVideoIsNamedAfterRecordingStart() {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 7; parts.hour = 16; parts.minute = 12; parts.second = 5
        let date = Calendar.current.date(from: parts)!
        let id = SessionProcessor.makeSessionId(date: date)
        XCTAssertEqual(id, "2026-12-07_16-12-05")
        XCTAssertEqual(SessionProcessor.videoFileName(sessionId: id, ext: "mp4"), "ReelBrief_2026-12-07_16-12-05.mp4")
    }

    func testFindsKeptVideoUnderNewAndOldNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertNil(SessionProcessor.keptVideo(in: dir))
        FileManager.default.createFile(atPath: dir.appendingPathComponent("recording.mp4").path, contents: Data())
        XCTAssertEqual(SessionProcessor.keptVideo(in: dir)?.lastPathComponent, "recording.mp4")
    }
}
