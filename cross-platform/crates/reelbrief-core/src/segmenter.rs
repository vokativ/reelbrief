//! Turns timed words into "notes": one thought per note, instead of one note per pause.
//! Port of `Sources/FeedbackCore/NoteSegmenter.swift`.

use crate::models::{FeedbackNote, SessionEvent, SessionEventKind, TranscriptWord};

/// Silence that always starts a new note.
pub const NEW_NOTE_GAP_SEC: f64 = 2.5;
/// Silence that ends a sentence even without punctuation.
pub const SENTENCE_GAP_SEC: f64 = 1.2;
/// Notes never grow longer than this.
pub const MAX_NOTE_SEC: f64 = 45.0;
/// Two flag presses closer than this are treated as an accidental double-tap on one note.
/// Distinct flags at or beyond this spacing always become separate flagged notes.
pub const DUPLICATE_FLAG_WINDOW_SEC: f64 = 0.5;

/// Spoken commands that act like pressing the Flag shortcut. Matched as whole words, longest first.
/// Deliberately explicit (no bare "bug" or "screenshot") so normal talk does not trigger them.
pub const VOICE_FLAG_PHRASES: &[&[&str]] = &[
    &["take", "a", "screenshot"],
    &["take", "screenshot"],
    &["flag", "this"],
    &["flag", "that"],
    &["flag", "it"],
    &["flag", "here"],
    &["screenshot", "this"],
    &["screenshot", "that"],
    &["screenshot", "here"],
    &["mark", "this"],
    &["mark", "that"],
];

/// Words that open a new thought ("Also, ...", "Another thing ...").
const TOPIC_STARTERS: &[&[&str]] = &[
    &["also"],
    &["another"],
    &["next"],
    &["secondly"],
    &["second"],
    &["third"],
    &["thirdly"],
    &["finally"],
    &["additionally"],
    &["besides"],
    &["moving", "on"],
    &["one", "more", "thing"],
    &["the", "other", "thing"],
    &["other", "thing"],
    &["now", "let's"],
    &["let's", "look"],
    &["let", "me", "show"],
    &["on", "the", "other", "hand"],
];

const FILLER_WORDS: &[&str] = &[
    "okay", "ok", "so", "and", "um", "uh", "uhm", "erm", "hmm", "mm", "alright", "all", "right",
    "yeah", "yes", "well", "like", "now", "then", "oh", "ah", "let's", "see",
];

const LEADING_FILLERS: &[&str] = &[
    "okay", "ok", "so", "and", "um", "uh", "alright", "right", "oh", "well",
];

/// One spoken sentence.
#[derive(Debug, Clone, PartialEq)]
pub struct SpokenSentence {
    pub start_sec: f64,
    pub end_sec: f64,
    pub text: String,
}

// MARK: - Voice flags

/// Finds spoken flag commands. Returns their times and the words with the commands removed.
pub fn extract_voice_flags(words: &[TranscriptWord]) -> (Vec<f64>, Vec<TranscriptWord>) {
    let normalized: Vec<String> = words.iter().map(|w| normalize(&w.text)).collect();
    let mut kept: Vec<TranscriptWord> = Vec::new();
    let mut flags = Vec::new();
    let mut i = 0;
    while i < words.len() {
        let matched = VOICE_FLAG_PHRASES
            .iter()
            .find(|phrase| {
                i + phrase.len() <= words.len()
                    && phrase
                        .iter()
                        .zip(&normalized[i..i + phrase.len()])
                        .all(|(p, n)| *p == n)
            })
            .map(|p| p.len())
            .unwrap_or(0);
        if matched > 0 {
            flags.push(words[i].start_sec);
            // Keep sentence boundaries: move trailing punctuation of the removed command to the previous word
            let last_removed = &words[i + matched - 1].text;
            if let Some(terminal) = trailing_terminal_punctuation(last_removed) {
                if let Some(prev) = kept.last_mut() {
                    if trailing_terminal_punctuation(&prev.text).is_none() {
                        let trimmed = prev.text.trim_matches(|c| ",;:".contains(c)).to_string();
                        prev.text = format!("{trimmed}{terminal}");
                    }
                }
            }
            i += matched;
        } else {
            kept.push(words[i].clone());
            i += 1;
        }
    }
    (flags, kept)
}

// MARK: - Sentences

pub fn sentences(words: &[TranscriptWord]) -> Vec<SpokenSentence> {
    let mut sorted: Vec<&TranscriptWord> =
        words.iter().filter(|w| !w.text.trim().is_empty()).collect();
    sorted.sort_by(|a, b| a.start_sec.total_cmp(&b.start_sec));

    let mut result = Vec::new();
    let mut current: Vec<&TranscriptWord> = Vec::new();

    fn flush(current: &mut Vec<&TranscriptWord>, result: &mut Vec<SpokenSentence>) {
        if let (Some(first), Some(last)) = (current.first(), current.last()) {
            let text = join_words(current.iter().map(|w| w.text.as_str()));
            if !text.is_empty() {
                result.push(SpokenSentence {
                    start_sec: first.start_sec,
                    end_sec: first.start_sec.max(last.end_sec),
                    text,
                });
            }
        }
        current.clear();
    }

    for (idx, word) in sorted.iter().enumerate() {
        current.push(word);
        let ends_sentence = trailing_terminal_punctuation(&word.text).is_some();
        let long_pause = sorted
            .get(idx + 1)
            .map(|next| next.start_sec - word.end_sec >= SENTENCE_GAP_SEC)
            .unwrap_or(true);
        if ends_sentence || long_pause {
            flush(&mut current, &mut result);
        }
    }
    flush(&mut current, &mut result);
    result
}

// MARK: - Notes

/// Groups sentences into notes and attaches flags. Flags with no speech nearby become their own note.
pub fn build_notes(sentences: &[SpokenSentence], flag_times: &[f64]) -> Vec<FeedbackNote> {
    let mut flags = flag_times.to_vec();
    flags.sort_by(f64::total_cmp);
    let mut groups: Vec<Vec<SpokenSentence>> = Vec::new();

    for sentence in sentences {
        let Some(current) = groups.last_mut() else {
            groups.push(vec![sentence.clone()]);
            continue;
        };
        let (first, last) = (&current[0], &current[current.len() - 1]);
        let gap = sentence.start_sec - last.end_sec;
        let too_long = sentence.end_sec - first.start_sec > MAX_NOTE_SEC;
        let opens_topic = starts_new_topic(&sentence.text);
        // A flag right after a sentence closes that thought ("...does nothing. [flag]")
        // (half a second of slack: people press the key as they start the next sentence)
        let flag_between = flags
            .iter()
            .any(|&f| f >= last.end_sec - 0.3 && f <= sentence.start_sec + 0.5);
        // Two distinct flags inside continuous speech always split into separate items in review.
        let group_flag = flags
            .iter()
            .copied()
            .find(|&f| f >= first.start_sec - 0.25 && f <= last.end_sec + 0.3);
        let sentence_has_distinct_flag = group_flag.is_some_and(|first_flag| {
            flags.iter().any(|&f| {
                f >= first_flag + DUPLICATE_FLAG_WINDOW_SEC
                    && f >= sentence.start_sec - 0.25
                    && f <= sentence.end_sec + 0.25
            })
        });
        if gap >= NEW_NOTE_GAP_SEC || too_long || opens_topic || flag_between || sentence_has_distinct_flag {
            groups.push(vec![sentence.clone()]);
        } else {
            current.push(sentence.clone());
        }
    }

    let groups = merge_filler_groups(groups, &flags);

    let mut notes: Vec<FeedbackNote> = groups
        .iter()
        .filter(|g| !g.is_empty())
        .map(|group| {
            let first = &group[0];
            let last = &group[group.len() - 1];
            let text = group
                .iter()
                .map(|s| s.text.as_str())
                .collect::<Vec<_>>()
                .join(" ");
            FeedbackNote::new(0, first.start_sec, first.start_sec.max(last.end_sec), text)
        })
        .collect();

    // Attach every flag to its own note; only accidental double-taps (< DUPLICATE_FLAG_WINDOW_SEC from the first tap) share one.
    for &flag in &flags {
        if let Some(dup_idx) = notes.iter().position(|n| {
            n.is_flagged
                && n.flag_times_sec
                    .first()
                    .is_some_and(|&first| (flag - first).abs() < DUPLICATE_FLAG_WINDOW_SEC)
        }) {
            notes[dup_idx].flag_times_sec.push(flag);
        } else if let Some(idx) = note_index_for_flag_with(flag, &notes, false) {
            notes[idx].is_flagged = true;
            notes[idx].flag_times_sec.push(flag);
        } else {
            let mut silent = FeedbackNote::new(0, flag, flag, "");
            silent.is_flagged = true;
            silent.flag_times_sec = vec![flag];
            notes.push(silent);
        }
    }

    notes.sort_by(|a, b| {
        a.start_sec.total_cmp(&b.start_sec).then_with(|| {
            let fa = a.flag_times_sec.first().copied().unwrap_or(a.start_sec);
            let fb = b.flag_times_sec.first().copied().unwrap_or(b.start_sec);
            fa.total_cmp(&fb)
        })
    });
    for (i, note) in notes.iter_mut().enumerate() {
        note.index = i + 1;
    }
    notes
}

/// Which note a flag belongs to: the note it falls inside, else the note that just ended (within 4s),
/// else a note starting within 1.5s after it.
pub fn note_index_for_flag(flag: f64, notes: &[FeedbackNote]) -> Option<usize> {
    note_index_for_flag_with(flag, notes, true)
}

fn note_index_for_flag_with(
    flag: f64,
    notes: &[FeedbackNote],
    allow_flagged: bool,
) -> Option<usize> {
    let eligible = |n: &FeedbackNote| allow_flagged || !n.is_flagged;
    if let Some(inside) = notes
        .iter()
        .position(|n| eligible(n) && flag >= n.start_sec - 0.25 && flag <= n.end_sec + 0.25)
    {
        return Some(inside);
    }
    let mut before: Option<usize> = None;
    for (i, n) in notes.iter().enumerate() {
        if eligible(n) && n.end_sec <= flag && flag - n.end_sec <= 4.0 {
            // `max` in Swift returns the last of equal maxima
            if before.is_none_or(|b| notes[b].end_sec <= n.end_sec) {
                before = Some(i);
            }
        }
    }
    if before.is_some() {
        return before;
    }
    notes
        .iter()
        .position(|n| eligible(n) && n.start_sec > flag && n.start_sec - flag <= 1.5)
}

/// Attaches clicks / app switches that happened since the previous note (max 20s back) as "steps",
/// and records which app and window were in front.
pub fn attach_steps(notes: &mut [FeedbackNote], events: &[SessionEvent], max_steps: usize) {
    let mut step_events: Vec<&SessionEvent> = events
        .iter()
        .filter(|e| {
            matches!(
                e.kind,
                SessionEventKind::Click | SessionEventKind::AppSwitch
            )
        })
        .collect();
    if step_events.is_empty() {
        return;
    }
    step_events.sort_by(|a, b| a.time_sec.total_cmp(&b.time_sec));

    let mut previous_end = f64::NEG_INFINITY;
    for note in notes.iter_mut() {
        let window_start = previous_end.max(note.start_sec - 20.0);
        let window_end = note.end_sec.max(
            note.flag_times_sec
                .iter()
                .copied()
                .fold(note.end_sec, f64::max),
        );
        let in_window: Vec<SessionEvent> = step_events
            .iter()
            .filter(|e| e.time_sec > window_start && e.time_sec <= window_end)
            .map(|e| (*e).clone())
            .collect();
        let skip = in_window.len().saturating_sub(max_steps);
        note.steps = in_window.into_iter().skip(skip).collect();

        // Front app/window: the latest event at or before the middle of the note
        let mid = (note.start_sec + window_end) / 2.0;
        if let Some(context) = step_events
            .iter()
            .rev()
            .find(|e| e.time_sec <= mid && e.app_name.is_some())
        {
            note.app_name = context.app_name.clone();
            note.window_title = context.window_title.clone();
        }
        previous_end = window_end;
    }
}

// MARK: - Helpers

fn merge_filler_groups(
    groups: Vec<Vec<SpokenSentence>>,
    flags: &[f64],
) -> Vec<Vec<SpokenSentence>> {
    let mut result: Vec<Vec<SpokenSentence>> = Vec::new();
    let mut pending: Vec<SpokenSentence> = Vec::new();

    for group in groups {
        let mut merged = std::mem::take(&mut pending);
        merged.extend(group);
        let is_filler = meaningful_word_count(&joined_text(&merged)) < 3;
        let has_flag = match (merged.first(), merged.last()) {
            (Some(first), Some(last)) => flags
                .iter()
                .any(|&f| f >= first.start_sec - 0.25 && f <= last.end_sec + 4.0),
            _ => false,
        };
        if is_filler && !has_flag {
            pending = merged; // carry into the next group
        } else {
            result.push(merged);
        }
    }
    // Trailing filler ("Okay, that's it.") joins the last note if it is close, otherwise it is dropped
    // unless it still says something.
    if !pending.is_empty() {
        let last_end = result.last().and_then(|g| g.last()).map(|s| s.end_sec);
        match last_end {
            Some(end) if pending[0].start_sec - end < 6.0 => {
                result.last_mut().unwrap().extend(pending);
            }
            _ => {
                if meaningful_word_count(&joined_text(&pending)) > 0 {
                    result.push(pending);
                }
            }
        }
    }
    result
}

fn joined_text(sentences: &[SpokenSentence]) -> String {
    sentences
        .iter()
        .map(|s| s.text.as_str())
        .collect::<Vec<_>>()
        .join(" ")
}

fn meaningful_word_count(text: &str) -> usize {
    text.split(' ')
        .map(normalize)
        .filter(|w| !w.is_empty() && !FILLER_WORDS.contains(&w.as_str()))
        .count()
}

fn starts_new_topic(sentence: &str) -> bool {
    let mut words: Vec<String> = sentence
        .split(' ')
        .map(normalize)
        .filter(|w| !w.is_empty())
        .collect();
    // Skip leading fillers: "Okay, and also ..." -> "also ..."
    while words.len() > 1 && LEADING_FILLERS.contains(&words[0].as_str()) {
        words.remove(0);
    }
    TOPIC_STARTERS.iter().any(|starter| {
        words.len() >= starter.len() && starter.iter().zip(&words).all(|(s, w)| *s == w)
    })
}

/// Unicode-ish punctuation test, close to Foundation's `CharacterSet.punctuationCharacters`.
pub(crate) fn is_punctuation(c: char) -> bool {
    if c.is_ascii() {
        // Foundation's punctuation set excludes symbols such as $ + < = > ^ ` | ~
        return c.is_ascii_punctuation() && !"$+<=>^`|~".contains(c);
    }
    matches!(
        c,
        '\u{2010}'..='\u{2027}' | '\u{2030}'..='\u{205E}' | '\u{3001}'..='\u{3003}' | '\u{3008}'..='\u{3011}'
            | '¡' | '§' | '«' | '¶' | '·' | '»' | '¿'
    )
}

pub(crate) fn normalize(word: &str) -> String {
    let lowered = word.to_lowercase().replace('’', "'");
    let trimmed = lowered.trim_matches(|c: char| is_punctuation(c) && c != '\'');
    trimmed.trim_matches(|c| c == '\'' || c == '"').to_string()
}

pub(crate) fn trailing_terminal_punctuation(word: &str) -> Option<char> {
    let stripped = word.trim_matches(|c| "\"'”’)]".contains(c));
    let last = stripped.chars().last()?;
    ".!?…".contains(last).then_some(last)
}

fn join_words<'a>(words: impl Iterator<Item = &'a str>) -> String {
    let joined = words
        .map(str::trim)
        .filter(|w| !w.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    // Same as replacing " ([,.!?;:])" with "$1"
    let mut out = String::with_capacity(joined.len());
    for c in joined.chars() {
        if ",.!?;:".contains(c) && out.ends_with(' ') {
            out.pop();
        }
        out.push(c);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(spec: &[(f64, &str)]) -> Vec<TranscriptWord> {
        spec.iter()
            .map(|(t, w)| TranscriptWord::new(*t, *t + 0.3, *w))
            .collect()
    }

    /// Words spaced 0.4s apart starting at `start`.
    fn spoken(start: f64, text: &str) -> Vec<TranscriptWord> {
        text.split(' ')
            .enumerate()
            .map(|(i, w)| {
                TranscriptWord::new(start + i as f64 * 0.4, start + i as f64 * 0.4 + 0.3, w)
            })
            .collect()
    }

    #[test]
    fn splits_sentences_on_punctuation_and_long_pauses() {
        let mut w = spoken(0.0, "The button is broken.");
        w.extend(spoken(2.0, "It does nothing"));
        w.extend(spoken(5.0, "when I click it"));
        let s = sentences(&w);
        assert_eq!(s.len(), 3);
        assert_eq!(s[0].text, "The button is broken.");
        assert_eq!(s[1].text, "It does nothing");
        assert_eq!(s[2].text, "when I click it");
    }

    #[test]
    fn joins_punctuation_to_previous_word() {
        let w = words(&[(0.0, "Hello"), (0.3, ","), (0.6, "world"), (0.9, ".")]);
        assert_eq!(sentences(&w)[0].text, "Hello, world.");
    }

    #[test]
    fn extracts_voice_flags_and_keeps_sentence_end() {
        let w = words(&[
            (0.0, "Save"),
            (0.4, "is"),
            (0.8, "broken,"),
            (1.2, "flag"),
            (1.6, "this."),
            (2.0, "Next"),
            (2.4, "one"),
        ]);
        let (flags, kept) = extract_voice_flags(&w);
        assert_eq!(flags, vec![1.2]);
        let texts: Vec<_> = kept.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts, vec!["Save", "is", "broken.", "Next", "one"]);

        let (flags, kept) = extract_voice_flags(&words(&[
            (0.0, "Take"),
            (0.3, "a"),
            (0.6, "screenshot!"),
            (1.0, "Flagging"),
            (1.3, "is"),
            (1.6, "fun"),
        ]));
        assert_eq!(flags, vec![0.0]);
        assert_eq!(kept.len(), 3, "'Flagging' must not match 'flag this'");
    }

    #[test]
    fn new_note_on_gap_topic_starter_and_flag() {
        let s = |start: f64, end: f64, text: &str| SpokenSentence {
            start_sec: start,
            end_sec: end,
            text: text.to_string(),
        };
        let sentences = vec![
            s(0.0, 2.0, "The checkout button is too small."),
            s(2.5, 4.0, "It is hard to tap on a phone."),
            s(4.5, 6.0, "Also the price label overlaps the icon."),
            s(10.0, 12.0, "The footer text is cut off at the bottom."),
            s(12.5, 14.0, "And the links in it do not work."),
        ];
        let notes = build_notes(&sentences, &[12.2]);
        assert_eq!(notes.len(), 4);
        assert_eq!(
            notes[0].text,
            "The checkout button is too small. It is hard to tap on a phone."
        );
        assert!(notes[1].text.starts_with("Also"));
        assert!(notes[2].is_flagged);
        assert_eq!(notes[2].flag_times_sec, vec![12.2]);
        assert_eq!(notes[3].text, "And the links in it do not work.");
        assert_eq!(
            notes.iter().map(|n| n.index).collect::<Vec<_>>(),
            vec![1, 2, 3, 4]
        );
    }

    #[test]
    fn filler_only_groups_merge_into_next_note() {
        let s = |start: f64, end: f64, text: &str| SpokenSentence {
            start_sec: start,
            end_sec: end,
            text: text.to_string(),
        };
        let notes = build_notes(
            &[
                s(0.0, 1.0, "Okay, so."),
                s(5.0, 8.0, "The search results load very slowly."),
                s(20.0, 21.0, "Okay."),
            ],
            &[],
        );
        assert_eq!(notes.len(), 1);
        assert_eq!(
            notes[0].text,
            "Okay, so. The search results load very slowly."
        );
    }

    #[test]
    fn flag_attachment_rules() {
        let mut a = FeedbackNote::new(1, 10.0, 15.0, "a");
        a.index = 1;
        let b = FeedbackNote::new(2, 30.0, 35.0, "b");
        let notes = vec![a, b];
        assert_eq!(note_index_for_flag(12.0, &notes), Some(0)); // inside
        assert_eq!(note_index_for_flag(15.2, &notes), Some(0)); // inside with slack
        assert_eq!(note_index_for_flag(18.5, &notes), Some(0)); // just ended within 4s
        assert_eq!(note_index_for_flag(29.0, &notes), Some(1)); // starting within 1.5s
        assert_eq!(note_index_for_flag(22.0, &notes), None); // silent note

        let built = build_notes(
            &[SpokenSentence {
                start_sec: 10.0,
                end_sec: 15.0,
                text: "The menu flickers when I hover over it.".into(),
            }],
            &[40.0],
        );
        assert_eq!(built.len(), 2);
        assert_eq!(built[1].text, "");
        assert!(built[1].is_flagged);
        assert_eq!(built[1].start_sec, 40.0);
    }

    #[test]
    fn attaches_steps_and_front_app() {
        let mut notes = vec![
            FeedbackNote::new(1, 10.0, 14.0, "first"),
            FeedbackNote::new(2, 40.0, 44.0, "second"),
        ];
        let mut click1 = SessionEvent::click(8.0, 10.0, 10.0);
        click1.app_name = Some("Safari".into());
        click1.window_title = Some("Shop".into());
        let mut switch = SessionEvent::new(15.0, SessionEventKind::AppSwitch);
        switch.app_name = Some("Mail".into());
        let early = SessionEvent::click(19.0, 1.0, 1.0); // > 20s before note 2, but after note 1
        let flag = SessionEvent::flag(41.0, crate::models::FlagSource::Hotkey);
        let mut many: Vec<SessionEvent> = (0..10)
            .map(|i| SessionEvent::click(30.0 + i as f64, 5.0, 5.0))
            .collect();
        many.extend([click1, switch, early, flag]);
        attach_steps(&mut notes, &many, 8);
        assert_eq!(notes[0].steps.len(), 1);
        assert_eq!(notes[0].app_name.as_deref(), Some("Safari"));
        assert_eq!(notes[0].window_title.as_deref(), Some("Shop"));
        assert_eq!(notes[1].steps.len(), 8, "capped at max steps");
        assert_eq!(notes[1].steps[0].time_sec, 32.0, "keeps the latest steps");
        assert_eq!(notes[1].app_name.as_deref(), Some("Mail"));
    }

    #[test]
    fn normalizes_words() {
        assert_eq!(normalize("“Flag,"), "flag");
        assert_eq!(normalize("Let’s"), "let's");
        assert_eq!(
            normalize("'this.'"),
            "this.",
            "same quirk as Swift: quotes are trimmed last"
        );
        assert_eq!(trailing_terminal_punctuation("done.”"), Some('.'));
        assert_eq!(trailing_terminal_punctuation("done,"), None);
    }

    #[test]
    fn distinct_flags_in_continuous_speech_split_into_separate_notes() {
        let s = |start: f64, end: f64, text: &str| SpokenSentence {
            start_sec: start,
            end_sec: end,
            text: text.to_string(),
        };
        let notes = build_notes(
            &[
                s(0.0, 3.0, "First problem is the header padding."),
                s(3.2, 6.0, "Second problem is the broken button."),
            ],
            &[1.0, 4.5],
        );
        assert_eq!(notes.len(), 2);
        assert!(notes[0].is_flagged);
        assert!(notes[1].is_flagged);
        assert_eq!(notes[0].flag_times_sec, vec![1.0]);
        assert_eq!(notes[1].flag_times_sec, vec![4.5]);
        assert_eq!(notes[0].text, "First problem is the header padding.");
        assert_eq!(notes[1].text, "Second problem is the broken button.");
    }

    #[test]
    fn distinct_flags_during_one_sentence_produce_two_flagged_notes() {
        let notes = build_notes(
            &[SpokenSentence {
                start_sec: 10.0,
                end_sec: 15.0,
                text: "Look at both of these glitches here.".into(),
            }],
            &[11.0, 14.0],
        );
        assert_eq!(notes.len(), 2);
        assert!(notes[0].is_flagged && notes[1].is_flagged);
        assert_eq!(notes[0].flag_times_sec, vec![11.0]);
        assert_eq!(notes[1].flag_times_sec, vec![14.0]);
        assert_eq!(notes[0].text, "Look at both of these glitches here.");
        assert_eq!(notes[1].text, "");
    }

    #[test]
    fn double_tap_flags_stay_on_one_note() {
        let notes = build_notes(
            &[SpokenSentence {
                start_sec: 10.0,
                end_sec: 14.0,
                text: "The dropdown clips the bottom item.".into(),
            }],
            &[11.0, 11.3],
        );
        assert_eq!(notes.len(), 1);
        assert!(notes[0].is_flagged);
        assert_eq!(notes[0].flag_times_sec, vec![11.0, 11.3]);
    }

    #[test]
    fn duplicate_flag_window_is_anchored_to_first_tap_and_exact_half_second_splits() {
        let chain = build_notes(
            &[SpokenSentence {
                start_sec: 0.0,
                end_sec: 3.0,
                text: "Rapid taps across the window.".into(),
            }],
            &[0.0, 0.4, 0.8],
        );
        assert_eq!(chain.len(), 2);
        assert_eq!(chain[0].flag_times_sec, vec![0.0, 0.4]);
        assert_eq!(chain[1].flag_times_sec, vec![0.8]);

        let boundary = build_notes(
            &[SpokenSentence {
                start_sec: 0.0,
                end_sec: 3.0,
                text: "Exact half-second boundary.".into(),
            }],
            &[1.0, 1.5],
        );
        assert_eq!(boundary.len(), 2);
        assert_eq!(boundary[0].flag_times_sec, vec![1.0]);
        assert_eq!(boundary[1].flag_times_sec, vec![1.5]);
    }
}
