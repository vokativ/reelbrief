//! Finds the moments where the screen changed by scanning the whole recording once.
//! Port of `Sources/FeedbackCore/VisualTimeline.swift`.

use crate::diff::{
    changed_region, compute_diff, is_visual_change, DiffScore, LumaFrame, Sensitivity,
};
use crate::models::NormalizedRect;

/// A moment where the screen changed.
#[derive(Debug, Clone, PartialEq)]
pub struct ScreenTransition {
    /// Last steady frame before the change.
    pub before_time_sec: f64,
    /// First steady frame after the change (or the peak frame for a transient change).
    pub after_time_sec: f64,
    /// True when the screen went back to how it was (a toast, flash, or popup that disappeared).
    pub is_transient: bool,
    /// Where the screen changed.
    pub region: NormalizedRect,
    pub score: DiffScore,
}

/// Sampling interval for scanning a recording of `duration_sec`.
pub fn sample_interval(duration_sec: f64) -> f64 {
    if duration_sec > 20.0 * 60.0 {
        0.5
    } else {
        0.25
    }
}

/// Groups consecutive changed frames into transitions (so an animation counts once), and records the
/// steady frame before and after each one.
pub fn detect_transitions(frames: &[LumaFrame], sensitivity: Sensitivity) -> Vec<ScreenTransition> {
    if frames.len() < 2 {
        return Vec::new();
    }
    let n = frames.len();
    let mut changed = vec![false; n];
    for i in 1..n {
        changed[i] = is_visual_change(&compute_diff(&frames[i - 1], &frames[i]), sensitivity);
    }

    let mut transitions = Vec::new();
    let mut i = 1;
    while i < n {
        if !changed[i] {
            i += 1;
            continue;
        }
        let start = i;
        let mut end = i;
        // Extend through the animation (allow one quiet sample inside it)
        while end + 1 < n && (changed[end + 1] || (end + 2 < n && changed[end + 2])) {
            end += if changed[end + 1] { 1 } else { 2 };
        }

        let before = &frames[start - 1];
        let after = &frames[(end + 1).min(n - 1)];
        let net = compute_diff(before, after);

        if is_visual_change(&net, sensitivity) {
            transitions.push(ScreenTransition {
                before_time_sec: before.time_sec,
                after_time_sec: after.time_sec,
                is_transient: false,
                region: changed_region(before, after).unwrap_or(NormalizedRect::FULL),
                score: net,
            });
        } else {
            // Screen came back to the same state: keep the frame where the change was biggest
            let mut peak_idx = start;
            let mut peak_value = -1.0;
            for (k, frame) in frames.iter().enumerate().take(end + 1).skip(start) {
                let s = compute_diff(before, frame);
                let value = s.mean_diff + s.max_tile_diff;
                if value > peak_value {
                    peak_value = value;
                    peak_idx = k;
                }
            }
            let peak = &frames[peak_idx];
            transitions.push(ScreenTransition {
                before_time_sec: before.time_sec,
                after_time_sec: peak.time_sec,
                is_transient: true,
                region: changed_region(before, peak).unwrap_or(NormalizedRect::FULL),
                score: compute_diff(before, peak),
            });
        }
        i = end + 1;
    }
    merge_short_lived(transitions, frames, sensitivity, 2.5)
}

/// Something that appears and then disappears within `max_visible_sec` (a toast, an error flash) is one
/// "briefly shown" event, not two separate changes.
pub fn merge_short_lived(
    transitions: Vec<ScreenTransition>,
    frames: &[LumaFrame],
    sensitivity: Sensitivity,
    max_visible_sec: f64,
) -> Vec<ScreenTransition> {
    let mut result = Vec::with_capacity(transitions.len());
    let mut k = 0;
    while k < transitions.len() {
        let appear = &transitions[k];
        if !appear.is_transient && k + 1 < transitions.len() {
            let disappear = &transitions[k + 1];
            if disappear.before_time_sec - appear.after_time_sec <= max_visible_sec {
                if let (Some(start), Some(end)) = (
                    frame_at(appear.before_time_sec, frames),
                    frame_at(disappear.after_time_sec, frames),
                ) {
                    if !is_visual_change(&compute_diff(start, end), sensitivity) {
                        result.push(ScreenTransition {
                            is_transient: true,
                            ..appear.clone()
                        });
                        k += 2;
                        continue;
                    }
                }
            }
        }
        result.push(appear.clone());
        k += 1;
    }
    result
}

/// The thumbnail closest to (at or before) `time`.
pub fn frame_at(time: f64, frames: &[LumaFrame]) -> Option<&LumaFrame> {
    let first = frames.first()?;
    if time <= first.time_sec {
        return Some(first);
    }
    let (mut lo, mut hi) = (0usize, frames.len() - 1);
    while lo < hi {
        let mid = (lo + hi).div_ceil(2);
        if frames[mid].time_sec <= time + 1e-6 {
            lo = mid;
        } else {
            hi = mid - 1;
        }
    }
    Some(&frames[lo])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::diff::tests::{solid, with_box};

    fn sequence(states: &[&LumaFrame]) -> Vec<LumaFrame> {
        states
            .iter()
            .enumerate()
            .map(|(i, f)| f.with_time(i as f64 * 0.25))
            .collect()
    }

    #[test]
    fn animation_is_grouped_into_one_transition() {
        let a = solid(0.0, 30);
        let mid1 = with_box(&a, 0.0, 40, 20, 80, 50, 120);
        let mid2 = with_box(&a, 0.0, 40, 20, 120, 70, 160);
        let b = with_box(&a, 0.0, 40, 20, 120, 70, 230);
        // steady a, a, then animating (with one quiet repeat in the middle), then steady b
        let frames = sequence(&[&a, &a, &mid1, &mid1, &mid2, &b, &b, &b]);
        let t = detect_transitions(&frames, Sensitivity::Medium);
        assert_eq!(t.len(), 1);
        assert!(!t[0].is_transient);
        assert_eq!(t[0].before_time_sec, 0.25);
        assert_eq!(t[0].after_time_sec, 1.5);
        assert!(t[0].region.area() < 0.5);
    }

    #[test]
    fn popup_that_goes_away_quickly_is_one_transient() {
        let a = solid(0.0, 30);
        let toast = with_box(&a, 0.0, 100, 70, 150, 85, 240);
        let mut states: Vec<&LumaFrame> = vec![&a, &a, &a];
        states.extend(std::iter::repeat_n(&toast, 6)); // visible ~1.5s
        states.extend(std::iter::repeat_n(&a, 4));
        let frames = sequence(&states);
        let t = detect_transitions(&frames, Sensitivity::Medium);
        assert_eq!(t.len(), 1, "{t:?}");
        assert!(t[0].is_transient);
        assert_eq!(t[0].before_time_sec, 0.5);
        assert_eq!(t[0].after_time_sec, 1.0);
    }

    #[test]
    fn flash_inside_one_burst_keeps_peak_frame() {
        let a = solid(0.0, 30);
        let flash = with_box(&a, 0.0, 0, 0, 160, 90, 250);
        let frames = sequence(&[&a, &a, &flash, &a, &a, &a]);
        let t = detect_transitions(&frames, Sensitivity::Medium);
        assert_eq!(t.len(), 1);
        assert!(t[0].is_transient);
        assert_eq!(t[0].after_time_sec, 0.5);
    }

    #[test]
    fn long_lived_changes_stay_separate() {
        let a = solid(0.0, 30);
        let b = with_box(&a, 0.0, 10, 10, 80, 60, 220);
        let mut states: Vec<&LumaFrame> = vec![&a, &a];
        states.extend(std::iter::repeat_n(&b, 20)); // 5 s
        states.extend(std::iter::repeat_n(&a, 3));
        let t = detect_transitions(&sequence(&states), Sensitivity::Medium);
        assert_eq!(t.len(), 2);
        assert!(t.iter().all(|t| !t.is_transient));
    }

    #[test]
    fn frame_lookup_is_at_or_before() {
        let a = solid(0.0, 1);
        let frames = sequence(&[&a, &a, &a, &a]);
        assert_eq!(frame_at(0.6, &frames).unwrap().time_sec, 0.5);
        assert_eq!(frame_at(-1.0, &frames).unwrap().time_sec, 0.0);
        assert_eq!(frame_at(99.0, &frames).unwrap().time_sec, 0.75);
        assert_eq!(sample_interval(60.0), 0.25);
        assert_eq!(sample_interval(21.0 * 60.0), 0.5);
    }
}
