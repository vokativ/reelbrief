import CoreGraphics
import FeedbackCore
import Foundation
import XCTest

final class FeedbackCoreTests: XCTestCase {

    // MARK: - Helpers

    private func makeSolidImage(
        width: Int,
        height: Int,
        red: CGFloat,
        green: CGFloat,
        blue: CGFloat,
        overlayRect: CGRect? = nil,
        overlayColor: (CGFloat, CGFloat, CGFloat)? = nil
    ) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw FeedbackError.imageProcessingFailed("Failed to create test CGContext")
        }

        ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        if let rect = overlayRect, let (or, og, ob) = overlayColor {
            ctx.setFillColor(CGColor(red: or, green: og, blue: ob, alpha: 1.0))
            ctx.fill(rect)
        }

        guard let img = ctx.makeImage() else {
            throw FeedbackError.imageProcessingFailed("Failed to make test CGImage")
        }
        return img
    }

    // MARK: - Whisper JSON Parsing & Segment Coalescing

    func testParseWhisperJSONAndFilterBlankAudio() throws {
        let json = """
        {
          "result": { "language": "en" },
          "transcription": [
            {
              "timestamps": { "from": "00:00:00,000", "to": "00:00:02,000" },
              "offsets": { "from": 0, "to": 2000 },
              "text": " [BLANK_AUDIO] "
            },
            {
              "timestamps": { "from": "00:00:03,500", "to": "00:00:06,250" },
              "offsets": { "from": 3500, "to": 6250 },
              "text": " The submit button looks misaligned. "
            },
            {
              "timestamps": { "from": "00:00:10,000", "to": "00:00:13,100" },
              "offsets": { "from": 10000, "to": 13100 },
              "text": " Now a red error modal popped up."
            }
          ]
        }
        """.data(using: .utf8)!

        let segments = try WhisperRunner.parseWhisperJSON(json)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].startSec, 3.5, accuracy: 0.001)
        XCTAssertEqual(segments[0].endSec, 6.25, accuracy: 0.001)
        XCTAssertEqual(segments[0].text, "The submit button looks misaligned.")
        XCTAssertEqual(segments[1].startSec, 10.0, accuracy: 0.001)
        XCTAssertEqual(segments[1].endSec, 13.1, accuracy: 0.001)
        XCTAssertEqual(segments[1].text, "Now a red error modal popped up.")
    }

    func testCoalesceSegmentsRespectsGapAndMaxWindow() {
        let raw = [
            TranscriptSegment(startSec: 1.0, endSec: 3.0, text: "First part"),
            TranscriptSegment(startSec: 3.8, endSec: 6.0, text: "second part"),
            TranscriptSegment(startSec: 7.0, endSec: 11.5, text: "third part"),
            // Gap < 2.0s, but span 15.0 - 1.0 = 14.0 > 12.0s maxWindow -> must split
            TranscriptSegment(startSec: 12.5, endSec: 15.0, text: "new window"),
            // Gap >= 2.0s -> must split
            TranscriptSegment(startSec: 18.0, endSec: 20.0, text: "after pause")
        ]

        let coalesced = WhisperRunner.coalesceSegments(raw, maxGapSec: 2.0, maxWindowSec: 12.0)
        XCTAssertEqual(coalesced.count, 3)
        XCTAssertEqual(coalesced[0].startSec, 1.0, accuracy: 0.001)
        XCTAssertEqual(coalesced[0].endSec, 11.5, accuracy: 0.001)
        XCTAssertEqual(coalesced[0].text, "First part second part third part")

        XCTAssertEqual(coalesced[1].startSec, 12.5, accuracy: 0.001)
        XCTAssertEqual(coalesced[1].endSec, 15.0, accuracy: 0.001)
        XCTAssertEqual(coalesced[1].text, "new window")

        XCTAssertEqual(coalesced[2].startSec, 18.0, accuracy: 0.001)
        XCTAssertEqual(coalesced[2].endSec, 20.0, accuracy: 0.001)
        XCTAssertEqual(coalesced[2].text, "after pause")
    }

    // MARK: - Multi-Offset Candidate Timestamps

    func testCandidateTimestampsClampingAndDeduplication() {
        // Normal mid-video timestamp: all 4 offsets distinct
        let mid = FrameExtractor.candidateTimestamps(for: 14.0, videoDurationSec: 30.0)
        XCTAssertEqual(mid.map(\.label), ["t-6s", "t-3s", "t-1s", "t"])
        XCTAssertEqual(mid.map(\.timestampSec), [8.0, 11.0, 13.0, 14.0])

        // Near t = 0: t-6s, t-3s, t-1s all clamp to 0 -> deduplicated to just one 0.0 plus t=0.8
        let early = FrameExtractor.candidateTimestamps(for: 0.8, videoDurationSec: 20.0)
        XCTAssertEqual(early.count, 2)
        XCTAssertEqual(early[0].timestampSec, 0.0, accuracy: 0.001)
        XCTAssertEqual(early[1].label, "t")
        XCTAssertEqual(early[1].timestampSec, 0.8, accuracy: 0.001)

        // At t = 0.0: only a single frame at 0.0
        let zero = FrameExtractor.candidateTimestamps(for: 0.0, videoDurationSec: 20.0)
        XCTAssertEqual(zero.count, 1)
        XCTAssertEqual(zero[0].label, "t")
        XCTAssertEqual(zero[0].timestampSec, 0.0, accuracy: 0.001)
    }

    // MARK: - Image Diffing

    func testIdenticalFramesNoChange() throws {
        let imgA = try makeSolidImage(width: 1280, height: 720, red: 0.12, green: 0.14, blue: 0.18)
        let imgB = try makeSolidImage(width: 1280, height: 720, red: 0.12, green: 0.14, blue: 0.18)

        let score = try ImageDiffAndStitcher.computeDiff(lhs: imgA, rhs: imgB)
        XCTAssertEqual(score.meanDiff, 0.0, accuracy: 0.0001)
        XCTAssertEqual(score.maxTileDiff, 0.0, accuracy: 0.0001)
        XCTAssertFalse(ImageDiffAndStitcher.isVisualChange(score, sensitivity: .high))
        XCTAssertFalse(ImageDiffAndStitcher.isVisualChange(score, sensitivity: .medium))
        XCTAssertFalse(ImageDiffAndStitcher.isVisualChange(score, sensitivity: .low))
    }

    func testSmallCursorJitterIgnored() throws {
        // 16x16 white cursor moving on a 1280x720 dark UI should NOT trigger change at medium/low
        let imgA = try makeSolidImage(
            width: 1280,
            height: 720,
            red: 0.12,
            green: 0.14,
            blue: 0.18,
            overlayRect: CGRect(x: 400, y: 300, width: 16, height: 16),
            overlayColor: (1.0, 1.0, 1.0)
        )
        let imgB = try makeSolidImage(
            width: 1280,
            height: 720,
            red: 0.12,
            green: 0.14,
            blue: 0.18,
            overlayRect: CGRect(x: 430, y: 310, width: 16, height: 16),
            overlayColor: (1.0, 1.0, 1.0)
        )

        let score = try ImageDiffAndStitcher.computeDiff(lhs: imgA, rhs: imgB)
        XCTAssertFalse(
            ImageDiffAndStitcher.isVisualChange(score, sensitivity: .medium),
            "Cursor jitter should not trigger medium sensitivity (score=\(score))"
        )
        XCTAssertFalse(
            ImageDiffAndStitcher.isVisualChange(score, sensitivity: .low),
            "Cursor jitter should not trigger low sensitivity (score=\(score))"
        )
    }

    func testModalOrBoxChangeDetected() throws {
        // A 360x220 bright error modal appearing in the center of a 1280x720 screen MUST trigger change
        let imgBefore = try makeSolidImage(width: 1280, height: 720, red: 0.12, green: 0.14, blue: 0.18)
        let imgAfter = try makeSolidImage(
            width: 1280,
            height: 720,
            red: 0.12,
            green: 0.14,
            blue: 0.18,
            overlayRect: CGRect(x: 460, y: 250, width: 360, height: 220),
            overlayColor: (0.92, 0.22, 0.22)
        )

        let score = try ImageDiffAndStitcher.computeDiff(lhs: imgBefore, rhs: imgAfter)
        XCTAssertTrue(
            ImageDiffAndStitcher.isVisualChange(score, sensitivity: .medium),
            "Modal appearance must trigger medium sensitivity (score=\(score))"
        )
        XCTAssertTrue(
            ImageDiffAndStitcher.isVisualChange(score, sensitivity: .low),
            "Modal appearance must trigger low sensitivity (score=\(score))"
        )
    }

    // MARK: - Side-by-Side PNG Stitching

    func testSideBySidePNGStitchingDimensionsAndValidity() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("feedback-stitch-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let before = try makeSolidImage(width: 640, height: 360, red: 0.15, green: 0.2, blue: 0.3)
        let after = try makeSolidImage(
            width: 640,
            height: 360,
            red: 0.15,
            green: 0.2,
            blue: 0.3,
            overlayRect: CGRect(x: 160, y: 90, width: 320, height: 180),
            overlayColor: (0.95, 0.3, 0.3)
        )

        let outURL = tempDir.appendingPathComponent("side_by_side.png")
        let composite = try ImageDiffAndStitcher.renderSideBySide(
            beforeImage: before,
            beforeLabel: "BEFORE · 00:08 (t-6s)",
            afterImage: after,
            afterLabel: "AFTER · 00:14 (t)",
            to: outURL
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        // Reload from disk to confirm valid PNG encoding
        let reloaded = try ImageDiffAndStitcher.loadCGImage(from: outURL)
        XCTAssertEqual(reloaded.width, composite.width)
        XCTAssertEqual(reloaded.height, composite.height)
        // Expected width: 640 * 2 + 4px divider = 1284
        XCTAssertEqual(reloaded.width, 1284)
        // Expected height: 360 + headerH (at least 40)
        XCTAssertGreaterThanOrEqual(reloaded.height, 400)
    }

    // MARK: - Markdown Report & Atomic `latest` Symlink

    func testMarkdownReportAndAtomicLatestSymlink() throws {
        let tempProject = FileManager.default.temporaryDirectory
            .appendingPathComponent("feedback-report-test-\(UUID().uuidString)", isDirectory: true)
        let feedbackRoot = tempProject.appendingPathComponent("feedback", isDirectory: true)
        let session1Dir = feedbackRoot.appendingPathComponent("2026-12-05_10-00-00", isDirectory: true)
        let session2Dir = feedbackRoot.appendingPathComponent("2026-12-05_10-05-00", isDirectory: true)
        try FileManager.default.createDirectory(at: session1Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: session2Dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempProject) }

        let moment1 = FeedbackMoment(
            index: 1,
            startSec: 2.0,
            endSec: 5.5,
            text: "Header padding is tight.",
            hasVisualChange: false,
            diffScore: 0.001,
            maxTileDiff: 0.004,
            screenshotRelativePath: "screenshots/01_00-03.png",
            isSideBySide: false,
            beforeTimestampSec: nil,
            afterTimestampSec: 3.75,
            reusedPreviousScreenshot: false
        )
        let moment2 = FeedbackMoment(
            index: 2,
            startSec: 10.0,
            endSec: 14.0,
            text: "Clicking save shows an error toast.",
            hasVisualChange: true,
            diffScore: 0.085,
            maxTileDiff: 0.42,
            screenshotRelativePath: "screenshots/02_00-12_change.png",
            isSideBySide: true,
            beforeTimestampSec: 6.0,
            afterTimestampSec: 12.0,
            reusedPreviousScreenshot: false
        )

        let meta1 = SessionMetadata(
            sessionId: "2026-12-05_10-00-00",
            createdAt: "2026-12-05T10:00:00Z",
            durationSec: 16.0,
            sensitivity: .medium,
            momentCount: 2,
            visualChangeCount: 1,
            moments: [moment1, moment2],
            rawTranscript: [
                TranscriptSegment(startSec: 2.0, endSec: 5.5, text: "Header padding is tight."),
                TranscriptSegment(startSec: 10.0, endSec: 14.0, text: "Clicking save shows an error toast.")
            ]
        )

        let res1 = try MarkdownReportWriter.writeReports(
            metadata: meta1,
            sessionDirectory: session1Dir,
            feedbackRootDirectory: feedbackRoot
        )

        let feedbackMD = try String(contentsOf: res1.feedbackMD, encoding: .utf8)
        XCTAssertTrue(feedbackMD.contains("ReelBrief"))
        XCTAssertTrue(feedbackMD.contains("[Static Screen]"))
        XCTAssertTrue(feedbackMD.contains("[Visual Change Detected]"))
        XCTAssertTrue(feedbackMD.contains("screenshots/01_00-03.png"))
        XCTAssertTrue(feedbackMD.contains("screenshots/02_00-12_change.png"))
        XCTAssertTrue(feedbackMD.contains("Header padding is tight."))
        XCTAssertTrue(feedbackMD.contains(".gitignore"))
        XCTAssertTrue(feedbackMD.contains("feedback/"))

        let prompt = SessionProcessor.agentPrompt(for: tempProject)
        XCTAssertTrue(prompt.contains("ReelBrief"))
        XCTAssertTrue(prompt.contains("feedback/latest/FEEDBACK.md"))
        XCTAssertTrue(prompt.contains("feedback/latest/screenshots/"))
        XCTAssertTrue(prompt.contains("feedback/latest/transcript.md"))
        XCTAssertTrue(prompt.contains("feedback/latest/session.json"))
        XCTAssertTrue(prompt.contains("BEFORE | AFTER"))
        XCTAssertTrue(prompt.contains(".gitignore"))
        XCTAssertTrue(prompt.contains("feedback/"))

        XCTAssertTrue(ModelDownloader.defaultModelsDirectory.path.hasSuffix("ReelBrief/models"))

        let transcriptMD = try String(contentsOf: res1.transcriptMD, encoding: .utf8)
        XCTAssertTrue(transcriptMD.contains("[00:02 – 00:05]"))
        XCTAssertTrue(transcriptMD.contains("Clicking save shows an error toast."))

        let jsonData = try Data(contentsOf: res1.sessionJSON)
        let decoded = try JSONDecoder().decode(SessionMetadata.self, from: jsonData)
        XCTAssertEqual(decoded, meta1)

        // Verify symlink points to session1
        let dest1 = try FileManager.default.destinationOfSymbolicLink(atPath: res1.latestSymlink.path)
        XCTAssertEqual(dest1, "2026-12-05_10-00-00")

        // Atomically update symlink to session2
        let meta2 = SessionMetadata(
            sessionId: "2026-12-05_10-05-00",
            createdAt: "2026-12-05T10:05:00Z",
            durationSec: 8.0,
            sensitivity: .medium,
            momentCount: 0,
            visualChangeCount: 0,
            moments: [],
            rawTranscript: []
        )
        let res2 = try MarkdownReportWriter.writeReports(
            metadata: meta2,
            sessionDirectory: session2Dir,
            feedbackRootDirectory: feedbackRoot
        )
        let dest2 = try FileManager.default.destinationOfSymbolicLink(atPath: res2.latestSymlink.path)
        XCTAssertEqual(dest2, "2026-12-05_10-05-00")
    }

    // MARK: - Mobile Device Mode Log Slicer

    func testAndroidLogcatParsingWindowingAndErrorHighlight() {
        let startEpoch: Double = 1733400000.0
        let sampleLogcat = """
        --------- beginning of main
        1733400001.000000  1000  1001 I SurfaceFlinger : noisy frame info
        1733400002.000000  1000  1002 I CheckoutVM : User opened cart
        1733400008.500000  1000  1002 I CheckoutVM : Tapped Pay Now
        1733400009.250000  1000  1002 E OkHttp : HTTP 500 Internal Server Error
        1733400011.000000  1000  1002 W CheckoutVM : Retry dialog shown
        1733400020.000000  1000  1002 I CheckoutVM : Too late for window
        """

        let entries = LogSlicer.parse(
            contents: sampleLogcat,
            platform: .androidLogcat,
            recordingStartEpoch: startEpoch
        )
        // SurfaceFlinger non-error noise should be filtered out -> 5 entries left
        XCTAssertEqual(entries.count, 5)

        // Slice around t = 10.0s -> [2.0s, 12.0s] includes 2.0, 8.5, 9.25, 11.0 (excludes 20.0)
        let sliced = LogSlicer.slice(entries: entries, around: 10.0)
        XCTAssertEqual(sliced.count, 4)
        XCTAssertEqual(sliced.filter(\.isError).count, 1)
        XCTAssertEqual(sliced.first(where: \.isError)?.tag, "OkHttp")
        XCTAssertEqual(sliced.first(where: \.isError)?.level, "ERROR")
    }

    func testIOSNdjsonParsingAndCollapsibleMarkdownLogs() throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        let startDate = formatter.date(from: "2026-12-05 14:00:00.000000+0000")!
        let startEpoch = startDate.timeIntervalSince1970

        let sampleNdjson = """
        {"timestamp":"2026-12-05 14:00:04.000000+0000","messageType":"Default","subsystem":"com.apple.runningboard","eventMessage":"noisy assertion"}
        {"timestamp":"2026-12-05 14:00:06.500000+0000","messageType":"Info","subsystem":"com.example.shop","eventMessage":"Submitting payment"}
        {"timestamp":"2026-12-05 14:00:08.250000+0000","messageType":"Error","subsystem":"com.example.shop","eventMessage":"Payment failed with HTTP 500"}
        {"timestamp":"2026-12-05 14:00:25.000000+0000","messageType":"Info","subsystem":"com.example.shop","eventMessage":"Out of window"}
        """

        let entries = LogSlicer.parse(
            contents: sampleNdjson,
            platform: .iosNdjson,
            recordingStartEpoch: startEpoch
        )
        XCTAssertEqual(entries.count, 3)

        let sliced = LogSlicer.slice(entries: entries, around: 10.0)
        XCTAssertEqual(sliced.count, 2)
        XCTAssertEqual(sliced.filter(\.isError).count, 1)

        let moment = FeedbackMoment(
            index: 1,
            startSec: 9.0,
            endSec: 11.0,
            text: "Payment failed right after tapping Pay.",
            hasVisualChange: true,
            diffScore: 0.12,
            maxTileDiff: 0.45,
            screenshotRelativePath: "screenshots/01_00-10_change.png",
            isSideBySide: true,
            beforeTimestampSec: 4.0,
            afterTimestampSec: 10.0,
            reusedPreviousScreenshot: false,
            logSnippet: sliced
        )
        let meta = SessionMetadata(
            sessionId: "2026-12-05_14-00-00",
            createdAt: "2026-12-05T14:00:00Z",
            durationSec: 15.0,
            sensitivity: .medium,
            momentCount: 1,
            visualChangeCount: 1,
            moments: [moment],
            rawTranscript: [],
            sourceLabel: "iOS Simulator · iPhone 16"
        )
        let md = MarkdownReportWriter.renderFeedbackMarkdown(metadata: meta)
        XCTAssertTrue(md.contains("iOS Simulator · iPhone 16"))
        XCTAssertTrue(md.contains("<details>"))
        XCTAssertTrue(md.contains("Device Logs (00:02 – 00:12 · 1 error)"))
        XCTAssertTrue(md.contains("Payment failed with HTTP 500"))
    }

    // MARK: - Frame Cache Quantization & Reuse

    func testFrameCacheKeyQuantizationAndCacheHitSkipsFFmpeg() async throws {
        // 0.25s quantization buckets
        XCTAssertEqual(FrameExtractor.frameCacheKey(for: 10.02), FrameExtractor.frameCacheKey(for: 10.10))
        XCTAssertNotEqual(FrameExtractor.frameCacheKey(for: 10.00), FrameExtractor.frameCacheKey(for: 10.50))

        // Populate cache for all 4 candidate timestamps of t = 14.0s (8, 11, 13, 14)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("feedback-frame-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var cache: [Int: URL] = [:]
        for ts in [8.0, 11.0, 13.0, 14.0] {
            let dummyURL = tempDir.appendingPathComponent("cached_\(Int(ts)).png")
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: dummyURL)
            cache[FrameExtractor.frameCacheKey(for: ts)] = dummyURL
        }

        // Using a nonexistent ffmpeg binary proves all 4 candidates hit the cache without spawning ffmpeg
        let frames = try await FrameExtractor.extractCandidateFrames(
            videoURL: tempDir.appendingPathComponent("nonexistent.mp4"),
            targetTimeSec: 14.0,
            videoDurationSec: 30.0,
            into: tempDir,
            prefix: "m01",
            ffmpegPath: "/nonexistent/ffmpeg",
            frameCache: &cache
        )
        XCTAssertEqual(frames.count, 4)
        XCTAssertEqual(frames.map(\.imageURL.lastPathComponent), [
            "cached_8.png",
            "cached_11.png",
            "cached_13.png",
            "cached_14.png"
        ])
    }

    // MARK: - Dependency Checker

    func testDependencyStatusMissingCombinations() {
        let ready = DependencyStatus(
            hasFFmpeg: true,
            hasFFprobe: true,
            hasWhisperCLI: true,
            hasADB: true,
            hasScrcpy: true,
            hasSimctl: true
        )
        XCTAssertTrue(ready.isFeedbackReady)
        XCTAssertTrue(ready.isAndroidReady)
        XCTAssertEqual(ready.missingFeedbackPackages, [])
        XCTAssertEqual(ready.missingAndroidPackages, [])
        XCTAssertNil(ready.brewInstallCommand)
        XCTAssertNil(ready.aiInstallPrompt)

        let missingBoth = DependencyStatus(
            hasFFmpeg: false,
            hasFFprobe: false,
            hasWhisperCLI: false,
            hasADB: false,
            hasScrcpy: false,
            hasSimctl: false
        )
        XCTAssertFalse(missingBoth.isFeedbackReady)
        XCTAssertEqual(missingBoth.missingFeedbackPackages, ["ffmpeg", "whisper-cpp"])
        XCTAssertEqual(missingBoth.missingAndroidPackages, ["android-platform-tools", "scrcpy"])
        XCTAssertEqual(missingBoth.brewInstallCommand, "brew install ffmpeg whisper-cpp")
        XCTAssertTrue(missingBoth.aiInstallPrompt?.contains("brew install ffmpeg whisper-cpp") == true)

        let missingWhisperOnly = DependencyStatus(
            hasFFmpeg: true,
            hasFFprobe: true,
            hasWhisperCLI: false,
            hasADB: true,
            hasScrcpy: false,
            hasSimctl: false
        )
        XCTAssertFalse(missingWhisperOnly.isFeedbackReady)
        XCTAssertEqual(missingWhisperOnly.missingFeedbackPackages, ["whisper-cpp"])
        XCTAssertEqual(missingWhisperOnly.missingAndroidPackages, ["scrcpy"])
        XCTAssertEqual(missingWhisperOnly.brewInstallCommand, "brew install whisper-cpp")
    }

    func testDependencyCheckerFilesystemScan() throws {
        let tempBin = FileManager.default.temporaryDirectory
            .appendingPathComponent("reelbrief-dep-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBin) }

        func makeExecutable(_ name: String) throws {
            let file = tempBin.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }

        try makeExecutable("ffmpeg")
        try makeExecutable("ffprobe")
        try makeExecutable("adb")

        let status = DependencyChecker.check(
            searchDirectories: [tempBin.path],
            xcrunPath: "/nonexistent/xcrun"
        )
        XCTAssertTrue(status.hasFFmpeg)
        XCTAssertTrue(status.hasFFprobe)
        XCTAssertFalse(status.hasWhisperCLI)
        XCTAssertTrue(status.hasADB)
        XCTAssertFalse(status.hasScrcpy)
        XCTAssertFalse(status.hasSimctl)
        XCTAssertEqual(status.missingFeedbackPackages, ["whisper-cpp"])
    }
}
