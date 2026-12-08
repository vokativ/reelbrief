import FeedbackCore
import Foundation
import XCTest

final class ReportTests: XCTestCase {

    private func sampleMetadata() -> SessionMetadata {
        let click = SessionEvent(timeSec: 3.0, kind: .click, x: 100, y: 200, appName: "Safari",
                                 windowTitle: "Settings · MyApp", elementLabel: "“Save” button")
        let note1 = FeedbackNote(
            index: 1, startSec: 1, endSec: 6,
            text: "When I click save nothing happens.",
            isFlagged: true, flagTimesSec: [5],
            steps: [click],
            shots: [FeedbackShot(kind: .change, reason: .flag, timeSec: 4, beforeTimeSec: 3,
                                 imagePath: "screenshots/01a-after.png", beforeImagePath: "screenshots/01a-before.png",
                                 contextImagePath: "screenshots/01a-context.png", isZoomedCrop: true, click: click)],
            appName: "Safari", windowTitle: "Settings · MyApp"
        )
        let note2 = FeedbackNote(
            index: 2, startSec: 10, endSec: 12, text: "Um, okay, let me go back.",
            shots: [FeedbackShot(kind: .still, reason: .context, timeSec: 11, imagePath: "screenshots/02a.png")]
        )
        let note3 = FeedbackNote(
            index: 3, startSec: 20, endSec: 20, text: "", isFlagged: true, flagTimesSec: [20],
            shots: [FeedbackShot(kind: .still, reason: .flag, timeSec: 20, imagePath: "screenshots/03a.png")]
        )
        return SessionMetadata(
            sessionId: "2026-12-07_10-00-00",
            createdAt: "2026-12-07T09:00:00Z",
            durationSec: 25,
            sensitivity: .medium,
            notes: [note1, note2, note3],
            rawTranscript: [TranscriptSegment(startSec: 1, endSec: 6, text: "When I click save nothing happens.")],
            events: [click, SessionEvent(timeSec: 5, kind: .flag, flagSource: .hotkey)],
            sourceLabel: "Desktop"
        )
    }

    func testFeedbackMarkdownIsIssueFirstAndReadable() {
        let md = MarkdownReportWriter.renderFeedbackMarkdown(metadata: sampleMetadata())
        XCTAssertTrue(md.contains("## For the AI assistant — read this first"))
        XCTAssertTrue(md.contains("Make an issue list first"))
        XCTAssertTrue(md.contains("| 1 | 00:01 | 🚩 | When I click save nothing happens. |"))
        XCTAssertTrue(md.contains("## Note 1 · 00:01–00:06 · 🚩 Flagged"))
        XCTAssertTrue(md.contains("**Where:** Safari — “Settings · MyApp”"))
        XCTAssertTrue(md.contains("1. `00:03` Clicked “Save” button in Safari — “Settings · MyApp”"))
        XCTAssertTrue(md.contains("Before: ![1a before 00:03](screenshots/01a-before.png)"))
        XCTAssertTrue(md.contains("Whole screen: ![1a whole screen 00:04](screenshots/01a-context.png)"))
        XCTAssertTrue(md.contains("Red ring = clicked “Save” button."))
        XCTAssertTrue(md.contains("_Flagged without a spoken comment — look at the screenshot._"))
        XCTAssertTrue(md.contains("3 notes (2 flagged 🚩)"))
        // Diff scores and sensitivity are noise for an AI: they live in session.json only
        XCTAssertFalse(md.contains("mean diff"))
        XCTAssertFalse(md.contains("Sensitivity"))
    }

    func testModelSuggestedTypesAreMarkedAsHints() {
        var meta = sampleMetadata()
        meta.notes[0].kind = .bug
        meta.notes[0].kindSource = .reviewer
        meta.notes[1].kind = .idea
        meta.notes[1].kindSource = .model
        let md = MarkdownReportWriter.renderFeedbackMarkdown(metadata: meta)
        XCTAssertTrue(md.contains("**About the Type column:**"))
        XCTAssertTrue(md.contains("| 1 | 00:01 | 🚩 Bug |"))
        XCTAssertTrue(md.contains("| 2 | 00:10 | Idea *(suggested)* |"))
        XCTAssertTrue(md.contains("## Note 2 · 00:10–00:12 · Idea (suggested by on-device model)"))
        XCTAssertTrue(md.contains("## Note 1 · 00:01–00:06 · 🚩 Flagged · Bug\n"))

        // No suggested types → no explanation needed
        meta.notes[1].kind = nil
        meta.notes[1].kindSource = nil
        XCTAssertFalse(MarkdownReportWriter.renderFeedbackMarkdown(metadata: meta).contains("About the Type column"))
    }

    func testReviewSummarySaysWhatActuallyChanged() {
        var meta = sampleMetadata()
        meta.reviewedAt = "2026-12-07T10:00:00Z"
        XCTAssertTrue(MarkdownReportWriter.renderFeedbackMarkdown(metadata: meta)
            .contains("_The reviewer read these notes after recording and left them as they were._"))

        meta.notes[1].isRemoved = true
        meta.notes[0].editedText = "Clicking Save does nothing."
        meta.notes[0].kind = .bug
        meta.notes[0].kindSource = .reviewer
        meta.notes[2].kind = .idea
        meta.notes[2].kindSource = .model   // a suggestion is not the reviewer setting a type
        XCTAssertTrue(MarkdownReportWriter.renderFeedbackMarkdown(metadata: meta)
            .contains("_The reviewer checked these notes after recording: removed 1 note, fixed the wording of 1, set the type of 1._"))
    }

    func testUnsortedBriefCarriesNoTypes() {
        var meta = sampleMetadata()
        meta.notes[0].kind = .bug
        meta.notes[0].kindSource = .reviewer
        meta.notes[1].kind = .idea
        meta.notes[1].kindSource = .model
        let md = MarkdownReportWriter.renderFeedbackMarkdown(metadata: meta.withoutTypes())
        XCTAssertFalse(md.contains("Bug"))
        XCTAssertFalse(md.contains("Idea"))
        XCTAssertFalse(md.contains("suggested"))
        XCTAssertFalse(md.contains("About the Type column"))
        XCTAssertTrue(meta.withoutTypes().notes.allSatisfy { $0.kind == nil && $0.kindSource == nil })
    }

    func testOldBriefsWithoutKindSourceStillDecode() throws {
        let note = FeedbackNote(index: 1, startSec: 0, endSec: 1, text: "x", kind: .bug)
        let json = String(data: try JSONEncoder().encode(note), encoding: .utf8)!
        XCTAssertFalse(json.contains("kindSource"))   // nil isn't written: same shape as older briefs
        let decoded = try JSONDecoder().decode(FeedbackNote.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.kind, .bug)
        XCTAssertNil(decoded.kindSource)
        XCTAssertFalse(decoded.isKindSuggested)   // old types count as the reviewer's
    }

    func testAgentPromptPointsAtTheGivenBrief() {
        let dir = URL(fileURLWithPath: "/tmp/proj/feedback/2026-12-07_13-02-02")
        let prompt = SessionProcessor.agentPrompt(sessionDirectory: dir)
        XCTAssertTrue(prompt.contains("`/tmp/proj/feedback/2026-12-07_13-02-02/FEEDBACK.md`"))
        XCTAssertTrue(SessionProcessor.agentPrompt(for: URL(fileURLWithPath: "/tmp/proj"))
            .contains("`/tmp/proj/feedback/latest/FEEDBACK.md`"))
    }

    func testReviewEditsAreApplied() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rb-review-\(UUID().uuidString)")
        let session = root.appendingPathComponent("feedback/2026-12-07_10-00-00")
        let shots = session.appendingPathComponent("screenshots")
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["01a-after.png", "01a-before.png", "01a-context.png", "02a.png", "03a.png"] {
            FileManager.default.createFile(atPath: shots.appendingPathComponent(name).path, contents: Data([1]))
        }

        var meta = sampleMetadata()
        meta.notes[0].kind = .bug
        meta.notes[0].editedText = "Clicking Save does nothing — no spinner, no error."
        meta.notes[1].isRemoved = true
        try MarkdownReportWriter.saveReviewedSession(meta, sessionDirectory: session)

        let md = try String(contentsOf: session.appendingPathComponent("FEEDBACK.md"), encoding: .utf8)
        XCTAssertTrue(md.contains("· 🚩 Flagged · Bug"))
        XCTAssertTrue(md.contains("> Clicking Save does nothing — no spinner, no error."))
        XCTAssertTrue(md.contains("Originally transcribed as: “When I click save nothing happens.”"))
        XCTAssertFalse(md.contains("let me go back"))
        XCTAssertTrue(md.contains("The reviewer checked these notes"))
        // A removed note's pictures stay until the brief is deleted, so Restore can bring them back.
        XCTAssertTrue(FileManager.default.fileExists(atPath: shots.appendingPathComponent("02a.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shots.appendingPathComponent("01a-after.png").path))

        let reloaded = try SessionMetadata.load(from: session.appendingPathComponent("session.json"))
        XCTAssertEqual(reloaded.notes[0].kind, .bug)
        XCTAssertTrue(reloaded.notes[1].isRemoved)
        XCTAssertNotNil(reloaded.reviewedAt)
        XCTAssertEqual(reloaded.schemaVersion, 2)
    }

    func testRemoveSaveRestoreSaveKeepsPictureLinksAlive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rb-restore-\(UUID().uuidString)")
        let session = root.appendingPathComponent("feedback/2026-12-07_10-00-00")
        let shots = session.appendingPathComponent("screenshots")
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["01a-after.png", "01a-before.png", "01a-context.png", "02a.png", "03a.png"] {
            FileManager.default.createFile(atPath: shots.appendingPathComponent(name).path, contents: Data([1]))
        }

        var meta = sampleMetadata()
        meta.notes[1].isRemoved = true
        try MarkdownReportWriter.saveReviewedSession(meta, sessionDirectory: session)
        meta.notes[1].isRemoved = false
        try MarkdownReportWriter.saveReviewedSession(meta, sessionDirectory: session)

        let md = try String(contentsOf: session.appendingPathComponent("FEEDBACK.md"), encoding: .utf8)
        for path in meta.notes.flatMap({ $0.shots.flatMap(\.imagePaths) }) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: session.appendingPathComponent(path).path), path)
        }
        XCTAssertTrue(md.contains("02a.png"))
    }

    func testWriteReportsCreatesGitIgnoreAndLatestLink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rb-write-\(UUID().uuidString)")
        let feedback = root.appendingPathComponent("feedback")
        let session = feedback.appendingPathComponent("2026-12-07_10-00-00")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try MarkdownReportWriter.writeReports(metadata: sampleMetadata(), sessionDirectory: session, feedbackRootDirectory: feedback)
        let gitignore = try String(contentsOf: feedback.appendingPathComponent(".gitignore"), encoding: .utf8)
        XCTAssertTrue(gitignore.contains("\n*\n"))
        let dest = try FileManager.default.destinationOfSymbolicLink(atPath: feedback.appendingPathComponent("latest").path)
        XCTAssertEqual(dest, "2026-12-07_10-00-00")

        let transcript = try String(contentsOf: session.appendingPathComponent("transcript.md"), encoding: .utf8)
        XCTAssertTrue(transcript.contains("🚩 _Pressed the Flag shortcut_"))

        // Updating latest again is atomic and repointable
        let session2 = feedback.appendingPathComponent("2026-12-07_11-00-00")
        try FileManager.default.createDirectory(at: session2, withIntermediateDirectories: true)
        _ = try MarkdownReportWriter.writeReports(metadata: sampleMetadata(), sessionDirectory: session2, feedbackRootDirectory: feedback)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: feedback.appendingPathComponent("latest").path), "2026-12-07_11-00-00")
    }

    func testEmptySessionExplainsWhatHappened() {
        let meta = SessionMetadata(sessionId: "2026-12-07_10-00-00", createdAt: "", durationSec: 5, sensitivity: .medium,
                                   notes: [], rawTranscript: [])
        let md = MarkdownReportWriter.renderFeedbackMarkdown(metadata: meta)
        XCTAssertTrue(md.contains("No spoken feedback or flags were found"))
    }

    func testAgentPromptAsksForTriageFirst() {
        let prompt = SessionProcessor.agentPrompt(for: URL(fileURLWithPath: "/tmp/proj"))
        XCTAssertTrue(prompt.contains("/tmp/proj/feedback/latest/FEEDBACK.md"))
        XCTAssertTrue(prompt.contains("Before changing any code"))
        XCTAssertTrue(prompt.contains("issue list"))
        XCTAssertTrue(prompt.contains("ask about anything unclear"))
        XCTAssertFalse(prompt.contains("fix each moment in order"))
        // git hygiene: check once, act only if not ignored, stay quiet otherwise
        XCTAssertTrue(prompt.contains("git check-ignore"))
        XCTAssertTrue(prompt.contains("skip this and don't mention it"))
    }

    func testEventLogRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("events-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = RecordingEventLog(videoWidth: 2880, videoHeight: 1800, accessibilityLabels: true, events: [
            SessionEvent(timeSec: 1.5, kind: .flag, flagSource: .hotkey),
            SessionEvent(timeSec: 2.0, kind: .click, x: 10, y: 20, button: "left", appName: "Xcode", elementLabel: "“Run” button")
        ])
        try log.write(to: url)
        XCTAssertEqual(try RecordingEventLog.load(from: url), log)
    }

    // MARK: - Device logs (mobile mode)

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
        let entries = LogSlicer.parse(contents: sampleLogcat, platform: .androidLogcat, recordingStartEpoch: startEpoch)
        XCTAssertEqual(entries.count, 5)
        let sliced = LogSlicer.slice(entries: entries, around: 10.0)
        XCTAssertEqual(sliced.count, 4)
        XCTAssertEqual(sliced.first(where: \.isError)?.tag, "OkHttp")
        XCTAssertEqual(sliced.first(where: \.isError)?.level, "ERROR")
    }

    func testIOSNdjsonLogsRenderAsCollapsibleSection() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        let startEpoch = formatter.date(from: "2026-12-05 14:00:00.000000+0000")!.timeIntervalSince1970
        let sampleNdjson = """
        {"timestamp":"2026-12-05 14:00:04.000000+0000","messageType":"Default","subsystem":"com.apple.runningboard","eventMessage":"noisy assertion"}
        {"timestamp":"2026-12-05 14:00:06.500000+0000","messageType":"Info","subsystem":"com.example.shop","eventMessage":"Submitting payment"}
        {"timestamp":"2026-12-05 14:00:08.250000+0000","messageType":"Error","subsystem":"com.example.shop","eventMessage":"Payment failed with HTTP 500"}
        """
        let entries = LogSlicer.parse(contents: sampleNdjson, platform: .iosNdjson, recordingStartEpoch: startEpoch)
        let sliced = LogSlicer.slice(entries: entries, around: 10.0)
        XCTAssertEqual(sliced.filter(\.isError).count, 1)

        let note = FeedbackNote(
            index: 1, startSec: 9, endSec: 11, text: "Payment failed right after tapping Pay.",
            shots: [FeedbackShot(kind: .still, reason: .context, timeSec: 10, imagePath: "screenshots/01a.png")],
            logSnippet: sliced
        )
        let meta = SessionMetadata(sessionId: "2026-12-05_14-00-00", createdAt: "", durationSec: 15, sensitivity: .medium,
                                   notes: [note], rawTranscript: [], sourceLabel: "iOS Simulator · iPhone 16")
        let md = MarkdownReportWriter.renderFeedbackMarkdown(metadata: meta)
        XCTAssertTrue(md.contains("on iOS Simulator · iPhone 16"))
        XCTAssertTrue(md.contains("<summary>Device logs (00:02 – 00:12 · 1 error)</summary>"))
        XCTAssertTrue(md.contains("Payment failed with HTTP 500"))
    }

    // MARK: - Dependencies

    func testFeedbackNeedsNothingWithAppleSpeech() {
        let apple = DependencyStatus(hasAppleSpeech: true, hasWhisperCLI: false, hasADB: false, hasScrcpy: false, hasSimctl: false)
        XCTAssertTrue(apple.isFeedbackReady)
        XCTAssertNil(apple.brewInstallCommand)
        XCTAssertEqual(apple.missingAndroidPackages, ["android-platform-tools", "scrcpy"])

        let old = DependencyStatus(hasAppleSpeech: false, hasWhisperCLI: false, hasADB: true, hasScrcpy: true, hasSimctl: true)
        XCTAssertFalse(old.isFeedbackReady)
        XCTAssertEqual(old.brewInstallCommand, "brew install whisper-cpp")
        XCTAssertTrue(old.aiInstallPrompt?.contains("whisper-cli") ?? false)

        let whisper = DependencyStatus(hasAppleSpeech: false, hasWhisperCLI: true, hasADB: false, hasScrcpy: false, hasSimctl: false)
        XCTAssertTrue(whisper.isFeedbackReady)
    }

    func testDependencyCheckerFilesystemScan() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-deps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("whisper-cli")
        FileManager.default.createFile(atPath: tool.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

        let status = DependencyChecker.check(searchDirectories: [dir.path], xcrunPath: "/nonexistent")
        XCTAssertTrue(status.hasWhisperCLI)
        XCTAssertFalse(status.hasADB)
        XCTAssertFalse(status.hasSimctl)
        XCTAssertEqual(DependencyChecker.findExecutable("whisper-cli", searchDirectories: [dir.path]), tool.path)
    }
}

final class PictureBudgetTests: XCTestCase {
    func testBudgetGrowsWithLength() {
        XCTAssertEqual(ShotPlanner.sessionBudget(durationSec: 60), 40)        // short: the minimum
        XCTAssertEqual(ShotPlanner.sessionBudget(durationSec: 10 * 60), 60)   // 6 per minute
        XCTAssertEqual(ShotPlanner.sessionBudget(durationSec: 30 * 60), 180)  // no upper cap
    }

    private func metadata(pictures: Int) -> SessionMetadata {
        let notes = (1...pictures).map { i in
            FeedbackNote(index: i, startSec: Double(i), endSec: Double(i) + 0.5, text: "Note number \(i) here.",
                         shots: [FeedbackShot(kind: .still, reason: .context, timeSec: Double(i), imagePath: "screenshots/\(i).png")])
        }
        return SessionMetadata(sessionId: "2026-12-07_10-00-00", createdAt: "2026-12-07T09:00:00Z",
                               durationSec: Double(pictures) + 1, sensitivity: .medium, notes: notes, rawTranscript: [], events: [])
    }

    func testLongBriefsSayOpenPicturesNoteByNote() throws {
        let short = MarkdownReportWriter.renderFeedbackMarkdown(metadata: metadata(pictures: 5))
        XCTAssertTrue(short.contains("Read every note and open its images"))
        let long = MarkdownReportWriter.renderFeedbackMarkdown(metadata: metadata(pictures: 31))
        XCTAssertTrue(long.contains("This brief has 31 pictures"))
        XCTAssertTrue(long.contains("open each note's pictures when you work on that note"))

        // The copied prompt says the same, read from session.json
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(metadata(pictures: 31)).write(to: dir.appendingPathComponent("session.json"))
        let prompt = SessionProcessor.agentPrompt(sessionDirectory: dir)
        XCTAssertTrue(prompt.contains("It has 31 pictures"))
        XCTAssertFalse(prompt.contains("open every image"))
    }
}

final class SharedFixtureTests: XCTestCase {
    /// The same file the Rust engine's test reads (`cross-platform/fixtures/macos-session.json`).
    func testSharedSessionFixtureStillDecodes() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("cross-platform/fixtures/macos-session.json")
        let meta = try SessionMetadata.load(from: url)
        XCTAssertEqual(meta.notes.count, 2)
        XCTAssertTrue(meta.notes[0].isFlagged)
        XCTAssertGreaterThan(meta.imageCount, 0)
    }
}
