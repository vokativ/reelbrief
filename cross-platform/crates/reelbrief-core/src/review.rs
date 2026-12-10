//! "Check Your Notes": applies the reviewer's edits to a finished brief and suggests note types.
//!
//! Port of what the macOS review window does (`ReviewWindowController.swift`): per note the reviewer
//! can remove or restore it, fix its wording and pick a type (Bug / Idea / Question / Works well).
//! There is no reordering. Saving rewrites `FEEDBACK.md`, `transcript.md` and `session.json`
//! (stamped with `reviewedAt`) through [`report::save_reviewed_session`].
//!
//! The edits come as an `edits.json` file ([`ReviewEdits`]); notes are addressed by their `index`
//! from `session.json`, which never changes.

use crate::models::{NoteKind, NoteKindSource, SessionMetadata};
use crate::report::{self, ReportError};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum ReviewError {
    #[error("could not read {path}: {reason}")]
    Read { path: PathBuf, reason: String },
    #[error("{0}")]
    InvalidEdits(String),
    #[error(transparent)]
    Report(#[from] ReportError),
}

/// What the reviewer chose for a note's type. `none` takes the type away again ("Not set").
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum KindChoice {
    None,
    Bug,
    Idea,
    Question,
    /// "Works well".
    Praise,
}

impl KindChoice {
    fn note_kind(self) -> Option<NoteKind> {
        match self {
            Self::None => None,
            Self::Bug => Some(NoteKind::Bug),
            Self::Idea => Some(NoteKind::Idea),
            Self::Question => Some(NoteKind::Question),
            Self::Praise => Some(NoteKind::Praise),
        }
    }
}

/// The edits to one note. Every field but `index` is optional; a missing field leaves the note as it is.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct NoteEdit {
    /// The note's `index` in `session.json`.
    pub index: usize,
    /// `true` leaves the note out of the brief (Remove), `false` puts it back (Restore).
    #[serde(default)]
    pub removed: Option<bool>,
    /// The note's text as it should read now. The transcript's own text is kept in the brief as
    /// "originally transcribed as"; sending the transcript's exact text again clears the edit.
    #[serde(default)]
    pub text: Option<String>,
    /// The chosen type. Needed whenever `kindSource` is given.
    #[serde(default)]
    pub kind: Option<KindChoice>,
    /// Who decided the type: `reviewer` (the default, the person picked it) or `model` (an automatic
    /// suggestion the person left as it was; the brief marks it as a weak hint).
    #[serde(default)]
    pub kind_source: Option<NoteKindSource>,
}

fn default_version() -> i64 {
    1
}

fn default_true() -> bool {
    true
}

/// The `edits.json` file: what the reviewer changed in the review window.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ReviewEdits {
    #[serde(default = "default_version")]
    pub version: i64,
    /// The window's "Sort notes into types" switch. `false` saves the brief without any note type
    /// (also the ones set earlier), exactly like switching it off on macOS. Default: `true`.
    #[serde(default = "default_true")]
    pub sort_into_types: bool,
    /// One entry per note that changed; notes not listed stay as they are.
    #[serde(default)]
    pub notes: Vec<NoteEdit>,
}

impl ReviewEdits {
    pub fn parse(json: &str) -> Result<Self, ReviewError> {
        let edits: Self = serde_json::from_str(json)
            .map_err(|e| ReviewError::InvalidEdits(format!("the notes file is not valid: {e}")))?;
        if edits.version != 1 {
            return Err(ReviewError::InvalidEdits(format!(
                "the notes file has version {}, this app reads version 1",
                edits.version
            )));
        }
        Ok(edits)
    }

    pub fn load(path: &Path) -> Result<Self, ReviewError> {
        let raw = std::fs::read_to_string(path).map_err(|e| ReviewError::Read {
            path: path.to_path_buf(),
            reason: e.to_string(),
        })?;
        Self::parse(&raw)
    }
}

/// Returns `metadata` with `edits` applied, the way the macOS review window edits its notes: Remove /
/// Restore flips `isRemoved`; edited text is stored only when it differs from the transcript; a chosen
/// type is stored with its source. With `sortIntoTypes` off every type is dropped, like on save in the app.
pub fn apply_edits(
    metadata: &SessionMetadata,
    edits: &ReviewEdits,
) -> Result<SessionMetadata, ReviewError> {
    let mut seen = BTreeSet::new();
    for edit in &edits.notes {
        if !seen.insert(edit.index) {
            return Err(ReviewError::InvalidEdits(format!(
                "note {} is listed twice in the notes file",
                edit.index
            )));
        }
        if edit.kind_source.is_some() && edit.kind.is_none() {
            return Err(ReviewError::InvalidEdits(format!(
                "note {}: `kindSource` needs a `kind`",
                edit.index
            )));
        }
    }

    let mut updated = metadata.clone();
    for edit in &edits.notes {
        let Some(note) = updated.notes.iter_mut().find(|n| n.index == edit.index) else {
            return Err(ReviewError::InvalidEdits(format!(
                "the notes file changes note {}, which is not in this session",
                edit.index
            )));
        };
        if let Some(removed) = edit.removed {
            note.is_removed = removed;
        }
        if let Some(text) = &edit.text {
            note.edited_text = (*text != note.text).then(|| text.clone());
        }
        if let Some(choice) = edit.kind {
            match choice.note_kind() {
                Some(kind) => {
                    note.kind = Some(kind);
                    note.kind_source = Some(edit.kind_source.unwrap_or(NoteKindSource::Reviewer));
                }
                None => {
                    note.kind = None;
                    note.kind_source = None;
                }
            }
        }
    }

    Ok(if edits.sort_into_types {
        updated
    } else {
        updated.without_types()
    })
}

/// Loads `<session_dir>/session.json`, applies `edits`, and saves: `session.json` (with `reviewedAt`),
/// `FEEDBACK.md` and `transcript.md` are rewritten. Returns the saved session.
pub fn review_session(
    session_dir: &Path,
    edits: &ReviewEdits,
) -> Result<SessionMetadata, ReviewError> {
    let metadata = load_session(session_dir)?;
    let edited = apply_edits(&metadata, edits)?;
    Ok(report::save_reviewed_session(&edited, session_dir)?)
}

/// Reads `<session_dir>/session.json`.
pub fn load_session(session_dir: &Path) -> Result<SessionMetadata, ReviewError> {
    let path = session_dir.join("session.json");
    SessionMetadata::load(&path).map_err(|e| ReviewError::Read {
        path,
        reason: e.to_string(),
    })
}

// MARK: - Suggested types

/// What the review window needs to show "SUGGESTED" types: one entry per note of the session.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteSuggestion {
    pub index: usize,
    pub start_sec: f64,
    /// What the note says now (the reviewer's edit, else the transcript).
    pub text: String,
    pub removed: bool,
    /// The type saved in `session.json` so far (null = not set).
    pub kind: Option<NoteKind>,
    /// Who set `kind` (null when it is not set).
    pub kind_source: Option<NoteKindSource>,
    /// The automatic guess, only for notes that are not removed and have no type yet (like the macOS
    /// window); null = not sure, leave it unsorted.
    pub suggested_kind: Option<NoteKind>,
}

/// A suggested type for every note, from its words alone (never the screenshots).
pub fn suggestions(metadata: &SessionMetadata) -> Vec<NoteSuggestion> {
    metadata
        .notes
        .iter()
        .map(|note| {
            let text = note.display_text();
            NoteSuggestion {
                index: note.index,
                start_sec: note.start_sec,
                text: text.to_string(),
                removed: note.is_removed,
                kind: note.kind,
                kind_source: note.kind.and(note.kind_source),
                suggested_kind: if note.is_removed || note.kind.is_some() {
                    None
                } else {
                    suggest_kind(text)
                },
            }
        })
        .collect()
}

/// The `reelbrief-cli review <session> --suggest` output: `{"version":1,"sessionId":…,"notes":[…]}`
/// with one [`NoteSuggestion`] per note.
pub fn suggestions_report(metadata: &SessionMetadata) -> serde_json::Value {
    serde_json::json!({
        "version": 1,
        "sessionId": metadata.session_id,
        "notes": suggestions(metadata),
    })
}

/// Notes shorter than this are never sorted (same limit as the macOS classifier).
const MIN_SUGGEST_CHARS: usize = 8;

/// Wishes and suggestions. Checked first: "maybe add a dark mode" is an idea, not a bug.
const IDEA_PHRASES: &[&str] = &[
    "maybe",
    "perhaps",
    "would be nice",
    "would be great",
    "would be cool",
    "would be better",
    "would be useful",
    "i would like",
    "i'd like",
    "i wish",
    "wish it",
    "could we",
    "can we",
    "we could",
    "you could",
    "you should",
    "should add",
    "should have",
    "should be able",
    "what if",
    "how about",
    "why not",
    "suggest*",
    "idea",
    "feature request",
    "nice to have",
    "might be better",
    "add a",
    "add an",
    "add some",
];

/// Something is broken, wrong, confusing or hard to use.
const BUG_PHRASES: &[&str] = &[
    "bug",
    "bugs",
    "buggy",
    "broken",
    "doesn't work",
    "does not work",
    "didn't work",
    "not working",
    "isn't working",
    "stopped working",
    "does nothing",
    "nothing happens",
    "nothing happened",
    "no response",
    "error*",
    "crash*",
    "freez*",
    "froze",
    "frozen",
    "stuck",
    "hangs",
    "hanging",
    "hung",
    "slow*",
    "lag",
    "lags",
    "laggy",
    "glitch*",
    "flicker*",
    "wrong",
    "incorrect",
    "fail*",
    "can't",
    "cannot",
    "won't",
    "unable",
    "missing",
    "disappear*",
    "overlap*",
    "cut off",
    "cuts off",
    "misaligned",
    "blank",
    "spins forever",
    "loading forever",
    "confus*",
    "unclear",
    "hard to",
    "difficult",
    "annoying",
    "weird",
    "unexpected",
    "typo*",
    "ugly",
];

/// Praise for something that works.
const PRAISE_PHRASES: &[&str] = &[
    "works well",
    "works great",
    "works nicely",
    "works perfectly",
    "works fine",
    "love",
    "like how",
    "i like",
    "nice",
    "great",
    "good job",
    "looks good",
    "feels good",
    "smooth",
    "perfect",
    "awesome",
    "excellent",
    "well done",
    "intuitive",
    "easy to",
];

/// Words that turn praise around ("not great").
const NEGATIONS: &[&str] = &["not", "never", "no", "nothing", "hardly", "barely", "too"];

const QUESTION_STARTS: &[&str] = &[
    "how",
    "why",
    "what",
    "where",
    "when",
    "which",
    "who",
    "is there",
    "are there",
    "is this",
    "is it",
    "does this",
    "does it",
    "do i",
    "can i",
    "should i",
];

/// A quick guess of what kind of feedback a note is, from its words alone: `None` = not sure.
///
/// macOS asks Apple's on-device language model; this engine has no such model, so it reads the words
/// with fixed rules instead, and stays quiet whenever the note does not clearly fit. Always a hint:
/// store it with [`NoteKindSource::Model`] so the brief tells the AI assistant to treat it that way.
pub fn suggest_kind(text: &str) -> Option<NoteKind> {
    let trimmed = text.trim();
    if trimmed.chars().count() < MIN_SUGGEST_CHARS {
        return None;
    }
    // Speech-to-text writes typographic apostrophes
    let lower = trimmed
        .to_lowercase()
        .replace(['\u{2019}', '\u{2018}'], "'");
    let has = |phrases: &[&str]| phrases.iter().any(|p| contains_phrase(&lower, p));

    if has(IDEA_PHRASES) {
        return Some(NoteKind::Idea);
    }
    if has(BUG_PHRASES) {
        return Some(NoteKind::Bug);
    }
    if has(PRAISE_PHRASES) {
        let negated = lower.contains("n't") || has(NEGATIONS);
        return (!negated).then_some(NoteKind::Praise);
    }
    if lower.contains('?')
        || QUESTION_STARTS
            .iter()
            .any(|s| starts_with_phrase(&lower, s))
    {
        return Some(NoteKind::Question);
    }
    None
}

/// `phrase` appears in `text` as whole words. A trailing `*` lets the last word run on
/// (`crash*` finds "crashes").
fn contains_phrase(text: &str, phrase: &str) -> bool {
    let (needle, open_end) = match phrase.strip_suffix('*') {
        Some(stem) => (stem, true),
        None => (phrase, false),
    };
    let mut from = 0;
    while let Some(found) = text[from..].find(needle) {
        let start = from + found;
        let end = start + needle.len();
        let word_before = text[..start]
            .chars()
            .next_back()
            .is_some_and(char::is_alphanumeric);
        let word_after = text[end..]
            .chars()
            .next()
            .is_some_and(char::is_alphanumeric);
        if !word_before && (open_end || !word_after) {
            return true;
        }
        from = start + text[start..].chars().next().map_or(1, char::len_utf8);
    }
    false
}

fn starts_with_phrase(text: &str, phrase: &str) -> bool {
    let text = text.trim_start_matches(|c: char| !c.is_alphanumeric());
    text.starts_with(phrase)
        && !text[phrase.len()..]
            .chars()
            .next()
            .is_some_and(char::is_alphanumeric)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn fixture_json() -> String {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/macos-session.json");
        fs::read_to_string(path).unwrap()
    }

    fn fixture() -> SessionMetadata {
        serde_json::from_str(&fixture_json()).unwrap()
    }

    fn edits(json: &str) -> ReviewEdits {
        ReviewEdits::parse(json).unwrap()
    }

    fn temp_session(name: &str) -> PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("reelbrief-review-{name}-{nanos}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("session.json"), fixture_json()).unwrap();
        dir
    }

    #[test]
    fn edits_default_to_sorting_on_and_reject_typos() {
        let parsed = edits(r#"{"notes":[{"index":2,"removed":true}]}"#);
        assert!(parsed.sort_into_types);
        assert_eq!(parsed.notes[0].removed, Some(true));
        assert_eq!(parsed.notes[0].text, None);

        // A misspelled field must not silently do nothing
        assert!(ReviewEdits::parse(r#"{"notes":[{"index":1,"remove":true}]}"#).is_err());
        assert!(ReviewEdits::parse(r#"{"notes":[{"index":1,"kind":"worksWell"}]}"#).is_err());
        assert!(ReviewEdits::parse(r#"{"version":2,"notes":[]}"#).is_err());
        assert!(ReviewEdits::parse("not json").is_err());
    }

    #[test]
    fn removing_and_restoring_a_note_flips_is_removed() {
        let meta = fixture();
        let removed =
            apply_edits(&meta, &edits(r#"{"notes":[{"index":2,"removed":true}]}"#)).unwrap();
        assert!(!removed.notes[0].is_removed);
        assert!(removed.notes[1].is_removed);
        assert_eq!(removed.active_notes().count(), 1);

        let restored = apply_edits(
            &removed,
            &edits(r#"{"notes":[{"index":2,"removed":false}]}"#),
        )
        .unwrap();
        assert!(!restored.notes[1].is_removed);
    }

    #[test]
    fn edited_text_is_kept_only_when_it_differs_from_the_transcript() {
        let meta = fixture();
        let fixed = apply_edits(
            &meta,
            &edits(r#"{"notes":[{"index":1,"text":"The Save button does nothing on Windows."}]}"#),
        )
        .unwrap();
        assert_eq!(
            fixed.notes[0].edited_text.as_deref(),
            Some("The Save button does nothing on Windows.")
        );
        assert_eq!(
            fixed.notes[0].display_text(),
            "The Save button does nothing on Windows."
        );
        assert_eq!(fixed.notes[0].text, "The save button does nothing.");

        // Typing the transcript back in undoes the edit (macOS: editedText = nil)
        let undone = apply_edits(
            &fixed,
            &edits(r#"{"notes":[{"index":1,"text":"The save button does nothing."}]}"#),
        )
        .unwrap();
        assert_eq!(undone.notes[0].edited_text, None);
    }

    #[test]
    fn a_chosen_type_is_stored_with_its_source_and_none_clears_it() {
        let meta = fixture();
        let typed = apply_edits(
            &meta,
            &edits(
                r#"{"notes":[
                    {"index":1,"kind":"bug"},
                    {"index":2,"kind":"idea","kindSource":"model"}
                ]}"#,
            ),
        )
        .unwrap();
        assert_eq!(typed.notes[0].kind, Some(NoteKind::Bug));
        assert_eq!(typed.notes[0].kind_source, Some(NoteKindSource::Reviewer));
        assert!(!typed.notes[0].is_kind_suggested());
        assert_eq!(typed.notes[1].kind, Some(NoteKind::Idea));
        assert!(typed.notes[1].is_kind_suggested());

        let cleared =
            apply_edits(&typed, &edits(r#"{"notes":[{"index":1,"kind":"none"}]}"#)).unwrap();
        assert_eq!(cleared.notes[0].kind, None);
        assert_eq!(cleared.notes[0].kind_source, None);
        // Not mentioned: untouched
        assert_eq!(cleared.notes[1].kind, Some(NoteKind::Idea));

        let praise =
            apply_edits(&meta, &edits(r#"{"notes":[{"index":2,"kind":"praise"}]}"#)).unwrap();
        assert_eq!(
            praise.notes[1].kind.map(NoteKind::display_name),
            Some("Works well")
        );
    }

    #[test]
    fn sorting_off_drops_every_type() {
        let mut meta = fixture();
        meta.notes[0].kind = Some(NoteKind::Bug);
        meta.notes[0].kind_source = Some(NoteKindSource::Reviewer);
        let saved = apply_edits(
            &meta,
            &edits(r#"{"sortIntoTypes":false,"notes":[{"index":2,"kind":"idea"}]}"#),
        )
        .unwrap();
        assert!(saved
            .notes
            .iter()
            .all(|n| n.kind.is_none() && n.kind_source.is_none()));
    }

    #[test]
    fn edits_for_unknown_or_repeated_notes_are_refused() {
        let meta = fixture();
        let unknown = apply_edits(&meta, &edits(r#"{"notes":[{"index":9,"removed":true}]}"#));
        assert!(unknown.unwrap_err().to_string().contains("note 9"));
        let twice = apply_edits(
            &meta,
            &edits(r#"{"notes":[{"index":1,"removed":true},{"index":1,"removed":false}]}"#),
        );
        assert!(twice.unwrap_err().to_string().contains("twice"));
        let orphan = apply_edits(
            &meta,
            &edits(r#"{"notes":[{"index":1,"kindSource":"model"}]}"#),
        );
        assert!(orphan.unwrap_err().to_string().contains("kindSource"));
    }

    #[test]
    fn review_session_rewrites_the_brief_like_the_macos_save() {
        let dir = temp_session("save");
        let saved = review_session(
            &dir,
            &edits(
                r#"{"notes":[
                    {"index":1,"text":"Save does nothing on click.","kind":"bug"},
                    {"index":2,"removed":true}
                ]}"#,
            ),
        )
        .unwrap();
        assert!(saved.reviewed_at.is_some());

        let md = fs::read_to_string(dir.join("FEEDBACK.md")).unwrap();
        assert!(md.contains("> Save does nothing on click."));
        assert!(md.contains("Originally transcribed as: “The save button does nothing.”"));
        assert!(md.contains("🚩 Bug"));
        assert!(!md.contains("dark mode"), "the removed note is left out");
        assert!(md.contains(
            "_The reviewer checked these notes after recording: removed 1 note, fixed the wording of 1, set the type of 1._"
        ));
        assert!(dir.join("transcript.md").is_file());

        let reloaded = SessionMetadata::load(&dir.join("session.json")).unwrap();
        assert_eq!(reloaded, saved);
        assert!(reloaded.notes[1].is_removed);
        assert_eq!(reloaded.notes[0].kind, Some(NoteKind::Bug));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_missing_session_is_reported_with_its_path() {
        let err = load_session(Path::new("definitely-not-a-session")).unwrap_err();
        assert!(err.to_string().contains("session.json"), "{err}");
    }

    #[test]
    fn suggests_types_from_the_words() {
        let kind = |text: &str| suggest_kind(text);
        assert_eq!(kind("The save button does nothing."), Some(NoteKind::Bug));
        assert_eq!(kind("The page crashes when I scroll."), Some(NoteKind::Bug));
        assert_eq!(
            kind("It doesn’t work on the second try."),
            Some(NoteKind::Bug)
        );
        assert_eq!(kind("maybe add a dark mode."), Some(NoteKind::Idea));
        assert_eq!(
            kind("It would be nice to export this as PDF."),
            Some(NoteKind::Idea)
        );
        assert_eq!(
            kind("How do I get back to the home screen?"),
            Some(NoteKind::Question)
        );
        assert_eq!(kind("What does this icon mean"), Some(NoteKind::Question));
        assert_eq!(
            kind("This part works really well, I love it."),
            Some(NoteKind::Praise)
        );
    }

    #[test]
    fn suggestions_stay_quiet_when_the_note_is_not_clear() {
        // Too short, narration, and praise that is turned around are left for the reviewer
        assert_eq!(suggest_kind("okay"), None);
        assert_eq!(suggest_kind("   fine  "), None);
        assert_eq!(
            suggest_kind("Okay, now I am opening the settings page."),
            None
        );
        assert_eq!(suggest_kind("This is not great at all."), None);
        assert_eq!(suggest_kind("This isn't nice."), None);
    }

    #[test]
    fn suggestions_match_whole_words() {
        // "bugle" is not "bug", "lagoon" is not "lag", "ideal" is not "idea"
        assert_eq!(
            suggest_kind("The bugle icon sits next to the lagoon photo."),
            None
        );
        assert_eq!(suggest_kind("This is the ideal place for the logo."), None);
        assert_eq!(
            suggest_kind("Several bugs here, all in one form."),
            Some(NoteKind::Bug)
        );
    }

    #[test]
    fn only_untyped_active_notes_get_a_suggestion() {
        let mut meta = fixture();
        let all = suggestions(&meta);
        assert_eq!(all[0].index, 1);
        assert_eq!(all[0].suggested_kind, Some(NoteKind::Bug));
        assert_eq!(all[1].suggested_kind, Some(NoteKind::Idea));
        assert_eq!(all[0].kind, None);
        assert_eq!(all[0].kind_source, None);

        meta.notes[0].kind = Some(NoteKind::Question);
        meta.notes[0].kind_source = Some(NoteKindSource::Reviewer);
        meta.notes[1].is_removed = true;
        meta.notes[1].edited_text = Some("Wonderful, this works great.".into());
        let after = suggestions(&meta);
        assert_eq!(
            after[0].suggested_kind, None,
            "the reviewer's type is never overruled"
        );
        assert_eq!(after[0].kind, Some(NoteKind::Question));
        assert_eq!(after[0].kind_source, Some(NoteKindSource::Reviewer));
        assert_eq!(after[1].suggested_kind, None, "removed notes are skipped");
        assert_eq!(after[1].text, "Wonderful, this works great.");
        assert!(after[1].removed);
    }
}
