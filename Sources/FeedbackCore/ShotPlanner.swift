import Foundation

/// A shot chosen for a note, before any image is rendered.
public struct PlannedShot: Sendable, Equatable {
    public let kind: ShotKind
    public let reason: ShotReason
    public let timeSec: Double
    public let beforeTimeSec: Double?
    public let region: NormalizedRect?
    public let click: SessionEvent?
    public let score: ImageDiffScore?
    /// Higher = more important (used when the session has too many images).
    public let priority: Double

    public init(
        kind: ShotKind,
        reason: ShotReason,
        timeSec: Double,
        beforeTimeSec: Double?,
        region: NormalizedRect?,
        click: SessionEvent?,
        score: ImageDiffScore?,
        priority: Double
    ) {
        self.kind = kind
        self.reason = reason
        self.timeSec = timeSec
        self.beforeTimeSec = beforeTimeSec
        self.region = region
        self.click = click
        self.score = score
        self.priority = priority
    }
}

/// Decides which moments each note gets a picture of.
///
/// Order of preference:
/// 1. Flags (hotkey / button / "flag this"): the screen at the flag, as BEFORE/AFTER if it just changed.
/// 2. Screen changes during or just before the note, especially ones right after a click.
/// 3. Otherwise one picture of the screen while the reviewer was talking.
public enum ShotPlanner {
    public static let lookBackSec = 8.0
    public static let maxShotsPerNote = 3
    public static let maxScreenChangesPerNote = 2
    /// At least this many pictures in any brief…
    public static let minShotsPerSession = 40
    /// …and up to this many per minute in long ones (no upper cap). Flags and each note's
    /// last picture are never dropped, whatever the budget.
    public static let shotsPerMinute = 6.0

    /// Picture budget for a recording of this length: 40 up to ~7 minutes, then 6 per minute.
    public static func sessionBudget(durationSec: Double) -> Int {
        max(minShotsPerSession, Int((durationSec / 60 * shotsPerMinute).rounded(.up)))
    }

    public static func plan(
        notes: [FeedbackNote],
        transitions: [ScreenTransition],
        clicks: [SessionEvent],
        durationSec: Double
    ) -> [[PlannedShot]] {
        let clickEvents = clicks.filter { $0.kind == .click }.sorted { $0.timeSec < $1.timeSec }
        var used = Set<Int>()
        var plans: [[PlannedShot]] = Array(repeating: [], count: notes.count)

        // Pass 1: assign flags across ALL notes first so an earlier unflagged note's
        // passive screen change can never steal a transition that a later note's flag points at.
        for (noteIdx, note) in notes.enumerated() {
            for flag in note.flagTimesSec.sorted() {
                let candidates = transitions.indices.filter { idx in
                    let t = transitions[idx]
                    return !used.contains(idx)
                        && t.afterTimeSec >= flag - lookBackSec
                        && t.afterTimeSec <= flag + 1.5
                        && t.beforeTimeSec <= flag + 0.5
                }
                // Closest to the flag, preferring changes that finished before it
                let best = candidates.min { a, b in
                    distanceToFlag(transitions[a], flag) < distanceToFlag(transitions[b], flag)
                }
                if let idx = best {
                    used.insert(idx)
                    let t = transitions[idx]
                    plans[noteIdx].append(PlannedShot(
                        kind: t.isTransient ? .transient : .change,
                        reason: .flag,
                        timeSec: t.afterTimeSec,
                        beforeTimeSec: t.beforeTimeSec,
                        region: t.region,
                        click: lastClick(in: clickEvents, from: t.beforeTimeSec - 0.75, to: t.afterTimeSec),
                        score: t.score,
                        priority: 100
                    ))
                } else {
                    plans[noteIdx].append(PlannedShot(
                        kind: .still,
                        reason: .flag,
                        timeSec: clamp(flag, durationSec),
                        beforeTimeSec: nil,
                        region: nil,
                        click: lastClick(in: clickEvents, from: flag - 3.0, to: flag),
                        score: nil,
                        priority: 100
                    ))
                }
            }
        }

        // Pass 2: fill remaining screen changes and fallback context stills per note.
        var previousEnd = -Double.infinity
        for (noteIdx, note) in notes.enumerated() {
            var shots = plans[noteIdx]
            let flagEnd = note.flagTimesSec.max() ?? note.endSec
            let windowStart = max(note.startSec - lookBackSec, previousEnd - 1.0)
            let windowEnd = max(note.endSec, flagEnd) + 1.0

            let changeIdx = transitions.indices.filter { idx in
                !used.contains(idx)
                    && transitions[idx].afterTimeSec >= windowStart
                    && transitions[idx].beforeTimeSec <= windowEnd
            }
            let ranked = changeIdx
                .map { idx -> (Int, Double, SessionEvent?) in
                    let t = transitions[idx]
                    let click = lastClick(in: clickEvents, from: t.beforeTimeSec - 0.75, to: t.afterTimeSec)
                    var priority = 10.0 + min(1.0, t.region.area) * 3.0 + t.score.meanDiff * 20.0
                    if click != nil { priority += 10 }
                    if t.isTransient { priority += 2 }
                    return (idx, priority, click)
                }
                .sorted { $0.1 > $1.1 }
            let room = min(maxScreenChangesPerNote, maxShotsPerNote - shots.count)
            for (idx, priority, click) in ranked.prefix(max(0, room)) {
                used.insert(idx)
                let t = transitions[idx]
                shots.append(PlannedShot(
                    kind: t.isTransient ? .transient : .change,
                    reason: click != nil ? .click : .screenChange,
                    timeSec: t.afterTimeSec,
                    beforeTimeSec: t.beforeTimeSec,
                    region: t.region,
                    click: click,
                    score: t.score,
                    priority: priority
                ))
            }

            // 3. Nothing visual happened: one picture of the screen while talking
            if shots.isEmpty {
                let anchor = clamp(note.startSec + min(1.5, max(0, (note.endSec - note.startSec) / 2.0)), durationSec)
                let click = lastClick(in: clickEvents, from: anchor - 3.0, to: anchor)
                shots.append(PlannedShot(
                    kind: .still,
                    reason: click != nil ? .click : .context,
                    timeSec: anchor,
                    beforeTimeSec: nil,
                    region: nil,
                    click: click,
                    score: nil,
                    priority: 5
                ))
            }

            shots.sort { ($0.beforeTimeSec ?? $0.timeSec) < ($1.beforeTimeSec ?? $1.timeSec) }
            plans[noteIdx] = shots
            previousEnd = windowEnd
        }

        return trimToBudget(plans, maxTotal: sessionBudget(durationSec: durationSec))
    }

    /// Drops the least important extra shots (never a note's last one, never a flag) until under budget.
    static func trimToBudget(_ plans: [[PlannedShot]], maxTotal: Int) -> [[PlannedShot]] {
        var result = plans
        var total = result.reduce(0) { $0 + $1.count }
        while total > maxTotal {
            var worst: (note: Int, shot: Int, priority: Double)?
            for (n, shots) in result.enumerated() where shots.count > 1 {
                for (s, shot) in shots.enumerated() where shot.reason != .flag {
                    if worst == nil || shot.priority < worst!.priority {
                        worst = (n, s, shot.priority)
                    }
                }
            }
            guard let worst else { break }
            result[worst.note].remove(at: worst.shot)
            total -= 1
        }
        return result
    }

    static func distanceToFlag(_ t: ScreenTransition, _ flag: Double) -> Double {
        let d = t.afterTimeSec - flag
        // A change that finished slightly after the flag is fine, but prefer ones before it
        return d <= 0 ? -d : d * 2.0
    }

    static func lastClick(in clicks: [SessionEvent], from: Double, to: Double) -> SessionEvent? {
        clicks.last { $0.timeSec >= from && $0.timeSec <= to && $0.x != nil && $0.y != nil }
    }

    static func clamp(_ t: Double, _ duration: Double) -> Double {
        min(max(0, t), max(0, duration - 0.05))
    }
}
