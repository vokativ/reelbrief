import CoreGraphics
import FeedbackCore
import Foundation
import XCTest

func makeImage(
    width: Int,
    height: Int,
    background: (CGFloat, CGFloat, CGFloat),
    boxes: [(CGRect, (CGFloat, CGFloat, CGFloat))] = []
) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: background.0, green: background.1, blue: background.2, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for (rect, color) in boxes {
        // rect given with top-left origin
        ctx.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1))
        ctx.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
    }
    return ctx.makeImage()!
}

/// A 160x90 thumbnail: flat gray with optional (x, y, w, h, value) boxes, top-left origin.
func thumb(_ t: Double, gray: UInt8 = 200, boxes: [(Int, Int, Int, Int, UInt8)] = [], chroma: [UInt8]? = nil) -> LumaFrame {
    let w = LumaFrame.defaultWidth, h = LumaFrame.defaultHeight
    var px = [UInt8](repeating: gray, count: w * h)
    for (bx, by, bw, bh, v) in boxes {
        for y in by..<min(h, by + bh) {
            for x in bx..<min(w, bx + bw) {
                px[y * w + x] = v
            }
        }
    }
    return LumaFrame(timeSec: t, width: w, height: h, pixels: px, chroma: chroma)
}

final class VisualTests: XCTestCase {

    // MARK: - Diff

    func testIdenticalFramesNoChange() throws {
        let a = try ImageDiff.lumaFrame(for: makeImage(width: 1280, height: 720, background: (0.1, 0.12, 0.15)))
        let score = ImageDiff.computeDiff(a, a)
        XCTAssertEqual(score.meanDiff, 0, accuracy: 0.0001)
        XCTAssertFalse(ImageDiff.isVisualChange(score, sensitivity: .high))
    }

    func testSmallCursorJitterIgnored() throws {
        let a = try ImageDiff.lumaFrame(for: makeImage(width: 1920, height: 1080, background: (0.9, 0.9, 0.9),
                                                       boxes: [(CGRect(x: 600, y: 400, width: 14, height: 20), (0, 0, 0))]))
        let b = try ImageDiff.lumaFrame(for: makeImage(width: 1920, height: 1080, background: (0.9, 0.9, 0.9),
                                                       boxes: [(CGRect(x: 640, y: 410, width: 14, height: 20), (0, 0, 0))]))
        let score = ImageDiff.computeDiff(a, b)
        for s in DiffSensitivity.allCases {
            XCTAssertFalse(ImageDiff.isVisualChange(score, sensitivity: s), "cursor jitter flagged at \(s)")
        }
        XCTAssertNil(ImageDiff.changedRegion(a, b))
    }

    func testModalAppearanceDetectedWithTightRegion() throws {
        let a = try ImageDiff.lumaFrame(for: makeImage(width: 1600, height: 900, background: (0.95, 0.95, 0.95)))
        let b = try ImageDiff.lumaFrame(for: makeImage(width: 1600, height: 900, background: (0.95, 0.95, 0.95),
                                                       boxes: [(CGRect(x: 1000, y: 600, width: 400, height: 200), (0.2, 0.2, 0.25))]))
        XCTAssertTrue(ImageDiff.isVisualChange(ImageDiff.computeDiff(a, b), sensitivity: .medium))
        let region = try XCTUnwrap(ImageDiff.changedRegion(a, b))
        XCTAssertEqual(region.x, 1000.0 / 1600.0, accuracy: 0.02)
        XCTAssertEqual(region.y, 600.0 / 900.0, accuracy: 0.03)
        XCTAssertEqual(region.width, 400.0 / 1600.0, accuracy: 0.03)
        XCTAssertEqual(region.height, 200.0 / 900.0, accuracy: 0.04)
    }

    func testColorOnlyChangeDetectedThroughChroma() {
        // Same brightness, but a colored banner appears (e.g. pale yellow on light gray)
        let w = LumaFrame.defaultWidth, h = LumaFrame.defaultHeight
        let gray = [UInt8](repeating: 2, count: w * h)
        var banner = gray
        for y in 40..<60 { for x in 80..<130 { banner[y * w + x] = 30 } }
        let a = thumb(0, chroma: gray)
        let b = thumb(1, chroma: banner)
        XCTAssertTrue(ImageDiff.isVisualChange(ImageDiff.computeDiff(a, b), sensitivity: .medium))
        // Without chroma the frames look identical
        XCTAssertFalse(ImageDiff.isVisualChange(ImageDiff.computeDiff(thumb(0), thumb(1)), sensitivity: .medium))
    }

    func testContentBoundsFindsSingleAppArea() {
        // Black everywhere except an app window at (40, 20, 80, 50)
        let frame = thumb(0, gray: 0, boxes: [(40, 20, 80, 50, 220)])
        let bounds = ImageDiff.contentBounds(of: [frame])
        XCTAssertEqual(bounds.x, 39.0 / 160.0, accuracy: 0.001)
        XCTAssertEqual(bounds.width, 82.0 / 160.0, accuracy: 0.001)
        XCTAssertEqual(ImageDiff.contentBounds(of: [thumb(0)]), .full)
    }

    // MARK: - Timeline

    func testTransitionHasSteadyBeforeAndAfter() {
        var frames: [LumaFrame] = []
        for i in 0..<20 {
            let t = Double(i) * 0.25
            if t < 2.0 {
                frames.append(thumb(t))
            } else if t < 2.5 {
                frames.append(thumb(t, boxes: [(100, 50, 40, 20, 120)])) // animating in
            } else {
                frames.append(thumb(t, boxes: [(100, 50, 40, 30, 60)]))
            }
        }
        let transitions = VisualTimeline.detectTransitions(in: frames, sensitivity: .medium)
        XCTAssertEqual(transitions.count, 1)
        XCTAssertEqual(transitions[0].beforeTimeSec, 1.75, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(transitions[0].afterTimeSec, 2.5)
        XCTAssertFalse(transitions[0].isTransient)
        XCTAssertLessThan(transitions[0].region.area, 0.15)
    }

    func testToastThatDisappearsIsOneTransientEvent() {
        var frames: [LumaFrame] = []
        for i in 0..<24 {
            let t = Double(i) * 0.25
            let visible = t >= 2.0 && t < 3.0
            frames.append(visible ? thumb(t, boxes: [(50, 5, 60, 12, 40)]) : thumb(t))
        }
        let transitions = VisualTimeline.detectTransitions(in: frames, sensitivity: .medium)
        XCTAssertEqual(transitions.count, 1)
        XCTAssertTrue(transitions[0].isTransient)
        XCTAssertEqual(transitions[0].beforeTimeSec, 1.75, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(transitions[0].afterTimeSec, 2.0)
        XCTAssertLessThan(transitions[0].afterTimeSec, 3.0)
    }

    func testFrameLookupReturnsFrameAtOrBefore() {
        let frames = (0..<5).map { thumb(Double($0) * 0.5) }
        XCTAssertEqual(VisualTimeline.frame(at: 1.2, in: frames)?.timeSec, 1.0)
        XCTAssertEqual(VisualTimeline.frame(at: -3, in: frames)?.timeSec, 0)
        XCTAssertEqual(VisualTimeline.frame(at: 99, in: frames)?.timeSec, 2.0)
    }

    // MARK: - Planner

    private func transition(_ before: Double, _ after: Double, area: Double = 0.05, transient: Bool = false) -> ScreenTransition {
        let side = area.squareRoot()
        return ScreenTransition(
            beforeTimeSec: before,
            afterTimeSec: after,
            isTransient: transient,
            region: NormalizedRect(x: 0.5, y: 0.5, width: side, height: side),
            score: ImageDiffScore(meanDiff: 0.03, maxTileDiff: 0.3, maxTileChangedFraction: 0.5)
        )
    }

    func testFlagUsesTheChangeJustBeforeIt() {
        let note = FeedbackNote(index: 1, startSec: 10, endSec: 14, text: "Look at this", isFlagged: true, flagTimesSec: [13])
        let plans = ShotPlanner.plan(
            notes: [note],
            transitions: [transition(0.5, 1), transition(11, 11.5)],
            clicks: [SessionEvent(timeSec: 10.8, kind: .click, x: 5, y: 5)],
            durationSec: 30
        )
        XCTAssertEqual(plans[0].first?.reason, .flag)
        XCTAssertEqual(plans[0].first?.kind, .change)
        XCTAssertEqual(plans[0].first?.beforeTimeSec, 11)
        XCTAssertEqual(plans[0].first?.click?.timeSec, 10.8)
        // The change at 0.5-1s is more than 8s before the note started, so it is not used
        XCTAssertFalse(plans[0].contains { $0.beforeTimeSec == 0.5 })
    }

    func testFlagWithoutChangeIsAStillAtTheFlag() {
        let note = FeedbackNote(index: 1, startSec: 10, endSec: 14, text: "Wrong color", isFlagged: true, flagTimesSec: [12])
        let plans = ShotPlanner.plan(notes: [note], transitions: [], clicks: [], durationSec: 30)
        XCTAssertEqual(plans[0].count, 1)
        XCTAssertEqual(plans[0][0].kind, .still)
        XCTAssertEqual(plans[0][0].timeSec, 12)
    }

    func testChangesAfterClicksWinAndAreCapped() {
        let note = FeedbackNote(index: 1, startSec: 10, endSec: 20, text: "Lots happened")
        let plans = ShotPlanner.plan(
            notes: [note],
            transitions: [transition(10, 10.5, area: 0.5), transition(12, 12.5), transition(15, 15.5, area: 0.4)],
            clicks: [SessionEvent(timeSec: 11.9, kind: .click, x: 1, y: 1)],
            durationSec: 30
        )
        XCTAssertEqual(plans[0].count, ShotPlanner.maxScreenChangesPerNote)
        XCTAssertTrue(plans[0].contains { $0.beforeTimeSec == 12 && $0.reason == .click })
        // Sorted by time
        XCTAssertEqual(plans[0].map { $0.beforeTimeSec ?? 0 }, plans[0].map { $0.beforeTimeSec ?? 0 }.sorted())
    }

    func testQuietNoteGetsOneScreenWhileTalking() {
        let note = FeedbackNote(index: 1, startSec: 4, endSec: 10, text: "The font is too small")
        let plans = ShotPlanner.plan(notes: [note], transitions: [], clicks: [], durationSec: 30)
        XCTAssertEqual(plans[0].count, 1)
        XCTAssertEqual(plans[0][0].kind, .still)
        XCTAssertEqual(plans[0][0].reason, .context)
        XCTAssertEqual(plans[0][0].timeSec, 5.5, accuracy: 0.001)
    }

    func testEachTransitionIsUsedOnce() {
        let notes = [
            FeedbackNote(index: 1, startSec: 5, endSec: 6, text: "A"),
            FeedbackNote(index: 2, startSec: 7, endSec: 8, text: "B")
        ]
        let plans = ShotPlanner.plan(notes: notes, transitions: [transition(5.5, 6)], clicks: [], durationSec: 30)
        let uses = plans.flatMap { $0 }.filter { $0.beforeTimeSec == 5.5 }
        XCTAssertEqual(uses.count, 1)
    }

    func testFlagOnNextNoteWinsTransitionOverEarlierNoteScreenChange() {
        let notes = [
            FeedbackNote(index: 1, startSec: 2.1, endSec: 23.4, text: "Walking through"),
            FeedbackNote(index: 2, startSec: 24.96, endSec: 33.6, text: "Flagged", isFlagged: true, flagTimesSec: [24.73])
        ]
        let transitions = [transition(12.5, 19.75), transition(22.5, 23.5)]
        let plans = ShotPlanner.plan(notes: notes, transitions: transitions, clicks: [], durationSec: 35.1)
        let flagShot = plans[1].first { $0.reason == .flag }
        XCTAssertEqual(flagShot?.beforeTimeSec, 22.5)
        XCTAssertEqual(flagShot?.timeSec, 23.5)
    }

    func testLateFlagBeyondStaticVideoTailIsClamped() {
        let note = FeedbackNote(index: 1, startSec: 3.0, endSec: 34.6, text: "Flag at end", isFlagged: true, flagTimesSec: [33.0])
        let plans = ShotPlanner.plan(notes: [note], transitions: [], clicks: [], durationSec: 29.97)
        XCTAssertEqual(plans[0].count, 1)
        XCTAssertEqual(plans[0][0].reason, .flag)
        XCTAssertEqual(plans[0][0].kind, .still)
        XCTAssertEqual(plans[0][0].timeSec, 29.92, accuracy: 0.01)
    }

    // MARK: - Renderer

    func testRendererZoomsIntoSmallChangeAndWritesSeparateImages() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let before = makeImage(width: 3840, height: 2160, background: (0.95, 0.95, 0.95))
        let after = makeImage(width: 3840, height: 2160, background: (0.95, 0.95, 0.95),
                              boxes: [(CGRect(x: 3000, y: 1800, width: 500, height: 200), (0.9, 0.2, 0.2))])
        let plan = PlannedShot(
            kind: .change, reason: .click, timeSec: 5, beforeTimeSec: 4,
            region: NormalizedRect(x: 3000.0 / 3840, y: 1800.0 / 2160, width: 500.0 / 3840, height: 200.0 / 2160),
            click: SessionEvent(timeSec: 4.2, kind: .click, x: 1600, y: 950),
            score: nil, priority: 10
        )
        let shot = try ShotRenderer.render(
            plan: plan,
            fileStem: "01a",
            frames: [4: before, 5: after],
            geometry: .init(content: .full, clickSpaceSize: CGSize(width: 1920, height: 1080)),
            outputDirectory: dir
        )
        XCTAssertTrue(shot.isZoomedCrop)
        XCTAssertEqual(shot.beforeImagePath, "screenshots/01a-before.png")
        XCTAssertEqual(shot.imagePath, "screenshots/01a-after.png")
        XCTAssertEqual(shot.contextImagePath, "screenshots/01a-context.png")

        let crop = try ShotRenderer.loadCGImage(from: dir.appendingPathComponent("01a-after.png"))
        XCTAssertLessThanOrEqual(max(crop.width, crop.height), ShotRenderer.maxCropLongEdge)
        let context = try ShotRenderer.loadCGImage(from: dir.appendingPathComponent("01a-context.png"))
        XCTAssertEqual(context.width, ShotRenderer.maxFullLongEdge)
    }

    func testRendererStillIsDownscaledWholeScreen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let image = makeImage(width: 5120, height: 2880, background: (0.5, 0.5, 0.6))
        let plan = PlannedShot(kind: .still, reason: .flag, timeSec: 3, beforeTimeSec: nil, region: nil, click: nil, score: nil, priority: 100)
        let shot = try ShotRenderer.render(plan: plan, fileStem: "02a", frames: [3: image],
                                           geometry: .init(content: .full, clickSpaceSize: nil), outputDirectory: dir)
        XCTAssertEqual(shot.kind, .still)
        let out = try ShotRenderer.loadCGImage(from: dir.appendingPathComponent("02a.png"))
        XCTAssertEqual(out.width, 1920)
    }
}
