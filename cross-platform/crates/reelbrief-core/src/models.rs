//! Data model shared by the pipeline and written to `session.json` (schema version 2).
//!
//! Field names are serialized in camelCase so a `session.json` written by the Rust engine has the same
//! shape as one written by the macOS app (`Sources/FeedbackCore/Models.swift`).

use crate::logs::DeviceLogEntry;
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::Path;

pub use crate::diff::Sensitivity;

/// One spoken word (or punctuation-attached token) with its timing in the recording.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TranscriptWord {
    pub start_sec: f64,
    pub end_sec: f64,
    pub text: String,
}

impl TranscriptWord {
    pub fn new(start_sec: f64, end_sec: f64, text: impl Into<String>) -> Self {
        Self {
            start_sec,
            end_sec,
            text: text.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TranscriptSegment {
    pub start_sec: f64,
    pub end_sec: f64,
    pub text: String,
}

// MARK: - Recording events (flags, clicks, app switches)

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SessionEventKind {
    /// The reviewer explicitly marked a moment (hotkey, HUD button, or spoken "flag this").
    Flag,
    /// A mouse click (desktop recordings only).
    Click,
    /// The frontmost app changed (desktop recordings only).
    AppSwitch,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FlagSource {
    Hotkey,
    Button,
    Voice,
}

/// A timestamped event captured while recording. `x`/`y` are in video pixels (top-left origin).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionEvent {
    pub time_sec: f64,
    pub kind: SessionEventKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub flag_source: Option<FlagSource>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub x: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub y: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub button: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub window_title: Option<String>,
    /// Human-readable name of the clicked control (e.g. `"Save" button`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub element_label: Option<String>,
}

impl SessionEvent {
    pub fn new(time_sec: f64, kind: SessionEventKind) -> Self {
        Self {
            time_sec,
            kind,
            flag_source: None,
            x: None,
            y: None,
            button: None,
            app_name: None,
            window_title: None,
            element_label: None,
        }
    }

    pub fn flag(time_sec: f64, source: FlagSource) -> Self {
        let mut e = Self::new(time_sec, SessionEventKind::Flag);
        e.flag_source = Some(source);
        e
    }

    pub fn click(time_sec: f64, x: f64, y: f64) -> Self {
        let mut e = Self::new(time_sec, SessionEventKind::Click);
        e.x = Some(x);
        e.y = Some(y);
        e
    }

    /// Short plain-English description used in the "Steps" list.
    pub fn step_description(&self) -> String {
        match self.kind {
            SessionEventKind::Click => {
                let target = match (&self.element_label, self.x, self.y) {
                    (Some(label), _, _) if !label.is_empty() => label.clone(),
                    (_, Some(x), Some(y)) => {
                        format!("the screen at ({}, {})", x as i64, y as i64)
                    }
                    _ => "the screen".to_string(),
                };
                let verb = if self.button.as_deref() == Some("right") {
                    "Right-clicked"
                } else {
                    "Clicked"
                };
                let mut place = String::new();
                if let Some(app) = self.app_name.as_deref().filter(|a| !a.is_empty()) {
                    match self.window_title.as_deref() {
                        Some(title) if !title.is_empty() && title != app => {
                            place = format!(" in {app} — “{title}”");
                        }
                        _ => place = format!(" in {app}"),
                    }
                }
                format!("{verb} {target}{place}")
            }
            SessionEventKind::AppSwitch => format!(
                "Switched to {}",
                self.app_name.as_deref().unwrap_or("another app")
            ),
            SessionEventKind::Flag => match self.flag_source {
                Some(FlagSource::Voice) => "Said “flag this”".to_string(),
                Some(FlagSource::Button) => "Pressed the Flag button".to_string(),
                _ => "Pressed the Flag shortcut".to_string(),
            },
        }
    }
}

/// The `events.json` file a recorder writes next to a recording.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RecordingEventLog {
    #[serde(default = "default_version")]
    pub version: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_width: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_height: Option<i64>,
    /// True when "name what I click" (Accessibility) was on for this recording.
    #[serde(default)]
    pub accessibility_labels: bool,
    #[serde(default)]
    pub events: Vec<SessionEvent>,
}

fn default_version() -> i64 {
    1
}

impl Default for RecordingEventLog {
    fn default() -> Self {
        Self {
            version: 1,
            video_width: None,
            video_height: None,
            accessibility_labels: false,
            events: Vec::new(),
        }
    }
}

impl RecordingEventLog {
    pub fn parse(json: &str) -> Result<Self, serde_json::Error> {
        serde_json::from_str(json)
    }

    pub fn load(path: &Path) -> Result<Self, std::io::Error> {
        let raw = fs::read_to_string(path)?;
        Self::parse(&raw).map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))
    }
}

// MARK: - Notes & shots (the brief)

/// What kind of feedback a note is. Set by the reviewer after recording (None = not set).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum NoteKind {
    Bug,
    Idea,
    Question,
    Praise,
}

impl NoteKind {
    pub fn display_name(self) -> &'static str {
        match self {
            Self::Bug => "Bug",
            Self::Idea => "Idea",
            Self::Question => "Question",
            Self::Praise => "Works well",
        }
    }
}

/// Who decided a note's type. The brief tells the AI assistant to trust the reviewer and treat
/// automatic suggestions as hints.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum NoteKindSource {
    /// Set by the person reviewing the notes.
    Reviewer,
    /// Guessed automatically from the note's words alone (no screenshots).
    Model,
}

/// A normalized rectangle (0...1, top-left origin) inside a video frame.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct NormalizedRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl NormalizedRect {
    pub const FULL: Self = Self {
        x: 0.0,
        y: 0.0,
        width: 1.0,
        height: 1.0,
    };

    pub fn new(x: f64, y: f64, width: f64, height: f64) -> Self {
        Self {
            x,
            y,
            width,
            height,
        }
    }

    pub fn area(&self) -> f64 {
        self.width * self.height
    }

    pub fn union(&self, other: &Self) -> Self {
        let min_x = self.x.min(other.x);
        let min_y = self.y.min(other.y);
        let max_x = (self.x + self.width).max(other.x + other.width);
        let max_y = (self.y + self.height).max(other.y + other.height);
        Self::new(min_x, min_y, max_x - min_x, max_y - min_y)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ShotKind {
    /// One still frame of the screen.
    Still,
    /// The screen changed: separate BEFORE and AFTER images.
    Change,
    /// Something appeared briefly and went away again (toast, flash, popup).
    Transient,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ShotReason {
    Flag,
    Click,
    ScreenChange,
    Context,
}

/// One image (or before/after pair) attached to a note.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FeedbackShot {
    pub kind: ShotKind,
    pub reason: ShotReason,
    pub time_sec: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub before_time_sec: Option<f64>,
    /// Relative path to the main image (the AFTER image for a change).
    pub image_path: String,
    /// Relative path to the BEFORE image for change / transient shots.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub before_image_path: Option<String>,
    /// Full-screen image with the changed area outlined (only when the main images are zoomed crops).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub context_image_path: Option<String>,
    /// True when the main/before images are zoomed into the area that changed.
    #[serde(default)]
    pub is_zoomed_crop: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub changed_region: Option<NormalizedRect>,
    /// The click that happened right before this shot (drawn as a red ring).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub click: Option<SessionEvent>,
    /// True when the screen was unchanged and the image from an earlier note is reused.
    #[serde(default)]
    pub reuses_earlier_image: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub diff_score: Option<f64>,
}

impl FeedbackShot {
    pub fn new(
        kind: ShotKind,
        reason: ShotReason,
        time_sec: f64,
        image_path: impl Into<String>,
    ) -> Self {
        Self {
            kind,
            reason,
            time_sec,
            before_time_sec: None,
            image_path: image_path.into(),
            before_image_path: None,
            context_image_path: None,
            is_zoomed_crop: false,
            changed_region: None,
            click: None,
            reuses_earlier_image: false,
            diff_score: None,
        }
    }

    pub fn image_paths(&self) -> Vec<&str> {
        [
            self.before_image_path.as_deref(),
            Some(self.image_path.as_str()),
            self.context_image_path.as_deref(),
        ]
        .into_iter()
        .flatten()
        .collect()
    }
}

/// One thought the reviewer spoke (or flagged), with the screens and steps that go with it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FeedbackNote {
    pub index: usize,
    pub start_sec: f64,
    pub end_sec: f64,
    /// What the reviewer said (transcribed).
    pub text: String,
    #[serde(default)]
    pub is_flagged: bool,
    #[serde(default)]
    pub flag_times_sec: Vec<f64>,
    /// Clicks / app switches leading up to and during this note.
    #[serde(default)]
    pub steps: Vec<SessionEvent>,
    #[serde(default)]
    pub shots: Vec<FeedbackShot>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub window_title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub log_snippet: Option<Vec<DeviceLogEntry>>,
    // Review edits (made after recording)
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<NoteKind>,
    /// Who set `kind` (absent in briefs made before this existed: treated as the reviewer).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind_source: Option<NoteKindSource>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub edited_text: Option<String>,
    #[serde(default)]
    pub is_removed: bool,
}

impl FeedbackNote {
    pub fn new(index: usize, start_sec: f64, end_sec: f64, text: impl Into<String>) -> Self {
        Self {
            index,
            start_sec,
            end_sec,
            text: text.into(),
            is_flagged: false,
            flag_times_sec: Vec::new(),
            steps: Vec::new(),
            shots: Vec::new(),
            app_name: None,
            window_title: None,
            log_snippet: None,
            kind: None,
            kind_source: None,
            edited_text: None,
            is_removed: false,
        }
    }

    /// The text to show: the reviewer's edit if any, otherwise the transcript.
    pub fn display_text(&self) -> &str {
        match self.edited_text.as_deref().map(str::trim) {
            Some(edited) if !edited.is_empty() => edited,
            _ => &self.text,
        }
    }

    /// The type is an automatic guess the reviewer has not confirmed.
    pub fn is_kind_suggested(&self) -> bool {
        self.kind.is_some() && self.kind_source == Some(NoteKindSource::Model)
    }
}

pub const CURRENT_SCHEMA_VERSION: i64 = 2;

fn current_schema_version() -> i64 {
    CURRENT_SCHEMA_VERSION
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionMetadata {
    #[serde(default = "current_schema_version")]
    pub schema_version: i64,
    pub session_id: String,
    pub created_at: String,
    pub duration_sec: f64,
    pub sensitivity: Sensitivity,
    pub notes: Vec<FeedbackNote>,
    #[serde(default)]
    pub words: Vec<TranscriptWord>,
    #[serde(default)]
    pub raw_transcript: Vec<TranscriptSegment>,
    #[serde(default)]
    pub events: Vec<SessionEvent>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub transcription_engine: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub transcription_language: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reviewed_at: Option<String>,
}

impl SessionMetadata {
    /// Notes that were not removed in review.
    pub fn active_notes(&self) -> impl Iterator<Item = &FeedbackNote> {
        self.notes.iter().filter(|n| !n.is_removed)
    }

    /// The same session with every note type removed (the reviewer didn't sort the notes).
    pub fn without_types(&self) -> Self {
        let mut copy = self.clone();
        for note in &mut copy.notes {
            note.kind = None;
            note.kind_source = None;
        }
        copy
    }

    pub fn flagged_count(&self) -> usize {
        self.active_notes().filter(|n| n.is_flagged).count()
    }

    /// Number of distinct image files used by the active notes.
    pub fn image_count(&self) -> usize {
        let mut set = std::collections::BTreeSet::new();
        for note in self.active_notes() {
            for shot in &note.shots {
                for p in shot.image_paths() {
                    set.insert(p);
                }
            }
        }
        set.len()
    }

    pub fn load(path: &Path) -> Result<Self, std::io::Error> {
        let raw = fs::read_to_string(path)?;
        serde_json::from_str(&raw)
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))
    }
}

/// Format seconds as `MM:SS` (clamped at 0, rounded down).
pub fn format_timestamp(seconds: f64) -> String {
    let clamped = if seconds.is_finite() {
        seconds.max(0.0).floor() as u64
    } else {
        0
    };
    format!("{:02}:{:02}", clamped / 60, clamped % 60)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_events_json_with_camel_case_keys() {
        let json = r#"{
            "version": 1, "videoWidth": 2880, "videoHeight": 1800, "accessibilityLabels": true,
            "events": [
                {"timeSec": 1.5, "kind": "click", "x": 100, "y": 200, "button": "left",
                 "appName": "Safari", "windowTitle": "Checkout", "elementLabel": "\"Pay\" button"},
                {"timeSec": 3.0, "kind": "appSwitch", "appName": "Notes"},
                {"timeSec": 4.0, "kind": "flag", "flagSource": "hotkey"}
            ]
        }"#;
        let log = RecordingEventLog::parse(json).unwrap();
        assert_eq!(log.video_width, Some(2880));
        assert_eq!(log.events.len(), 3);
        assert_eq!(log.events[1].kind, SessionEventKind::AppSwitch);
        assert_eq!(
            log.events[0].step_description(),
            "Clicked \"Pay\" button in Safari — “Checkout”"
        );
        assert_eq!(log.events[1].step_description(), "Switched to Notes");
        assert_eq!(
            log.events[2].step_description(),
            "Pressed the Flag shortcut"
        );
    }

    #[test]
    fn click_without_label_uses_coordinates() {
        let mut e = SessionEvent::click(1.0, 12.7, 40.2);
        e.button = Some("right".into());
        assert_eq!(e.step_description(), "Right-clicked the screen at (12, 40)");
    }

    #[test]
    fn formats_mm_ss() {
        assert_eq!(format_timestamp(0.0), "00:00");
        assert_eq!(format_timestamp(65.9), "01:05");
        assert_eq!(format_timestamp(-3.0), "00:00");
    }
}

#[cfg(test)]
mod macos_fixture_tests {
    use super::*;

    /// A `session.json` written by the macOS app (synthetic recording, see `cross-platform/fixtures/`).
    /// If this fails, the two engines no longer read each other's briefs.
    #[test]
    fn reads_a_session_written_by_the_macos_app() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/macos-session.json");
        let json = std::fs::read_to_string(path).unwrap();
        let meta: SessionMetadata = serde_json::from_str(&json).unwrap();
        assert_eq!(meta.notes.len(), 2);
        assert!(meta.notes[0].text.contains("save button"));
        assert!(meta.notes[0].is_flagged);
        assert!(!meta.notes[0].shots.is_empty());
        assert!(!meta.words.is_empty());
        assert!(meta.image_count() > 0);
        // …and writes it back in the same shape
        let again: serde_json::Value = serde_json::to_value(&meta).unwrap();
        let original: serde_json::Value = serde_json::from_str(&json).unwrap();
        for key in original.as_object().unwrap().keys() {
            assert!(again.get(key).is_some(), "Rust drops the field `{key}`");
        }
    }
}
