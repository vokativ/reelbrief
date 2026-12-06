pub mod capture;
pub mod deps;
pub mod diff;
pub mod logs;
pub mod report;
pub mod whisper;

use crate::diff::{select_best_before_candidate, stitch_before_after, DiffError, Sensitivity};
use crate::logs::{
    parse_log_file, slice_logs_for_moment, DeviceLogPlatform, LogError, DEFAULT_MAX_LOG_LINES,
};
use crate::report::{
    agent_prompt, format_timestamp, write_session_report, FeedbackMoment, ReportError,
    ScreenshotInfo, SessionReport,
};
use crate::whisper::{
    coalesce_segments, transcribe_wav, HardwareBackend, WhisperConfig, WhisperError,
};
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};
use thiserror::Error;

const CANDIDATE_OFFSETS_SEC: &[f64] = &[6.0, 3.0, 1.0];

#[derive(Debug, Error)]
pub enum CoreError {
    #[error("input video not found: {0}")]
    VideoNotFound(PathBuf),
    #[error("ffmpeg failed: {0}")]
    FfmpegFailed(String),
    #[error(transparent)]
    Whisper(#[from] WhisperError),
    #[error(transparent)]
    Diff(#[from] DiffError),
    #[error(transparent)]
    Logs(#[from] LogError),
    #[error(transparent)]
    Report(#[from] ReportError),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
}

#[derive(Debug, Clone)]
pub struct ProcessConfig {
    pub video_path: PathBuf,
    pub project_dir: PathBuf,
    pub separate_audio_path: Option<PathBuf>,
    pub device_log_path: Option<PathBuf>,
    pub device_log_platform: Option<DeviceLogPlatform>,
    pub recording_start_epoch: Option<f64>,
    pub source_label: String,
    pub sensitivity: Sensitivity,
    pub keep_video: bool,
    pub whisper: WhisperConfig,
}

impl ProcessConfig {
    pub fn new(video_path: PathBuf, project_dir: PathBuf) -> Self {
        Self {
            video_path,
            project_dir,
            separate_audio_path: None,
            device_log_path: None,
            device_log_platform: None,
            recording_start_epoch: None,
            source_label: "Desktop".to_string(),
            sensitivity: Sensitivity::Medium,
            keep_video: false,
            whisper: WhisperConfig::default(),
        }
    }
}

#[derive(Debug, Clone)]
pub struct ProcessResult {
    pub session_dir: PathBuf,
    pub feedback_md_path: PathBuf,
    pub moment_count: usize,
    pub whisper_backend: HardwareBackend,
    pub prompt: String,
}

/// Run the full 100% local ReelBrief post-processing pipeline on a recording.
pub fn process_session(config: &ProcessConfig) -> Result<ProcessResult, CoreError> {
    if !config.video_path.is_file() {
        return Err(CoreError::VideoNotFound(config.video_path.clone()));
    }

    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let session_id = format!("session-{nonce}");

    let work_dir = env::temp_dir().join(format!("reelbrief-work-{nonce}"));
    fs::create_dir_all(&work_dir)?;

    let result = run_pipeline(config, &session_id, &work_dir);
    let _ = fs::remove_dir_all(&work_dir);
    result
}

fn run_pipeline(
    config: &ProcessConfig,
    session_id: &str,
    work_dir: &Path,
) -> Result<ProcessResult, CoreError> {
    let audio_source = config
        .separate_audio_path
        .as_deref()
        .unwrap_or(&config.video_path);
    let wav_path = work_dir.join("audio_16k.wav");
    extract_wav_16k(audio_source, &wav_path)?;

    let duration_sec = probe_duration_sec(&config.video_path).unwrap_or(0.0);
    let segments = transcribe_wav(&wav_path, &config.whisper)?;
    let coalesced = coalesce_segments(&segments, 1.8, 18.0);

    let log_entries = if let Some(log_path) = &config.device_log_path {
        let (_platform, entries) = parse_log_file(
            log_path,
            config.device_log_platform,
            config.recording_start_epoch,
        )?;
        entries
    } else {
        Vec::new()
    };

    let feedback_root = config.project_dir.join("feedback");
    let session_dir = feedback_root.join(session_id);
    let screenshots_dir = session_dir.join("screenshots");
    fs::create_dir_all(&screenshots_dir)?;

    let mut moments = Vec::with_capacity(coalesced.len());

    for (idx, item) in coalesced.iter().enumerate() {
        let moment_index = idx + 1;
        let anchor_sec = clamp_timestamp(item.end_sec, duration_sec);
        let after_tmp = work_dir.join(format!("m{moment_index:02}_after.png"));

        let screenshot = if extract_frame(&config.video_path, anchor_sec, &after_tmp).is_ok() {
            let mut candidates: Vec<(f64, PathBuf)> = Vec::new();
            for offset in CANDIDATE_OFFSETS_SEC {
                let candidate_ts = (anchor_sec - offset).max(0.0);
                if (anchor_sec - candidate_ts).abs() < 0.25 {
                    continue;
                }
                let candidate_path =
                    work_dir.join(format!("m{moment_index:02}_before_{}.png", *offset as u32));
                if extract_frame(&config.video_path, candidate_ts, &candidate_path).is_ok() {
                    candidates.push((candidate_ts, candidate_path));
                }
            }

            let ts_slug = format_timestamp(anchor_sec).replace(':', "-");
            if let Some((before_ts, before_path, metrics)) =
                select_best_before_candidate(&candidates, &after_tmp, config.sensitivity)?
            {
                let filename = format!("{moment_index:02}_{ts_slug}_before_after.png");
                let out_path = screenshots_dir.join(&filename);
                let before_label = format!("BEFORE {}", format_timestamp(before_ts));
                let after_label = format!("AFTER {}", format_timestamp(anchor_sec));
                stitch_before_after(
                    &before_path,
                    &after_tmp,
                    &before_label,
                    &after_label,
                    &out_path,
                )?;
                Some(ScreenshotInfo {
                    relative_path: format!("screenshots/{filename}"),
                    is_before_after: true,
                    before_sec: Some(before_ts),
                    after_sec: anchor_sec,
                    diff_metrics: Some(metrics),
                })
            } else {
                let filename = format!("{moment_index:02}_{ts_slug}.png");
                let out_path = screenshots_dir.join(&filename);
                fs::copy(&after_tmp, &out_path)?;
                Some(ScreenshotInfo {
                    relative_path: format!("screenshots/{filename}"),
                    is_before_after: false,
                    before_sec: None,
                    after_sec: anchor_sec,
                    diff_metrics: None,
                })
            }
        } else {
            None
        };

        let log_snippet = if log_entries.is_empty() {
            Vec::new()
        } else {
            slice_logs_for_moment(&log_entries, anchor_sec, DEFAULT_MAX_LOG_LINES)
        };

        moments.push(FeedbackMoment {
            index: moment_index,
            start_sec: item.start_sec,
            end_sec: item.end_sec,
            text: item.text.clone(),
            screenshot,
            log_snippet,
        });
    }

    let report_duration = if duration_sec > 0.0 {
        duration_sec
    } else {
        segments.last().map(|s| s.end_sec).unwrap_or(0.0)
    };

    let has_logs = moments.iter().any(|m| !m.log_snippet.is_empty());
    let report = SessionReport {
        session_id: session_id.to_string(),
        source_label: config.source_label.clone(),
        duration_sec: report_duration,
        whisper_backend: config.whisper.backend.to_string(),
        moments,
        transcript: segments,
    };

    let written_dir = write_session_report(&config.project_dir, &report)?;

    if config.keep_video {
        let dest_video = written_dir.join("recording.mp4");
        fs::copy(&config.video_path, dest_video)?;
    }

    let feedback_md_path = written_dir.join("FEEDBACK.md");
    Ok(ProcessResult {
        session_dir: written_dir,
        feedback_md_path,
        moment_count: report.moments.len(),
        whisper_backend: config.whisper.backend,
        prompt: agent_prompt(&config.project_dir, has_logs),
    })
}

fn clamp_timestamp(ts: f64, duration_sec: f64) -> f64 {
    if duration_sec > 0.1 {
        ts.clamp(0.0, (duration_sec - 0.05).max(0.0))
    } else {
        ts.max(0.0)
    }
}

fn extract_wav_16k(input: &Path, output_wav: &Path) -> Result<(), CoreError> {
    let status = Command::new("ffmpeg")
        .args(["-y", "-i"])
        .arg(input)
        .args(["-vn", "-acodec", "pcm_s16le", "-ar", "16000", "-ac", "1"])
        .arg(output_wav)
        .output()
        .map_err(|e| CoreError::FfmpegFailed(format!("could not spawn ffmpeg: {e}")))?;

    if !status.status.success() {
        return Err(CoreError::FfmpegFailed(
            String::from_utf8_lossy(&status.stderr).trim().to_string(),
        ));
    }
    Ok(())
}

fn extract_frame(video: &Path, timestamp_sec: f64, output_png: &Path) -> Result<(), CoreError> {
    let status = Command::new("ffmpeg")
        .args(["-y", "-ss", &format!("{timestamp_sec:.3}"), "-i"])
        .arg(video)
        .args(["-frames:v", "1", "-c:v", "png"])
        .arg(output_png)
        .output()
        .map_err(|e| CoreError::FfmpegFailed(format!("could not spawn ffmpeg: {e}")))?;

    if !status.status.success() {
        return Err(CoreError::FfmpegFailed(
            String::from_utf8_lossy(&status.stderr).trim().to_string(),
        ));
    }
    Ok(())
}

fn probe_duration_sec(video: &Path) -> Option<f64> {
    let output = Command::new("ffprobe")
        .args([
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
        ])
        .arg(video)
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    String::from_utf8_lossy(&output.stdout)
        .trim()
        .parse::<f64>()
        .ok()
}
