//! Decides which moments each note gets a picture of. Port of `Sources/FeedbackCore/ShotPlanner.swift`.
//!
//! Order of preference:
//! 1. Flags (hotkey / button / "flag this"): the screen at the flag, as BEFORE/AFTER if it just changed.
//! 2. Screen changes during or just before the note, especially ones right after a click.
//! 3. Otherwise one picture of the screen while the reviewer was talking.

use crate::diff::DiffScore;
use crate::models::{
    FeedbackNote, NormalizedRect, SessionEvent, SessionEventKind, ShotKind, ShotReason,
};
use crate::timeline::ScreenTransition;
use std::collections::HashSet;

pub const LOOK_BACK_SEC: f64 = 8.0;
pub const MAX_SHOTS_PER_NOTE: usize = 3;
pub const MAX_SCREEN_CHANGES_PER_NOTE: usize = 2;
/// At least this many pictures in any brief, and up to `SHOTS_PER_MINUTE` in long ones (no upper cap).
/// Flags and each note's last picture are never dropped, whatever the budget.
pub const MIN_SHOTS_PER_SESSION: usize = 40;
pub const SHOTS_PER_MINUTE: f64 = 6.0;

/// Picture budget for a recording of this length: 40 up to ~7 minutes, then 6 per minute.
pub fn session_budget(duration_sec: f64) -> usize {
    MIN_SHOTS_PER_SESSION.max((duration_sec / 60.0 * SHOTS_PER_MINUTE).ceil() as usize)
}

/// A shot chosen for a note, before any image is rendered.
#[derive(Debug, Clone, PartialEq)]
pub struct PlannedShot {
    pub kind: ShotKind,
    pub reason: ShotReason,
    pub time_sec: f64,
    pub before_time_sec: Option<f64>,
    pub region: Option<NormalizedRect>,
    pub click: Option<SessionEvent>,
    pub score: Option<DiffScore>,
    /// Higher = more important (used when the session has too many images).
    pub priority: f64,
}

pub fn plan(
    notes: &[FeedbackNote],
    transitions: &[ScreenTransition],
    events: &[SessionEvent],
    duration_sec: f64,
) -> Vec<Vec<PlannedShot>> {
    let mut clicks: Vec<SessionEvent> = events
        .iter()
        .filter(|e| e.kind == SessionEventKind::Click)
        .cloned()
        .collect();
    clicks.sort_by(|a, b| a.time_sec.total_cmp(&b.time_sec));
    let mut used: HashSet<usize> = HashSet::new();
    let mut plans: Vec<Vec<PlannedShot>> = vec![Vec::new(); notes.len()];

    // Pass 1: assign flags across ALL notes first so an earlier unflagged note's
    // passive screen change can never steal a transition that a later note's flag points at.
    for (note_idx, note) in notes.iter().enumerate() {
        let mut flags = note.flag_times_sec.clone();
        flags.sort_by(f64::total_cmp);
        for flag in flags {
            // Closest to the flag, preferring changes that finished before it (first wins on ties)
            let mut best: Option<usize> = None;
            for (idx, t) in transitions.iter().enumerate() {
                let candidate = !used.contains(&idx)
                    && t.after_time_sec >= flag - LOOK_BACK_SEC
                    && t.after_time_sec <= flag + 1.5
                    && t.before_time_sec <= flag + 0.5;
                if candidate
                    && best.is_none_or(|b| {
                        distance_to_flag(t, flag) < distance_to_flag(&transitions[b], flag)
                    })
                {
                    best = Some(idx);
                }
            }
            if let Some(idx) = best {
                used.insert(idx);
                let t = &transitions[idx];
                plans[note_idx].push(PlannedShot {
                    kind: if t.is_transient {
                        ShotKind::Transient
                    } else {
                        ShotKind::Change
                    },
                    reason: ShotReason::Flag,
                    time_sec: t.after_time_sec,
                    before_time_sec: Some(t.before_time_sec),
                    region: Some(t.region),
                    click: last_click(&clicks, t.before_time_sec - 0.75, t.after_time_sec),
                    score: Some(t.score),
                    priority: 100.0,
                });
            } else {
                plans[note_idx].push(PlannedShot {
                    kind: ShotKind::Still,
                    reason: ShotReason::Flag,
                    time_sec: clamp(flag, duration_sec),
                    before_time_sec: None,
                    region: None,
                    click: last_click(&clicks, flag - 3.0, flag),
                    score: None,
                    priority: 100.0,
                });
            }
        }
    }

    // Pass 2: fill remaining screen changes and fallback context stills per note.
    let mut previous_end = f64::NEG_INFINITY;
    for (note_idx, note) in notes.iter().enumerate() {
        let mut shots = std::mem::take(&mut plans[note_idx]);
        let flag_end = note
            .flag_times_sec
            .iter()
            .copied()
            .reduce(f64::max)
            .unwrap_or(note.end_sec);
        let window_start = (note.start_sec - LOOK_BACK_SEC).max(previous_end - 1.0);
        let window_end = note.end_sec.max(flag_end) + 1.0;

        // Screen changes in the note's window
        let mut ranked: Vec<(usize, f64, Option<SessionEvent>)> = transitions
            .iter()
            .enumerate()
            .filter(|(idx, t)| {
                !used.contains(idx)
                    && t.after_time_sec >= window_start
                    && t.before_time_sec <= window_end
            })
            .map(|(idx, t)| {
                let click = last_click(&clicks, t.before_time_sec - 0.75, t.after_time_sec);
                let mut priority = 10.0 + t.region.area().min(1.0) * 3.0 + t.score.mean_diff * 20.0;
                if click.is_some() {
                    priority += 10.0;
                }
                if t.is_transient {
                    priority += 2.0;
                }
                (idx, priority, click)
            })
            .collect();
        // Stable sort, highest priority first
        ranked.sort_by(|a, b| b.1.total_cmp(&a.1));
        let room = MAX_SCREEN_CHANGES_PER_NOTE.min(MAX_SHOTS_PER_NOTE.saturating_sub(shots.len()));
        for (idx, priority, click) in ranked.into_iter().take(room) {
            used.insert(idx);
            let t = &transitions[idx];
            shots.push(PlannedShot {
                kind: if t.is_transient {
                    ShotKind::Transient
                } else {
                    ShotKind::Change
                },
                reason: if click.is_some() {
                    ShotReason::Click
                } else {
                    ShotReason::ScreenChange
                },
                time_sec: t.after_time_sec,
                before_time_sec: Some(t.before_time_sec),
                region: Some(t.region),
                click,
                score: Some(t.score),
                priority,
            });
        }

        // Nothing visual happened: one picture of the screen while talking
        if shots.is_empty() {
            let anchor = clamp(
                note.start_sec + 1.5f64.min(((note.end_sec - note.start_sec) / 2.0).max(0.0)),
                duration_sec,
            );
            let click = last_click(&clicks, anchor - 3.0, anchor);
            shots.push(PlannedShot {
                kind: ShotKind::Still,
                reason: if click.is_some() {
                    ShotReason::Click
                } else {
                    ShotReason::Context
                },
                time_sec: anchor,
                before_time_sec: None,
                region: None,
                click,
                score: None,
                priority: 5.0,
            });
        }

        shots.sort_by(|a, b| {
            a.before_time_sec
                .unwrap_or(a.time_sec)
                .total_cmp(&b.before_time_sec.unwrap_or(b.time_sec))
        });
        plans[note_idx] = shots;
        previous_end = window_end;
    }

    trim_to_budget(plans, session_budget(duration_sec))
}

/// Drops the least important extra shots (never a note's last one, never a flag) until under budget.
pub fn trim_to_budget(mut plans: Vec<Vec<PlannedShot>>, max_total: usize) -> Vec<Vec<PlannedShot>> {
    let mut total: usize = plans.iter().map(Vec::len).sum();
    while total > max_total {
        let mut worst: Option<(usize, usize, f64)> = None;
        for (n, shots) in plans.iter().enumerate() {
            if shots.len() <= 1 {
                continue;
            }
            for (s, shot) in shots.iter().enumerate() {
                if shot.reason != ShotReason::Flag && worst.is_none_or(|w| shot.priority < w.2) {
                    worst = Some((n, s, shot.priority));
                }
            }
        }
        let Some((n, s, _)) = worst else { break };
        plans[n].remove(s);
        total -= 1;
    }
    plans
}

fn distance_to_flag(t: &ScreenTransition, flag: f64) -> f64 {
    let d = t.after_time_sec - flag;
    // A change that finished slightly after the flag is fine, but prefer ones before it
    if d <= 0.0 {
        -d
    } else {
        d * 2.0
    }
}

fn last_click(clicks: &[SessionEvent], from: f64, to: f64) -> Option<SessionEvent> {
    clicks
        .iter()
        .rev()
        .find(|c| c.time_sec >= from && c.time_sec <= to && c.x.is_some() && c.y.is_some())
        .cloned()
}

fn clamp(t: f64, duration: f64) -> f64 {
    t.max(0.0).min((duration - 0.05).max(0.0))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn transition(before: f64, after: f64, area_side: f64, transient: bool) -> ScreenTransition {
        ScreenTransition {
            before_time_sec: before,
            after_time_sec: after,
            is_transient: transient,
            region: NormalizedRect::new(0.1, 0.1, area_side, area_side),
            score: DiffScore {
                mean_diff: 0.05,
                max_tile_diff: 0.2,
                max_tile_changed_fraction: 0.5,
            },
        }
    }

    fn note(start: f64, end: f64, flags: &[f64]) -> FeedbackNote {
        let mut n = FeedbackNote::new(1, start, end, "text");
        n.flag_times_sec = flags.to_vec();
        n.is_flagged = !flags.is_empty();
        n
    }

    #[test]
    fn flag_uses_nearest_change_before_it() {
        let transitions = vec![
            transition(1.0, 2.0, 0.2, false),
            transition(8.0, 9.0, 0.2, false),
            transition(10.5, 10.8, 0.2, false), // after the flag: distance 0.8 * 2 = 1.6
        ];
        let plans = plan(&[note(5.0, 12.0, &[10.0])], &transitions, &[], 60.0);
        let flag_shot = plans[0]
            .iter()
            .find(|s| s.reason == ShotReason::Flag)
            .unwrap();
        assert_eq!(flag_shot.kind, ShotKind::Change);
        assert_eq!(flag_shot.time_sec, 9.0);
        assert_eq!(plans[0].len(), 3, "flag + 2 screen changes");
    }

    #[test]
    fn flag_without_change_is_a_still() {
        let plans = plan(&[note(5.0, 6.0, &[30.0])], &[], &[], 60.0);
        assert_eq!(plans[0].len(), 1);
        assert_eq!(plans[0][0].kind, ShotKind::Still);
        assert_eq!(plans[0][0].reason, ShotReason::Flag);
        assert_eq!(plans[0][0].time_sec, 30.0);
    }

    #[test]
    fn click_before_change_wins_ranking() {
        let transitions = vec![
            transition(2.0, 2.5, 0.9, false),
            transition(4.0, 4.5, 0.1, false),
            transition(6.0, 6.5, 0.5, true),
        ];
        let clicks = vec![SessionEvent::click(3.6, 10.0, 20.0)];
        let plans = plan(&[note(3.0, 8.0, &[])], &transitions, &clicks, 60.0);
        assert_eq!(plans[0].len(), 2);
        // The clicked change wins even though its area is smallest; the transient beats the big change
        assert!(plans[0]
            .iter()
            .any(|s| s.time_sec == 4.5 && s.reason == ShotReason::Click && s.click.is_some()));
        assert!(plans[0]
            .iter()
            .any(|s| s.time_sec == 6.5 && s.kind == ShotKind::Transient));
        assert!(plans[0][0].before_time_sec.unwrap() < plans[0][1].before_time_sec.unwrap());
    }

    #[test]
    fn quiet_note_gets_one_context_still() {
        let plans = plan(
            &[note(10.0, 11.0, &[])],
            &[transition(40.0, 41.0, 0.2, false)],
            &[],
            60.0,
        );
        assert_eq!(plans[0].len(), 1);
        assert_eq!(plans[0][0].kind, ShotKind::Still);
        assert_eq!(plans[0][0].reason, ShotReason::Context);
        assert_eq!(plans[0][0].time_sec, 10.5);
    }

    #[test]
    fn transitions_are_not_reused_across_notes() {
        let transitions = vec![transition(9.0, 10.0, 0.2, false)];
        let plans = plan(
            &[note(10.0, 12.0, &[]), note(13.0, 15.0, &[])],
            &transitions,
            &[],
            60.0,
        );
        assert_eq!(plans[0][0].kind, ShotKind::Change);
        assert_eq!(plans[1][0].kind, ShotKind::Still);
    }

    #[test]
    fn budget_trims_lowest_priority_non_flag_extras() {
        let shot = |reason: ShotReason, priority: f64| PlannedShot {
            kind: ShotKind::Change,
            reason,
            time_sec: 0.0,
            before_time_sec: None,
            region: None,
            click: None,
            score: None,
            priority,
        };
        let plans = vec![
            vec![
                shot(ShotReason::Flag, 100.0),
                shot(ShotReason::ScreenChange, 11.0),
            ],
            vec![
                shot(ShotReason::ScreenChange, 12.0),
                shot(ShotReason::Click, 25.0),
            ],
            vec![shot(ShotReason::Context, 5.0)],
        ];
        let trimmed = trim_to_budget(plans, 3);
        assert_eq!(
            trimmed.iter().map(Vec::len).collect::<Vec<_>>(),
            vec![1, 1, 1]
        );
        assert_eq!(trimmed[0][0].reason, ShotReason::Flag);
        assert_eq!(trimmed[1][0].priority, 25.0);
    }

    #[test]
    fn budget_grows_with_length() {
        assert_eq!(session_budget(60.0), 40);
        assert_eq!(session_budget(600.0), 60);
        assert_eq!(session_budget(1800.0), 180);
    }

    #[test]
    fn earlier_unflagged_note_cannot_steal_later_flags_transition() {
        let transitions = vec![transition(9.0, 10.0, 0.3, false)];
        let plans = plan(
            &[note(8.0, 11.0, &[]), note(12.0, 15.0, &[12.5])],
            &transitions,
            &[],
            60.0,
        );
        assert_eq!(plans[0][0].kind, ShotKind::Still);
        assert_eq!(plans[0][0].reason, ShotReason::Context);
        assert_eq!(plans[1][0].kind, ShotKind::Change);
        assert_eq!(plans[1][0].reason, ShotReason::Flag);
        assert_eq!(plans[1][0].time_sec, 10.0);
    }
}
