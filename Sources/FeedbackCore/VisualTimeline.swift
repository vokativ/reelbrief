import Foundation

/// A moment where the screen changed, found by scanning the whole recording.
public struct ScreenTransition: Sendable, Equatable {
    /// Last steady frame before the change.
    public let beforeTimeSec: Double
    /// First steady frame after the change (or the peak frame for a transient change).
    public let afterTimeSec: Double
    /// True when the screen went back to how it was (a toast, flash, or popup that disappeared).
    public let isTransient: Bool
    /// Where the screen changed.
    public let region: NormalizedRect
    public let score: ImageDiffScore

    public init(beforeTimeSec: Double, afterTimeSec: Double, isTransient: Bool, region: NormalizedRect, score: ImageDiffScore) {
        self.beforeTimeSec = beforeTimeSec
        self.afterTimeSec = afterTimeSec
        self.isTransient = isTransient
        self.region = region
        self.score = score
    }
}

public enum VisualTimeline {

    /// Sampling interval for scanning a recording of `durationSec`.
    public static func sampleInterval(forDuration durationSec: Double) -> Double {
        durationSec > 20 * 60 ? 0.5 : 0.25
    }

    /// Groups consecutive changed frames into transitions (so an animation counts once), and records the
    /// steady frame before and after each one.
    public static func detectTransitions(
        in frames: [LumaFrame],
        sensitivity: DiffSensitivity
    ) -> [ScreenTransition] {
        guard frames.count >= 2 else { return [] }

        var changed = [Bool](repeating: false, count: frames.count)
        for i in 1..<frames.count {
            changed[i] = ImageDiff.isVisualChange(ImageDiff.computeDiff(frames[i - 1], frames[i]), sensitivity: sensitivity)
        }

        var transitions: [ScreenTransition] = []
        var i = 1
        while i < frames.count {
            guard changed[i] else {
                i += 1
                continue
            }
            let start = i
            var end = i
            // Extend through the animation (allow one quiet sample inside it)
            while end + 1 < frames.count && (changed[end + 1] || (end + 2 < frames.count && changed[end + 2])) {
                end += changed[end + 1] ? 1 : 2
            }

            let beforeIdx = start - 1
            let afterIdx = min(end + 1, frames.count - 1)
            let before = frames[beforeIdx]
            let after = frames[afterIdx]
            let netScore = ImageDiff.computeDiff(before, after)

            if ImageDiff.isVisualChange(netScore, sensitivity: sensitivity) {
                let region = ImageDiff.changedRegion(before, after) ?? .full
                transitions.append(ScreenTransition(
                    beforeTimeSec: before.timeSec,
                    afterTimeSec: after.timeSec,
                    isTransient: false,
                    region: region,
                    score: netScore
                ))
            } else {
                // Screen came back to the same state: keep the frame where the change was biggest
                var peakIdx = start
                var peakValue = -1.0
                for k in start...end {
                    let s = ImageDiff.computeDiff(before, frames[k])
                    let value = s.meanDiff + s.maxTileDiff
                    if value > peakValue {
                        peakValue = value
                        peakIdx = k
                    }
                }
                let peakScore = ImageDiff.computeDiff(before, frames[peakIdx])
                let region = ImageDiff.changedRegion(before, frames[peakIdx]) ?? .full
                transitions.append(ScreenTransition(
                    beforeTimeSec: before.timeSec,
                    afterTimeSec: frames[peakIdx].timeSec,
                    isTransient: true,
                    region: region,
                    score: peakScore
                ))
            }
            i = end + 1
        }
        return mergeShortLived(transitions, frames: frames, sensitivity: sensitivity)
    }

    /// Something that appears and then disappears within `maxVisibleSec` (a toast, an error flash) is one
    /// "briefly shown" event, not two separate changes.
    static func mergeShortLived(
        _ transitions: [ScreenTransition],
        frames: [LumaFrame],
        sensitivity: DiffSensitivity,
        maxVisibleSec: Double = 2.5
    ) -> [ScreenTransition] {
        var result: [ScreenTransition] = []
        var k = 0
        while k < transitions.count {
            let appear = transitions[k]
            if !appear.isTransient, k + 1 < transitions.count {
                let disappear = transitions[k + 1]
                if disappear.beforeTimeSec - appear.afterTimeSec <= maxVisibleSec,
                   let start = frame(at: appear.beforeTimeSec, in: frames),
                   let end = frame(at: disappear.afterTimeSec, in: frames),
                   !ImageDiff.isVisualChange(ImageDiff.computeDiff(start, end), sensitivity: sensitivity) {
                    result.append(ScreenTransition(
                        beforeTimeSec: appear.beforeTimeSec,
                        afterTimeSec: appear.afterTimeSec,
                        isTransient: true,
                        region: appear.region,
                        score: appear.score
                    ))
                    k += 2
                    continue
                }
            }
            result.append(appear)
            k += 1
        }
        return result
    }

    /// The thumbnail closest to (at or before) `time`.
    public static func frame(at time: Double, in frames: [LumaFrame]) -> LumaFrame? {
        guard !frames.isEmpty else { return nil }
        var lo = 0
        var hi = frames.count - 1
        if time <= frames[0].timeSec { return frames[0] }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if frames[mid].timeSec <= time + 1e-6 {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return frames[lo]
    }
}
