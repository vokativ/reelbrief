//! Writes `FEEDBACK.md`, `transcript.md`, `session.json`, `feedback/.gitignore` and `feedback/latest`.
//! Port of `Sources/FeedbackCore/MarkdownReportWriter.swift`.

use crate::models::{
    format_timestamp, FeedbackNote, FeedbackShot, SessionEventKind, SessionMetadata, ShotKind,
    ShotReason,
};
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use thiserror::Error;

/// Above this many pictures the brief and the prompt tell the AI to open them note by note.
pub const MANY_PICTURES: usize = 30;

#[derive(Debug, Error)]
pub enum ReportError {
    #[error("failed to write report file: {0}")]
    Io(#[from] std::io::Error),
    #[error("failed to serialize session.json: {0}")]
    Json(#[from] serde_json::Error),
}

/// Paths of the files written for one session.
#[derive(Debug, Clone, PartialEq)]
pub struct ReportPaths {
    pub feedback_md: PathBuf,
    pub transcript_md: PathBuf,
    pub session_json: PathBuf,
}

// MARK: - FEEDBACK.md

pub fn render_feedback_markdown(metadata: &SessionMetadata) -> String {
    let notes: Vec<&FeedbackNote> = metadata.active_notes().collect();
    let mut lines: Vec<String> = Vec::new();

    lines.push(format!("# Feedback brief — {}", human_date(metadata)));
    lines.push(String::new());
    let mut summary = format!("Recorded {}", format_timestamp(metadata.duration_sec));
    if let Some(source) = metadata.source_label.as_deref().filter(|s| !s.is_empty()) {
        summary.push_str(&format!(" on {source}"));
    }
    summary.push_str(&format!(" · {} note{}", notes.len(), plural(notes.len())));
    let flagged = metadata.flagged_count();
    if flagged > 0 {
        summary.push_str(&format!(" ({flagged} flagged 🚩)"));
    }
    let images = metadata.image_count();
    summary.push_str(&format!(" · {images} image{}", plural(images)));
    lines.push(summary);
    let apps = ordered_unique(notes.iter().filter_map(|n| n.app_name.as_deref()));
    if !apps.is_empty() {
        lines.push(String::new());
        lines.push(format!("Apps on screen: {}", apps.join(", ")));
    }
    if metadata.reviewed_at.is_some() {
        lines.push(String::new());
        lines.push(format!("_{}_", review_summary(metadata)));
    }
    lines.push(String::new());

    lines.push("## For the AI assistant — read this first".into());
    lines.push(String::new());
    lines.push("These are spoken notes from someone walking through an app. Each note has what they said, the clicks just before it, and screenshots of what they saw.".into());
    lines.push(String::new());
    let pictures = metadata.image_count();
    if pictures > MANY_PICTURES {
        lines.push(format!("1. **Look before you code.** Read every note. This brief has {pictures} pictures (files in `screenshots/`): open each note's pictures when you work on that note, not all at once."));
    } else {
        lines.push("1. **Look before you code.** Read every note and open its images (files in `screenshots/`).".into());
    }
    lines.push("2. **Make an issue list first.** Turn the notes into numbered issues: short title, where in the app, what happened vs. what they expected, steps to reproduce (use **Steps**), and a severity guess (say it is a guess). One problem per issue. Skip narration; list ideas separately from bugs.".into());
    lines.push("3. **Ask before fixing** when a note is unclear — quote it.".into());
    lines.push("4. **Then fix one issue at a time**, starting with 🚩 flagged notes (the reviewer explicitly pointed at those).".into());
    lines.push(String::new());
    lines.push("Reading the images: `-before` / `-after` are the screen right before and after something changed. *(zoomed)* images are cropped to the area that changed, and the `-context` image shows the whole screen with that area outlined in red. A red ring marks where the reviewer clicked. Times are `MM:SS` from the start of the recording.".into());
    lines.push(String::new());

    if notes.is_empty() {
        lines.push("---".into());
        lines.push(String::new());
        lines.push(
            "_No spoken feedback or flags were found in this recording. Was the microphone on?_"
                .into(),
        );
        lines.push(String::new());
        return lines.join("\n");
    }

    lines.push("## Notes at a glance".into());
    lines.push(String::new());
    if notes.iter().any(|n| n.is_kind_suggested()) {
        lines.push("**About the Type column:** a plain type (e.g. `Bug`) was set by the reviewer — trust it. A type marked *(suggested)* is a quick automatic guess that only read the transcript, not the screenshots — use it as a weak hint; the reviewer's words and the images win.".into());
        lines.push(String::new());
    }
    lines.push("| # | Time | Type | What they said |".into());
    lines.push("|---|---|---|---|".into());
    for note in &notes {
        let mut kind = note
            .kind
            .map(|k| {
                if note.is_kind_suggested() {
                    format!("{} *(suggested)*", k.display_name())
                } else {
                    k.display_name().to_string()
                }
            })
            .unwrap_or_default();
        if note.is_flagged {
            kind = if kind.is_empty() {
                "🚩".into()
            } else {
                format!("🚩 {kind}")
            };
        }
        lines.push(format!(
            "| {} | {} | {} | {} |",
            note.index,
            format_timestamp(note.start_sec),
            kind,
            escape_table(&shorten(note_text(note), 110))
        ));
    }
    lines.push(String::new());

    for note in &notes {
        lines.push("---".into());
        lines.push(String::new());
        lines.extend(render_note(note));
    }

    lines.push("---".into());
    lines.push(String::new());
    lines.push("Full transcript: [transcript.md](transcript.md) · Structured data: [session.json](session.json)".into());
    lines.push(String::new());
    lines.join("\n")
}

fn render_note(note: &FeedbackNote) -> Vec<String> {
    let mut lines = Vec::new();
    let mut heading = format!(
        "## Note {} · {}",
        note.index,
        format_timestamp(note.start_sec)
    );
    if note.end_sec - note.start_sec >= 1.0 {
        heading.push_str(&format!("–{}", format_timestamp(note.end_sec)));
    }
    if note.is_flagged {
        heading.push_str(" · 🚩 Flagged");
    }
    if let Some(kind) = note.kind {
        if note.is_kind_suggested() {
            heading.push_str(&format!(" · {} (suggested)", kind.display_name()));
        } else {
            heading.push_str(&format!(" · {}", kind.display_name()));
        }
    }
    lines.push(heading);
    lines.push(String::new());

    let display = note.display_text();
    if display.is_empty() {
        lines.push("_Flagged without a spoken comment — look at the screenshot._".into());
    } else {
        lines.push(format!("> {display}"));
        if note.edited_text.is_some()
            && note.edited_text.as_deref() != Some(note.text.as_str())
            && !note.text.is_empty()
        {
            lines.push(String::new());
            lines.push(format!(
                "<sub>Originally transcribed as: “{}”</sub>",
                note.text
            ));
        }
    }
    lines.push(String::new());

    if let Some(app) = note.app_name.as_deref() {
        match note.window_title.as_deref() {
            Some(title) if !title.is_empty() && title != app => {
                lines.push(format!("**Where:** {app} — “{title}”"));
            }
            _ => lines.push(format!("**Where:** {app}")),
        }
        lines.push(String::new());
    }

    let steps: Vec<_> = note
        .steps
        .iter()
        .filter(|s| s.kind != SessionEventKind::Flag)
        .collect();
    if !steps.is_empty() {
        lines.push("**Steps (recorded clicks):**".into());
        lines.push(String::new());
        for (i, step) in steps.iter().enumerate() {
            lines.push(format!(
                "{}. `{}` {}",
                i + 1,
                format_timestamp(step.time_sec),
                step.step_description()
            ));
        }
        lines.push(String::new());
    }

    if !note.shots.is_empty() {
        lines.push("**Screen:**".into());
        lines.push(String::new());
        for (i, shot) in note.shots.iter().enumerate() {
            let letter = if i < 26 {
                ((b'a' + i as u8) as char).to_string()
            } else {
                i.to_string()
            };
            lines.extend(render_shot(shot, &format!("{}{letter}", note.index)));
        }
    }

    if let Some(logs) = note.log_snippet.as_ref().filter(|l| !l.is_empty()) {
        let anchor = note
            .shots
            .first()
            .map(|s| s.time_sec)
            .unwrap_or(note.start_sec);
        let win_start = format_timestamp((anchor - 8.0).max(0.0));
        let win_end = format_timestamp(anchor + 2.0);
        let errors = logs.iter().filter(|e| e.is_error).count();
        let err_summary = if errors == 1 {
            "1 error".to_string()
        } else {
            format!("{errors} errors")
        };
        lines.push("<details>".into());
        lines.push(format!(
            "<summary>Device logs ({win_start} – {win_end} · {err_summary})</summary>"
        ));
        lines.push(String::new());
        lines.push("```text".into());
        for entry in logs {
            let rel = format_timestamp(entry.relative_sec.max(0.0));
            let marker = if entry.is_error { "!! " } else { "   " };
            lines.push(format!(
                "{marker}[{rel}] [{}] {}: {}",
                entry.level, entry.tag, entry.message
            ));
        }
        lines.push("```".into());
        lines.push("</details>".into());
        lines.push(String::new());
    }
    lines
}

fn render_shot(shot: &FeedbackShot, id: &str) -> Vec<String> {
    let mut lines = Vec::new();
    let at = format_timestamp(shot.time_sec);
    let click_note = match &shot.click {
        None => String::new(),
        Some(click) => match click.element_label.as_deref().filter(|l| !l.is_empty()) {
            Some(label) => format!(" Red ring = clicked {label}."),
            None => " Red ring = where they clicked.".to_string(),
        },
    };

    match shot.kind {
        ShotKind::Still => {
            let what = match shot.reason {
                ShotReason::Flag => format!("Screen when they flagged it ({at})."),
                ShotReason::Click => format!("Screen at {at}, right after a click."),
                _ if shot.reuses_earlier_image => {
                    format!("Screen at {at} (unchanged — same image as before).")
                }
                _ => format!("Screen while they were talking ({at})."),
            };
            lines.push(format!("- **{id}** — {what}{click_note}"));
            lines.push(String::new());
            lines.push(format!("  ![{id} screen {at}]({})", shot.image_path));
            lines.push(String::new());
        }
        ShotKind::Change | ShotKind::Transient => {
            let before = format_timestamp(shot.before_time_sec.unwrap_or(shot.time_sec));
            let span = if before == at {
                format!("at {at}")
            } else {
                format!("{before} → {at}")
            };
            let mut what = if shot.kind == ShotKind::Transient {
                format!("Something appeared briefly at {at}, then went away.")
            } else if shot.reason == ShotReason::Click {
                format!("Screen changed after a click ({span}).")
            } else if shot.reason == ShotReason::Flag {
                format!("Screen changed just before they flagged it ({span}).")
            } else {
                format!("Screen changed ({span}).")
            };
            if shot.is_zoomed_crop {
                what.push_str(" Zoomed in on the change.");
            }
            lines.push(format!("- **{id}** — {what}{click_note}"));
            lines.push(String::new());
            if let Some(before_path) = &shot.before_image_path {
                lines.push(format!("  Before: ![{id} before {before}]({before_path})"));
                lines.push(String::new());
            }
            let after_word = if shot.kind == ShotKind::Transient {
                "Briefly shown"
            } else {
                "After"
            };
            lines.push(format!(
                "  {after_word}: ![{id} after {at}]({})",
                shot.image_path
            ));
            lines.push(String::new());
            if let Some(context) = &shot.context_image_path {
                lines.push(format!(
                    "  Whole screen: ![{id} whole screen {at}]({context})"
                ));
                lines.push(String::new());
            }
        }
    }
    lines
}

// MARK: - transcript.md

pub fn render_transcript_markdown(metadata: &SessionMetadata) -> String {
    let mut lines: Vec<String> = Vec::new();
    lines.push(format!("# Transcript — {}", human_date(metadata)));
    lines.push(String::new());
    lines.push(format!(
        "Duration {}",
        format_timestamp(metadata.duration_sec)
    ));
    if let Some(engine) = &metadata.transcription_engine {
        let language = metadata
            .transcription_language
            .as_ref()
            .map(|l| format!(" ({l})"))
            .unwrap_or_default();
        lines.push(format!("· Transcribed with {engine}{language}"));
    }
    lines.push(String::new());

    let flags: Vec<_> = metadata
        .events
        .iter()
        .filter(|e| e.kind == SessionEventKind::Flag)
        .collect();
    if metadata.raw_transcript.is_empty() && flags.is_empty() {
        lines.push("_No speech detected._".into());
        lines.push(String::new());
        return lines.join("\n");
    }

    let mut items: Vec<(f64, String)> = metadata
        .raw_transcript
        .iter()
        .map(|seg| {
            (
                seg.start_sec,
                format!("- **[{}]** {}", format_timestamp(seg.start_sec), seg.text),
            )
        })
        .chain(flags.iter().map(|e| {
            (
                e.time_sec,
                format!(
                    "- **[{}]** 🚩 _{}_",
                    format_timestamp(e.time_sec),
                    e.step_description()
                ),
            )
        }))
        .collect();
    items.sort_by(|a, b| a.0.total_cmp(&b.0));
    lines.extend(items.into_iter().map(|(_, line)| line));
    lines.push(String::new());
    lines.join("\n")
}

// MARK: - Writing

/// Writes the session files and `feedback/.gitignore`. It does NOT move `feedback/latest`: that is
/// [`update_latest_link`], called once the whole run (including keeping the recording) has succeeded.
pub fn write_reports(
    metadata: &SessionMetadata,
    session_dir: &Path,
    feedback_root: &Path,
) -> Result<ReportPaths, ReportError> {
    let (feedback_md, transcript_md, session_json) = write_session_files(metadata, session_dir)?;
    ensure_gitignore(feedback_root)?;
    Ok(ReportPaths {
        feedback_md,
        transcript_md,
        session_json,
    })
}

/// Writes `FEEDBACK.md`, `transcript.md` and `session.json` (pretty, sorted keys) into `session_dir`.
pub fn write_session_files(
    metadata: &SessionMetadata,
    session_dir: &Path,
) -> Result<(PathBuf, PathBuf, PathBuf), ReportError> {
    fs::create_dir_all(session_dir)?;
    let feedback_md = session_dir.join("FEEDBACK.md");
    let transcript_md = session_dir.join("transcript.md");
    let session_json = session_dir.join("session.json");

    write_atomically(&feedback_md, render_feedback_markdown(metadata).as_bytes())?;
    write_atomically(
        &transcript_md,
        render_transcript_markdown(metadata).as_bytes(),
    )?;
    // serde_json::Value uses a BTreeMap, so converting first gives sorted keys like the Swift encoder
    let value = serde_json::to_value(metadata)?;
    write_atomically(
        &session_json,
        serde_json::to_string_pretty(&value)?.as_bytes(),
    )?;
    Ok((feedback_md, transcript_md, session_json))
}

/// Applies review edits: saves `metadata` (stamped with `reviewedAt`) and rewrites FEEDBACK.md and
/// transcript.md. Images of removed notes stay on disk, because Restore only flips `isRemoved`; deleting
/// them would leave dead image links after a later Restore + Save (and notes can share one image).
pub fn save_reviewed_session(
    metadata: &SessionMetadata,
    session_dir: &Path,
) -> Result<SessionMetadata, ReportError> {
    let mut updated = metadata.clone();
    updated.reviewed_at = Some(now_iso8601());
    write_session_files(&updated, session_dir)?;
    Ok(updated)
}

/// Says what the review actually changed, so the AI doesn't assume types were set when they weren't.
fn review_summary(metadata: &SessionMetadata) -> String {
    let removed = metadata.notes.iter().filter(|n| n.is_removed).count();
    let edited = metadata
        .active_notes()
        .filter(|n| n.edited_text.as_deref().is_some_and(|e| e != n.text))
        .count();
    let typed = metadata
        .active_notes()
        .filter(|n| n.kind.is_some() && !n.is_kind_suggested())
        .count();
    let mut parts: Vec<String> = Vec::new();
    if removed > 0 {
        parts.push(format!("removed {removed} note{}", plural(removed)));
    }
    if edited > 0 {
        parts.push(format!("fixed the wording of {edited}"));
    }
    if typed > 0 {
        parts.push(format!("set the type of {typed}"));
    }
    if parts.is_empty() {
        "The reviewer read these notes after recording and left them as they were.".into()
    } else {
        format!(
            "The reviewer checked these notes after recording: {}.",
            parts.join(", ")
        )
    }
}

/// Keeps screenshots and transcripts out of git: writes `feedback/.gitignore` containing `*`.
pub fn ensure_gitignore(feedback_root: &Path) -> Result<(), ReportError> {
    let path = feedback_root.join(".gitignore");
    if path.exists() {
        return Ok(());
    }
    fs::create_dir_all(feedback_root)?;
    write_atomically(
        &path,
        b"# Created by ReelBrief: keeps feedback recordings, screenshots and transcripts out of git.\n*\n",
    )?;
    Ok(())
}

/// Create or update `feedback/latest` across macOS, Linux, and Windows.
/// - Unix: atomic symlink `feedback/latest -> <session_id>` (temp symlink + rename).
/// - Windows: Directory Junction (requires no Admin/Developer Mode), with `LATEST.txt` fallback.
pub fn update_latest_link(
    feedback_root: &Path,
    session_name: &str,
) -> Result<PathBuf, ReportError> {
    let latest_path = feedback_root.join("latest");

    #[cfg(unix)]
    {
        let tmp_link = feedback_root.join(format!(".latest.tmp.{}", unique_suffix()));
        let _ = fs::remove_file(&tmp_link);
        std::os::unix::fs::symlink(session_name, &tmp_link)?;
        if let Err(e) = fs::rename(&tmp_link, &latest_path) {
            let _ = fs::remove_file(&tmp_link);
            return Err(e.into());
        }
    }

    #[cfg(windows)]
    {
        let target = feedback_root.join(session_name);
        if latest_path.exists() || fs::symlink_metadata(&latest_path).is_ok() {
            let _ = junction::delete(&latest_path);
            let _ = fs::remove_dir(&latest_path);
            let _ = fs::remove_file(&latest_path);
        }
        if junction::create(&target, &latest_path).is_err() {
            fs::write(
                feedback_root.join("LATEST.txt"),
                format!("{session_name}\n"),
            )?;
        }
    }

    #[cfg(not(any(unix, windows)))]
    {
        fs::write(
            feedback_root.join("LATEST.txt"),
            format!("{session_name}\n"),
        )?;
    }

    Ok(latest_path)
}

// MARK: - Helpers

fn write_atomically(path: &Path, contents: &[u8]) -> std::io::Result<()> {
    let file_name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    let tmp = path.with_file_name(format!(".{file_name}.tmp.{}", unique_suffix()));
    fs::write(&tmp, contents)?;
    if let Err(e) = fs::rename(&tmp, path) {
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    Ok(())
}

fn unique_suffix() -> String {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("{}-{nanos}", std::process::id())
}

pub(crate) fn now_iso8601() -> String {
    chrono::Local::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true)
}

fn plural(n: usize) -> &'static str {
    if n == 1 {
        ""
    } else {
        "s"
    }
}

fn note_text(note: &FeedbackNote) -> &str {
    let text = note.display_text();
    if text.is_empty() {
        "(flagged, no comment)"
    } else {
        text
    }
}

fn shorten(text: &str, max: usize) -> String {
    if text.chars().count() <= max {
        return text.to_string();
    }
    let cut: String = text.chars().take(max).collect();
    match cut.rfind(' ') {
        Some(space) => format!("{}…", &cut[..space]),
        None => format!("{cut}…"),
    }
}

fn escape_table(text: &str) -> String {
    text.replace('|', "\\|").replace('\n', " ")
}

fn ordered_unique<'a>(items: impl Iterator<Item = &'a str>) -> Vec<&'a str> {
    let mut seen = BTreeSet::new();
    items.filter(|i| seen.insert(*i)).collect()
}

/// `yyyy-MM-dd_HH-mm-ss` session ids read as `yyyy-MM-dd HH:mm`.
fn human_date(metadata: &SessionMetadata) -> String {
    let parts: Vec<&str> = metadata.session_id.split('_').collect();
    if parts.len() != 2 {
        return metadata.session_id.clone();
    }
    let time: String = parts[1].replace('-', ":").chars().take(5).collect();
    format!("{} {time}", parts[0])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::logs::DeviceLogEntry;
    use crate::models::{FlagSource, NoteKind, Sensitivity, SessionEvent, TranscriptSegment};

    fn sample_metadata() -> SessionMetadata {
        let mut click = SessionEvent::click(10.5, 640.0, 360.0);
        click.app_name = Some("Safari".into());
        click.window_title = Some("Checkout".into());
        click.element_label = Some("\"Pay\" button".into());

        let mut note1 =
            FeedbackNote::new(1, 12.0, 16.0, "Checkout spins forever after tapping pay.");
        note1.is_flagged = true;
        note1.flag_times_sec = vec![15.0];
        note1.steps = vec![click.clone()];
        note1.app_name = Some("Safari".into());
        note1.window_title = Some("Checkout".into());
        note1.kind = Some(NoteKind::Bug);
        let mut change = FeedbackShot::new(
            ShotKind::Change,
            ShotReason::Click,
            11.0,
            "screenshots/01a-after.png",
        );
        change.before_time_sec = Some(10.25);
        change.before_image_path = Some("screenshots/01a-before.png".into());
        change.context_image_path = Some("screenshots/01a-context.png".into());
        change.is_zoomed_crop = true;
        change.click = Some(click.clone());
        let mut flag_still = FeedbackShot::new(
            ShotKind::Still,
            ShotReason::Flag,
            15.0,
            "screenshots/01b.png",
        );
        flag_still.click = None;
        note1.shots = vec![change, flag_still];
        note1.log_snippet = Some(vec![DeviceLogEntry {
            timestamp_epoch: 1_700_000_014.0,
            relative_sec: 14.0,
            level: "ERROR".into(),
            tag: "CheckoutAPI".into(),
            message: "HTTP 500 timeout".into(),
            is_error: true,
        }]);

        let mut note2 = FeedbackNote::new(2, 30.0, 30.4, "The | footer is fine.");
        note2.shots = vec![{
            let mut s = FeedbackShot::new(
                ShotKind::Transient,
                ShotReason::ScreenChange,
                31.0,
                "screenshots/02a-after.png",
            );
            s.before_time_sec = Some(30.5);
            s.before_image_path = Some("screenshots/02a-before.png".into());
            s
        }];
        let mut removed = FeedbackNote::new(3, 40.0, 42.0, "noise");
        removed.is_removed = true;
        removed.shots = vec![FeedbackShot::new(
            ShotKind::Still,
            ShotReason::Context,
            40.5,
            "screenshots/03a.png",
        )];

        SessionMetadata {
            schema_version: 2,
            session_id: "2026-12-05_14-03-09".into(),
            created_at: "2026-12-05T14:03:09Z".into(),
            duration_sec: 62.0,
            sensitivity: Sensitivity::Medium,
            notes: vec![note1, note2, removed],
            words: vec![],
            raw_transcript: vec![TranscriptSegment {
                start_sec: 12.0,
                end_sec: 16.0,
                text: "Checkout spins forever after tapping pay.".into(),
            }],
            events: vec![click, SessionEvent::flag(15.0, FlagSource::Voice)],
            source_label: Some("Desktop".into()),
            transcription_engine: Some("whisper.cpp (ggml-base.en.bin)".into()),
            transcription_language: Some("en".into()),
            reviewed_at: None,
        }
    }

    #[test]
    fn renders_issue_first_feedback_markdown() {
        let md = render_feedback_markdown(&sample_metadata());
        assert!(md.starts_with("# Feedback brief — 2026-12-05 14:03\n\nRecorded 01:02 on Desktop · 2 notes (1 flagged 🚩) · 6 images\n"));
        assert!(md.contains("Apps on screen: Safari"));
        let ai = md
            .find("## For the AI assistant — read this first")
            .unwrap();
        let glance = md.find("## Notes at a glance").unwrap();
        assert!(ai < glance);
        assert!(md.contains("| 1 | 00:12 | 🚩 Bug | Checkout spins forever after tapping pay. |"));
        assert!(md.contains("| 2 | 00:30 |  | The \\| footer is fine. |"));
        assert!(md.contains("## Note 1 · 00:12–00:16 · 🚩 Flagged · Bug"));
        assert!(md.contains("## Note 2 · 00:30\n"));
        assert!(md.contains("> Checkout spins forever after tapping pay."));
        assert!(md.contains("**Where:** Safari — “Checkout”"));
        assert!(md.contains("1. `00:10` Clicked \"Pay\" button in Safari — “Checkout”"));
        assert!(md.contains("- **1a** — Screen changed after a click (00:10 → 00:11). Zoomed in on the change. Red ring = clicked \"Pay\" button."));
        assert!(md.contains("  Before: ![1a before 00:10](screenshots/01a-before.png)"));
        assert!(md.contains("  After: ![1a after 00:11](screenshots/01a-after.png)"));
        assert!(
            md.contains("  Whole screen: ![1a whole screen 00:11](screenshots/01a-context.png)")
        );
        assert!(md.contains("- **1b** — Screen when they flagged it (00:15)."));
        assert!(md.contains("- **2a** — Something appeared briefly at 00:31, then went away."));
        assert!(md.contains("  Briefly shown: ![2a after 00:31](screenshots/02a-after.png)"));
        assert!(md.contains("<summary>Device logs (00:03 – 00:13 · 1 error)</summary>"));
        assert!(md.contains("!! [00:14] [ERROR] CheckoutAPI: HTTP 500 timeout"));
        assert!(!md.contains("noise"), "removed notes are left out");
        assert!(md.ends_with("Full transcript: [transcript.md](transcript.md) · Structured data: [session.json](session.json)\n"));
    }

    #[test]
    fn renders_empty_brief_and_edited_text() {
        let mut meta = sample_metadata();
        meta.notes[0].edited_text = Some("Pay button hangs.".into());
        meta.reviewed_at = Some("2026-12-05T15:00:00Z".into());
        let md = render_feedback_markdown(&meta);
        assert!(md.contains("> Pay button hangs.\n\n<sub>Originally transcribed as: “Checkout spins forever after tapping pay.”</sub>"));
        assert!(md.contains("_The reviewer checked these notes after recording"));

        meta.notes.clear();
        let md = render_feedback_markdown(&meta);
        assert!(md.contains(
            "_No spoken feedback or flags were found in this recording. Was the microphone on?_"
        ));
        assert!(!md.contains("Notes at a glance"));
    }

    #[test]
    fn renders_transcript_with_flags() {
        let md = render_transcript_markdown(&sample_metadata());
        assert!(md.starts_with("# Transcript — 2026-12-05 14:03\n\nDuration 01:02\n· Transcribed with whisper.cpp (ggml-base.en.bin) (en)\n\n"));
        assert!(md.contains("- **[00:12]** Checkout spins forever after tapping pay.\n- **[00:15]** 🚩 _Said “flag this”_"));
    }

    #[test]
    fn shortens_on_word_boundary() {
        assert_eq!(shorten("hello brave new world", 13), "hello brave…");
        assert_eq!(shorten("short", 10), "short");
    }

    fn temp_project(name: &str) -> PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("reelbrief-report-{name}-{nanos}"));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn writes_session_files_and_gitignore_and_latest_moves_only_when_asked() {
        let project = temp_project("write");
        let root = project.join("feedback");
        let meta = sample_metadata();
        let session_dir = root.join(&meta.session_id);
        let paths = write_reports(&meta, &session_dir, &root).unwrap();
        assert!(paths.feedback_md.is_file());
        assert!(paths.transcript_md.is_file());
        let json = fs::read_to_string(&paths.session_json).unwrap();
        assert!(json.contains("\"schemaVersion\": 2"));
        assert!(json.contains("\"isZoomedCrop\": true"));
        assert!(
            json.find("\"createdAt\"").unwrap() < json.find("\"durationSec\"").unwrap(),
            "sorted keys"
        );
        let reloaded = SessionMetadata::load(&paths.session_json).unwrap();
        assert_eq!(reloaded, meta);

        let gitignore = fs::read_to_string(root.join(".gitignore")).unwrap();
        assert!(gitignore.lines().any(|l| l == "*"));
        assert!(
            fs::symlink_metadata(root.join("latest")).is_err(),
            "writing the reports alone does not touch `latest`"
        );
        update_latest_link(&root, &meta.session_id).unwrap();
        assert!(root.join("latest").join("FEEDBACK.md").is_file());

        // A second session leaves the link alone until it is moved
        let mut second = meta.clone();
        second.session_id = "2026-12-05_15-00-00".into();
        write_reports(&second, &root.join(&second.session_id), &root).unwrap();
        assert!(root.join("latest").join("FEEDBACK.md").is_file());
        #[cfg(unix)]
        assert_eq!(
            fs::read_link(root.join("latest")).unwrap(),
            PathBuf::from(&meta.session_id)
        );
        update_latest_link(&root, &second.session_id).unwrap();
        #[cfg(unix)]
        assert_eq!(
            fs::read_link(root.join("latest")).unwrap(),
            PathBuf::from("2026-12-05_15-00-00")
        );
        let _ = fs::remove_dir_all(&project);
    }

    #[test]
    fn existing_gitignore_is_left_alone() {
        let project = temp_project("gitignore");
        fs::write(project.join(".gitignore"), "custom\n").unwrap();
        ensure_gitignore(&project).unwrap();
        assert_eq!(
            fs::read_to_string(project.join(".gitignore")).unwrap(),
            "custom\n"
        );
        let _ = fs::remove_dir_all(&project);
    }

    #[test]
    fn review_save_keeps_images_so_restore_still_works() {
        let project = temp_project("review");
        let meta = sample_metadata();
        let shots_dir = project.join("screenshots");
        fs::create_dir_all(&shots_dir).unwrap();
        for name in ["01a-after.png", "01b.png", "03a.png"] {
            fs::write(shots_dir.join(name), b"png").unwrap();
        }
        let updated = save_reviewed_session(&meta, &project).unwrap();
        assert!(updated.reviewed_at.is_some());
        assert!(
            shots_dir.join("03a.png").is_file(),
            "the image of a removed note stays for a later Restore"
        );
        let md = fs::read_to_string(project.join("FEEDBACK.md")).unwrap();
        assert!(md.contains("_The reviewer checked these notes after recording: removed 1 note, set the type of 1._"));
        let _ = fs::remove_dir_all(&project);
    }

    #[test]
    fn review_summary_says_when_nothing_changed() {
        let mut meta = sample_metadata();
        meta.notes[0].kind = None;
        meta.notes[2].is_removed = false;
        meta.reviewed_at = Some("2026-12-05T15:00:00Z".into());
        let md = render_feedback_markdown(&meta);
        assert!(md.contains(
            "_The reviewer read these notes after recording and left them as they were._"
        ));
    }

    #[test]
    fn suggested_types_are_marked_and_explained() {
        let mut meta = sample_metadata();
        meta.notes[0].kind_source = Some(crate::models::NoteKindSource::Model);
        meta.reviewed_at = Some("2026-12-05T15:00:00Z".into());
        let md = render_feedback_markdown(&meta);
        assert!(md.contains("**About the Type column:**"));
        assert!(md.contains("| 1 | 00:12 | 🚩 Bug *(suggested)* |"));
        assert!(md.contains("## Note 1 · 00:12–00:16 · 🚩 Flagged · Bug (suggested)"));
        // A suggestion does not count as a type the reviewer set
        assert!(md.contains("_The reviewer checked these notes after recording: removed 1 note._"));

        meta.notes[0].kind_source = Some(crate::models::NoteKindSource::Reviewer);
        let md = render_feedback_markdown(&meta);
        assert!(!md.contains("About the Type column"));
        assert!(md.contains("| 1 | 00:12 | 🚩 Bug |"));
    }
}
