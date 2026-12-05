use crate::diff::DiffMetrics;
use crate::logs::DeviceLogEntry;
use crate::whisper::TranscriptSegment;
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum ReportError {
    #[error("failed to write report file: {0}")]
    Io(#[from] std::io::Error),
    #[error("failed to serialize session.json: {0}")]
    Json(#[from] serde_json::Error),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ScreenshotInfo {
    pub relative_path: String,
    pub is_before_after: bool,
    pub before_sec: Option<f64>,
    pub after_sec: f64,
    pub diff_metrics: Option<DiffMetrics>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FeedbackMoment {
    pub index: usize,
    pub start_sec: f64,
    pub end_sec: f64,
    pub text: String,
    pub screenshot: Option<ScreenshotInfo>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub log_snippet: Vec<DeviceLogEntry>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionReport {
    pub session_id: String,
    pub source_label: String,
    pub duration_sec: f64,
    pub whisper_backend: String,
    pub moments: Vec<FeedbackMoment>,
    pub transcript: Vec<TranscriptSegment>,
}

/// Format seconds as `MM:SS` (clamped at 0).
pub fn format_timestamp(seconds: f64) -> String {
    let clamped = seconds.max(0.0).floor() as u64;
    let mins = clamped / 60;
    let secs = clamped % 60;
    format!("{mins:02}:{secs:02}")
}

/// Render crisp, Hemingway-style `FEEDBACK.md`.
pub fn render_feedback_markdown(report: &SessionReport) -> String {
    let mut out = String::new();
    out.push_str("# ReelBrief Feedback\n\n");

    let moment_word = if report.moments.len() == 1 {
        "note"
    } else {
        "notes"
    };
    out.push_str(&format!(
        "**Source:** {} · **Length:** {} · **{} {}** · **Engine:** {}\n\n",
        report.source_label,
        format_timestamp(report.duration_sec),
        report.moments.len(),
        moment_word,
        report.whisper_backend
    ));

    let has_logs = report.moments.iter().any(|m| !m.log_snippet.is_empty());
    if has_logs {
        out.push_str(
            "Each item pairs spoken feedback with its screenshot and matching device logs.\n\n",
        );
    } else {
        out.push_str("Each item pairs spoken feedback with its matching screenshot.\n\n");
    }

    if report.moments.is_empty() {
        out.push_str("No spoken notes were found in this recording.\n");
        return out;
    }

    for moment in &report.moments {
        let ts_start = format_timestamp(moment.start_sec);
        let ts_end = format_timestamp(moment.end_sec);
        let heading_ts = if ts_start == ts_end {
            ts_start
        } else {
            format!("{ts_start} – {ts_end}")
        };

        out.push_str(&format!("## {}. {}\n\n", moment.index, heading_ts));
        out.push_str(&format!("> {}\n\n", moment.text.trim()));

        if let Some(shot) = &moment.screenshot {
            let alt = if shot.is_before_after {
                format!(
                    "Before ({}) and After ({}) screenshot",
                    format_timestamp(shot.before_sec.unwrap_or(shot.after_sec)),
                    format_timestamp(shot.after_sec)
                )
            } else {
                format!("Screenshot at {}", format_timestamp(shot.after_sec))
            };
            out.push_str(&format!("![{alt}]({})\n\n", shot.relative_path));
        }

        if !moment.log_snippet.is_empty() {
            let err_count = moment.log_snippet.iter().filter(|e| e.is_error).count();
            let err_label = if err_count == 1 {
                "1 error".to_string()
            } else {
                format!("{err_count} errors")
            };
            let first_ts = format_timestamp(
                moment
                    .log_snippet
                    .first()
                    .map(|e| e.relative_sec)
                    .unwrap_or(moment.start_sec),
            );
            let last_ts = format_timestamp(
                moment
                    .log_snippet
                    .last()
                    .map(|e| e.relative_sec)
                    .unwrap_or(moment.end_sec),
            );

            out.push_str(&format!(
                "<details>\n<summary>Device Logs ({first_ts} – {last_ts} · {err_label})</summary>\n\n```text\n"
            ));
            for entry in &moment.log_snippet {
                let marker = if entry.is_error { "!" } else { " " };
                out.push_str(&format!(
                    "{marker} [{}] {:<5} {}: {}\n",
                    format_timestamp(entry.relative_sec),
                    entry.level,
                    entry.tag,
                    entry.message
                ));
            }
            out.push_str("```\n</details>\n\n");
        }
    }

    out
}

/// Render clean timestamped `transcript.md`.
pub fn render_transcript_markdown(report: &SessionReport) -> String {
    let mut out = String::new();
    out.push_str("# Transcript\n\n");

    if report.transcript.is_empty() {
        out.push_str("No speech detected.\n");
        return out;
    }

    for seg in &report.transcript {
        out.push_str(&format!(
            "- **{}** {}\n",
            format_timestamp(seg.start_sec),
            seg.text.trim()
        ));
    }

    out
}

/// Short, Hemingway-style prompt ready to paste into an AI coding assistant.
pub fn agent_prompt(project_dir: &Path, has_logs: bool) -> String {
    let log_sentence = if has_logs {
        " Check the collapsed device logs under each screenshot for errors."
    } else {
        ""
    };
    format!(
        "Read `{}/feedback/latest/FEEDBACK.md` and inspect its screenshots.{log_sentence} Fix each issue in order. Add `feedback/` to `.gitignore` if it is not already ignored.",
        project_dir.display()
    )
}

/// Write `FEEDBACK.md`, `transcript.md`, `session.json`, and update `feedback/latest`.
/// Returns the path to the created session directory.
pub fn write_session_report(
    project_dir: &Path,
    report: &SessionReport,
) -> Result<PathBuf, ReportError> {
    let feedback_root = project_dir.join("feedback");
    let session_dir = feedback_root.join(&report.session_id);
    fs::create_dir_all(session_dir.join("screenshots"))?;

    let feedback_md = render_feedback_markdown(report);
    fs::write(session_dir.join("FEEDBACK.md"), feedback_md)?;

    let transcript_md = render_transcript_markdown(report);
    fs::write(session_dir.join("transcript.md"), transcript_md)?;

    let session_json = serde_json::to_string_pretty(report)?;
    fs::write(session_dir.join("session.json"), session_json)?;

    update_latest_link(&feedback_root, &report.session_id)?;
    Ok(session_dir)
}

/// Create or update `feedback/latest` across macOS, Linux, and Windows.
/// - Unix: atomic symlink `feedback/latest -> <session_id>`.
/// - Windows: Directory Junction (requires no Admin/Developer Mode), with `LATEST.txt` fallback.
pub fn update_latest_link(feedback_root: &Path, session_id: &str) -> Result<(), ReportError> {
    #[cfg(unix)]
    {
        let latest_path = feedback_root.join("latest");
        let tmp_link = feedback_root.join(".latest.tmp");
        let _ = fs::remove_file(&tmp_link);
        std::os::unix::fs::symlink(session_id, &tmp_link)?;
        fs::rename(&tmp_link, &latest_path)?;
        Ok(())
    }

    #[cfg(windows)]
    {
        let latest_path = feedback_root.join("latest");
        let target = feedback_root.join(session_id);
        if latest_path.exists() || fs::symlink_metadata(&latest_path).is_ok() {
            let _ = junction::delete(&latest_path);
            let _ = fs::remove_dir(&latest_path);
            let _ = fs::remove_file(&latest_path);
        }
        if junction::create(&target, &latest_path).is_err() {
            fs::write(feedback_root.join("LATEST.txt"), format!("{session_id}\n"))?;
        }
        Ok(())
    }

    #[cfg(not(any(unix, windows)))]
    {
        fs::write(feedback_root.join("LATEST.txt"), format!("{session_id}\n"))?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::env;
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn renders_hemingway_markdown_with_collapsible_device_logs() {
        let report = SessionReport {
            session_id: "2026-12-05_14-00-00".to_string(),
            source_label: "Android · Pixel 8".to_string(),
            duration_sec: 42.0,
            whisper_backend: "Vulkan".to_string(),
            moments: vec![FeedbackMoment {
                index: 1,
                start_sec: 12.0,
                end_sec: 16.0,
                text: "Checkout spins forever after tapping pay.".to_string(),
                screenshot: Some(ScreenshotInfo {
                    relative_path: "screenshots/01_00-16_before_after.png".to_string(),
                    is_before_after: true,
                    before_sec: Some(10.0),
                    after_sec: 16.0,
                    diff_metrics: None,
                }),
                log_snippet: vec![DeviceLogEntry {
                    timestamp_epoch: 1_700_000_014.0,
                    relative_sec: 14.0,
                    level: "ERROR".to_string(),
                    tag: "CheckoutAPI".to_string(),
                    message: "HTTP 500 timeout".to_string(),
                    is_error: true,
                }],
            }],
            transcript: vec![TranscriptSegment {
                start_sec: 12.0,
                end_sec: 16.0,
                text: "Checkout spins forever after tapping pay.".to_string(),
            }],
        };

        let md = render_feedback_markdown(&report);
        assert!(md.contains("# ReelBrief Feedback"));
        assert!(md.contains("Android · Pixel 8"));
        assert!(md.contains("## 1. 00:12 – 00:16"));
        assert!(md.contains("screenshots/01_00-16_before_after.png"));
        assert!(md.contains("<summary>Device Logs (00:14 – 00:14 · 1 error)</summary>"));
        assert!(md.contains("! [00:14] ERROR CheckoutAPI: HTTP 500 timeout"));
    }

    #[test]
    fn writes_session_files_and_latest_link() {
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let temp_project = env::temp_dir().join(format!("reelbrief-report-test-{nonce}"));
        fs::create_dir_all(&temp_project).unwrap();

        let report = SessionReport {
            session_id: "session-001".to_string(),
            source_label: "Desktop".to_string(),
            duration_sec: 15.0,
            whisper_backend: "CPU".to_string(),
            moments: Vec::new(),
            transcript: Vec::new(),
        };

        let session_dir = write_session_report(&temp_project, &report).unwrap();
        assert!(session_dir.join("FEEDBACK.md").is_file());
        assert!(session_dir.join("transcript.md").is_file());
        assert!(session_dir.join("session.json").is_file());

        let latest = temp_project.join("feedback").join("latest");
        assert!(latest.join("FEEDBACK.md").is_file());

        let _ = fs::remove_dir_all(&temp_project);
    }
}
