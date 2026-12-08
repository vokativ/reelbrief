import XCTest
@testable import FeedbackCore

final class WhisperArgumentsTests: XCTestCase {
    private func makeArguments(vadModelURL: URL?) -> [String] {
        WhisperRunner.transcriptionArguments(
            wavURL: URL(fileURLWithPath: "/tmp/in.wav"),
            modelURL: URL(fileURLWithPath: "/tmp/ggml-base.en.bin"),
            outPrefix: URL(fileURLWithPath: "/tmp/whisper_out"),
            languageCode: nil,
            prompt: nil,
            vadModelURL: vadModelURL
        )
    }

    func testSilenceDetectorFlagsAddedOnlyWhenFileExists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vad = dir.appendingPathComponent(ModelDownloader.vadModelName)

        // Missing file: old arguments, never pass -vm (whisper-cli would exit with an error).
        let without = makeArguments(vadModelURL: vad)
        XCTAssertFalse(without.contains("--vad"))
        XCTAssertFalse(without.contains("-vm"))
        XCTAssertEqual(without, makeArguments(vadModelURL: nil))

        // Empty file counts as missing.
        FileManager.default.createFile(atPath: vad.path, contents: Data())
        XCTAssertFalse(makeArguments(vadModelURL: vad).contains("--vad"))

        try Data([1, 2, 3]).write(to: vad)
        let with = makeArguments(vadModelURL: vad)
        XCTAssertEqual(Array(with.suffix(3)), ["--vad", "-vm", vad.path])
        XCTAssertEqual(Array(with.dropLast(3)), without)
    }

    func testRetryArgumentsNeverContainSilenceDetector() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vad = dir.appendingPathComponent(ModelDownloader.vadModelName)
        try Data([1, 2, 3]).write(to: vad)

        let plain = WhisperRunner.transcriptionArgumentsWithoutVAD(
            wavURL: URL(fileURLWithPath: "/tmp/in.wav"),
            modelURL: URL(fileURLWithPath: "/tmp/ggml-base.en.bin"),
            outPrefix: URL(fileURLWithPath: "/tmp/whisper_out"),
            languageCode: nil,
            prompt: "Swift, Xcode"
        )
        XCTAssertFalse(plain.contains("--vad"))
        XCTAssertFalse(plain.contains("-vm"))
        XCTAssertEqual(plain.suffix(2), ["--prompt", "Swift, Xcode"])

        // The retry list is exactly the normal list minus the silence detector flags.
        let full = WhisperRunner.transcriptionArguments(
            wavURL: URL(fileURLWithPath: "/tmp/in.wav"),
            modelURL: URL(fileURLWithPath: "/tmp/ggml-base.en.bin"),
            outPrefix: URL(fileURLWithPath: "/tmp/whisper_out"),
            languageCode: nil,
            prompt: "Swift, Xcode",
            vadModelURL: vad
        )
        XCTAssertEqual(Array(full.dropLast(3)), plain)
    }
}
