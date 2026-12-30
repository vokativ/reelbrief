//! ReelBrief's cross-platform post-processing engine: turns a screen recording (plus optional
//! `events.json`, microphone track and device logs) into an issue-first feedback brief.
//!
//! Port of the macOS pipeline in `Sources/FeedbackCore` (`SessionProcessor.swift`): words -> notes,
//! one visual scan of the whole video -> screen transitions, a per-note shot plan, separate
//! BEFORE/AFTER images (zoomed when the change is small), and `FEEDBACK.md` / `transcript.md` /
//! `session.json`. Uses `ffmpeg`, `ffprobe` and `whisper-cli` (no Apple frameworks).

pub mod capture;
pub mod deps;
pub mod diff;
pub mod logs;
pub mod media;
pub mod models;
pub mod planner;
pub mod render;
pub mod report;
pub mod review;
pub mod segmenter;
pub mod subtitles;
pub mod timeline;
pub mod whisper;

use crate::diff::{compute_diff, content_bounds, is_visual_change, LumaFrame, Sensitivity};
use crate::logs::{
    parse_log_file, slice_logs_for_moment, DeviceLogPlatform, LogError, DEFAULT_MAX_LOG_LINES,
};
use crate::media::MediaError;
use crate::models::{
    FeedbackShot, FlagSource, RecordingEventLog, SessionEvent, SessionEventKind, SessionMetadata,
    ShotKind, ShotReason, TranscriptSegment, TranscriptWord,
};
use crate::render::{frame_key, FrameSet, Geometry, RenderError};
use crate::report::ReportError;
use crate::timeline::frame_at;
use crate::whisper::{HardwareBackend, WhisperConfig, WhisperError};
use std::collections::HashSet;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum CoreError {
    #[error("input video not found: {0}")]
    VideoNotFound(PathBuf),
    #[error("the separate microphone recording was not found: {0}")]
    AudioNotFound(PathBuf),
    #[error("{0}")]
    Usage(String),
    #[error("could not save the video with your microphone: {0}. Your recording and the microphone file were left where they are")]
    KeepVideo(String),
    #[error("the feedback brief was saved in {session}, but the handoff file {path} could not be written: {reason}")]
    Receipt {
        path: PathBuf,
        session: PathBuf,
        reason: String,
    },
    #[error(transparent)]
    Media(#[from] MediaError),
    #[error(transparent)]
    Whisper(#[from] WhisperError),
    #[error(transparent)]
    Logs(#[from] LogError),
    #[error(transparent)]
    Render(#[from] RenderError),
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
    /// Id of the desktop app's run (see [`validate_job_id`]): written to `<session>/.reelbrief-job` and
    /// into the receipt, which then has `version` 2.
    pub job: Option<String>,
    pub device_log_path: Option<PathBuf>,
    pub device_log_platform: Option<DeviceLogPlatform>,
    pub recording_start_epoch: Option<f64>,
    pub source_label: String,
    pub sensitivity: Sensitivity,
    /// Save the recording as `feedback/<session>/ReelBrief_<session>.<ext>`: moved, or (with
    /// `keep_copy`) copied.
    pub keep_video: bool,
    /// With `keep_video`: copy the recording into the session folder and never move or delete the
    /// original (or, with a separate microphone file, combine into a new file and leave both inputs).
    pub keep_copy: bool,
    /// With `keep_video`: save `ReelBrief_<session>.srt` next to it (default on, like macOS).
    pub write_subtitles: bool,
    pub whisper: WhisperConfig,
    /// Flags, clicks and app switches recorded alongside the video (`events.json`).
    pub event_log: Option<RecordingEventLog>,
    /// Words that help speech recognition (app name, screen names...).
    pub vocabulary_hints: Vec<String>,
}

impl ProcessConfig {
    pub fn new(video_path: PathBuf, project_dir: PathBuf) -> Self {
        Self {
            video_path,
            project_dir,
            separate_audio_path: None,
            job: None,
            device_log_path: None,
            device_log_platform: None,
            recording_start_epoch: None,
            source_label: "Desktop".to_string(),
            sensitivity: Sensitivity::Medium,
            keep_video: false,
            keep_copy: false,
            write_subtitles: true,
            whisper: WhisperConfig::default(),
            event_log: None,
            vocabulary_hints: Vec::new(),
        }
    }
}

/// Progress reported while processing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProcessingStage {
    ReadingRecording,
    Transcribing,
    ScanningVideo,
    AnalyzingFrames { current: usize, total: usize },
    WritingReport,
    CleaningUp,
}

impl ProcessingStage {
    /// Structured 4-step JSON object emitted when `reelbrief-cli --progress-json` is set.
    pub fn to_progress_json(self) -> serde_json::Value {
        let (step, title, detail) = match self {
            Self::ReadingRecording | Self::Transcribing => (
                1,
                "Transcribing voice",
                "Listening locally on this computer...".to_string(),
            ),
            Self::ScanningVideo => (
                2,
                "Scanning recording",
                "Looking for screen changes...".to_string(),
            ),
            Self::AnalyzingFrames { current, total } => (
                3,
                "Capturing screenshots",
                if total > 0 {
                    format!("Note {current} of {total}")
                } else {
                    "Picking key moments...".to_string()
                },
            ),
            Self::WritingReport | Self::CleaningUp => (
                4,
                "Writing your brief",
                "Saving notes & AI prompt...".to_string(),
            ),
        };
        serde_json::json!({
            "step": step,
            "total": 4,
            "title": title,
            "detail": detail,
        })
    }
}

#[derive(Debug, Clone)]
pub struct ProcessResult {
    pub session_dir: PathBuf,
    pub feedback_md_path: PathBuf,
    pub transcript_md_path: PathBuf,
    pub session_json_path: PathBuf,
    /// `feedback/latest`, moved only after the whole run (including keeping the recording) succeeded;
    /// `None` when it could not be moved (the session folder is complete and is the real location).
    pub latest_link: Option<PathBuf>,
    pub screenshots_dir: PathBuf,
    /// Where the recording was kept (only with `keep_video`).
    pub kept_video_path: Option<PathBuf>,
    /// Where the `.srt` subtitle file was written (only with `keep_video` and `write_subtitles`).
    pub subtitle_path: Option<PathBuf>,
    /// Why the `.srt` subtitle file could not be written (non-fatal to the brief itself).
    pub subtitle_error: Option<String>,
    pub metadata: SessionMetadata,
    pub whisper_backend: HardwareBackend,
    pub prompt: String,
}

/// Settings for standalone Video-mode subtitle generation (`reelbrief-cli subtitles`).
#[derive(Debug, Clone)]
pub struct SubtitleConfig {
    pub video_path: PathBuf,
    pub separate_audio_path: Option<PathBuf>,
    pub whisper: WhisperConfig,
}

/// Outcome of [`generate_subtitles`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SubtitleOutcome {
    Written(PathBuf),
    NoSpeech,
    NoMicrophone,
    ToolsMissing { tool: String },
    AlreadyExists(PathBuf),
}

impl SubtitleOutcome {
    /// JSON payload printed by `reelbrief-cli subtitles`.
    pub fn to_json(&self) -> serde_json::Value {
        match self {
            Self::Written(path) => serde_json::json!({
                "version": 1,
                "outcome": "written",
                "path": path.to_string_lossy(),
            }),
            Self::NoSpeech => serde_json::json!({
                "version": 1,
                "outcome": "noSpeech",
            }),
            Self::NoMicrophone => serde_json::json!({
                "version": 1,
                "outcome": "noMicrophone",
            }),
            Self::ToolsMissing { tool } => serde_json::json!({
                "version": 1,
                "outcome": "toolsMissing",
                "tool": tool,
            }),
            Self::AlreadyExists(path) => serde_json::json!({
                "version": 1,
                "outcome": "alreadyExists",
                "path": path.to_string_lossy(),
            }),
        }
    }
}

/// Run the full local ReelBrief post-processing pipeline on a recording.
pub fn process_session(config: &ProcessConfig) -> Result<ProcessResult, CoreError> {
    process_session_with_progress(config, |_| {})
}

/// Same as [`process_session_with_progress`], then (only if everything succeeded) writes the handoff
/// receipt for the desktop app to `receipt`, see [`write_receipt`]. Nothing is written on failure.
pub fn process_session_with_receipt(
    config: &ProcessConfig,
    receipt: Option<&Path>,
    on_progress: impl FnMut(ProcessingStage),
) -> Result<ProcessResult, CoreError> {
    if let Some(receipt) = receipt {
        preflight_receipt(receipt, config).map_err(CoreError::Usage)?;
    }
    // Resolved before the run: `keep_video` may move the input away
    let input = absolute_path(&config.video_path);
    let result = process_session_with_progress(config, on_progress)?;
    if let Some(receipt) = receipt {
        write_receipt(receipt, &input, config.job.as_deref(), &result).map_err(|err| {
            CoreError::Receipt {
                path: receipt.to_path_buf(),
                session: absolute_path(&result.session_dir),
                reason: err.to_string(),
            }
        })?;
    }
    Ok(result)
}

/// Checked before any work: the receipt is never allowed to replace an existing file, least of all
/// the recording or the microphone file it is about.
fn preflight_receipt(receipt: &Path, config: &ProcessConfig) -> Result<(), String> {
    let target = receipt_identity(receipt);
    let same = |other: &Path| target == receipt_identity(other);
    if same(&config.video_path) {
        return Err("--receipt must not be the recording itself".to_string());
    }
    if config.separate_audio_path.as_deref().is_some_and(same) {
        return Err("--receipt must not be the microphone file".to_string());
    }
    if fs::symlink_metadata(receipt).is_ok() {
        return Err(format!(
            "--receipt {} already exists; pick a new file name (nothing is replaced)",
            receipt.display()
        ));
    }
    Ok(())
}

/// The real location of a path whose file may not exist yet: its folder resolved, plus its name.
fn receipt_identity(path: &Path) -> PathBuf {
    if let Ok(real) = fs::canonicalize(path) {
        return real;
    }
    let absolute = absolute_path(path);
    match (
        absolute.parent().map(fs::canonicalize),
        absolute.file_name(),
    ) {
        (Some(Ok(parent)), Some(name)) => parent.join(name),
        _ => absolute,
    }
}

/// A job id: 1 to 64 letters, digits or `-`.
pub fn validate_job_id(job: &str) -> Result<(), String> {
    if (1..=64).contains(&job.len()) && job.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
    {
        Ok(())
    } else {
        Err("--job must be 1 to 64 letters, digits or dashes".to_string())
    }
}

/// Writes the handoff file the desktop app reads once a run has fully succeeded (JSON): `version`
/// (2 with a job, else 1), the absolute `input` video as given, the absolute `session` folder, the
/// `report` (`FEEDBACK.md` in it), the kept `video` (or null), the AI `prompt` and, with a job, its `job`.
/// It is written to a file only this call creates, then published without replacing anything: if a
/// file is already at `receipt` it stays untouched and this fails.
pub fn write_receipt(
    receipt: &Path,
    input: &Path,
    job: Option<&str>,
    result: &ProcessResult,
) -> std::io::Result<()> {
    let text = |path: &Path| -> std::io::Result<String> {
        path.to_str().map(str::to_string).ok_or_else(|| {
            std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                format!("the path {} is not valid text", path.display()),
            )
        })
    };
    let session = absolute_path(&result.session_dir);
    let video = match &result.kept_video_path {
        Some(kept) => serde_json::Value::String(text(&absolute_path(kept))?),
        None => serde_json::Value::Null,
    };
    let mut body = serde_json::json!({
        "version": if job.is_some() { 2 } else { 1 },
        "input": text(input)?,
        "session": text(&session)?,
        "report": text(&session.join("FEEDBACK.md"))?,
        "video": video,
        "prompt": result.prompt,
    });
    if let (Some(job), Some(object)) = (job, body.as_object_mut()) {
        object.insert(
            "job".to_string(),
            serde_json::Value::String(job.to_string()),
        );
    }
    if let (Some(err), Some(object)) = (result.subtitle_error.as_deref(), body.as_object_mut()) {
        object.insert(
            "subtitleError".to_string(),
            serde_json::Value::String(err.to_string()),
        );
    }
    publish_receipt_bytes(receipt, &serde_json::to_vec(&body)?)
}

/// Refuses a `review --receipt` path that already holds a file (nothing is ever replaced), before the
/// review changes anything.
pub fn preflight_review_receipt(receipt: &Path) -> Result<(), String> {
    if fs::symlink_metadata(receipt).is_ok() {
        return Err(format!(
            "--receipt {} already exists; pick a new file name (nothing is replaced)",
            receipt.display()
        ));
    }
    Ok(())
}

/// The prompt for a reviewed brief: names the session folder itself (made absolute) and counts the
/// pictures of the notes that are still in it.
pub fn review_prompt(session_dir: &Path, metadata: &SessionMetadata) -> String {
    agent_prompt(&absolute_path(session_dir), metadata.image_count())
}

/// Writes the handoff file of `reelbrief-cli review` once the edits are saved (JSON):
/// `{"version":1,"session":…,"report":…,"prompt":…}` with absolute paths, published like
/// [`write_receipt`]: never replacing a file that is already at `receipt`.
pub fn write_review_receipt(
    receipt: &Path,
    session_dir: &Path,
    prompt: &str,
) -> std::io::Result<()> {
    let session = absolute_path(session_dir);
    let text = |path: &Path| -> std::io::Result<String> {
        path.to_str().map(str::to_string).ok_or_else(|| {
            std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                format!("the path {} is not valid text", path.display()),
            )
        })
    };
    let body = serde_json::json!({
        "version": 1,
        "session": text(&session)?,
        "report": text(&session.join("FEEDBACK.md"))?,
        "prompt": prompt,
    });
    publish_receipt_bytes(receipt, &serde_json::to_vec(&body)?)
}

/// Writes `bytes` to a file only this call creates, then publishes it at `receipt` without replacing
/// anything: if a file is already there it stays untouched and this fails.
fn publish_receipt_bytes(receipt: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let name = receipt
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let tmp = receipt.with_file_name(format!(".{name}.{}.tmp", unique_suffix()));
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&tmp)?;
    let published = std::io::Write::write_all(&mut file, bytes)
        .and_then(|()| file.sync_all())
        .and_then(|()| {
            drop(file);
            // A hard link never replaces; where links are not available, claim the name instead
            match fs::hard_link(&tmp, receipt) {
                Ok(()) => Ok(()),
                Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => Err(err),
                Err(_) => publish_no_replace(&tmp, receipt),
            }
        });
    let _ = fs::remove_file(&tmp);
    published
}

/// Which audio stream of the recording is the person's voice. A video from a recovered-recording
/// folder (marked by [`RECOVERED_MARKER`]) only counts a track titled exactly `Microphone`.
fn voice_stream_for(streams: &[media::AudioStream], recovered: bool) -> Option<usize> {
    if recovered {
        media::strict_microphone_stream(streams)
    } else {
        media::transcription_stream(streams)
    }
}

const RECOVERED_MARKER: &str = ".reelbrief-recovered";
const JOB_FILE_NAME: &str = ".reelbrief-job";

/// Only the recording's own tracks are held to the recovered rule; a separate `--audio` file keeps the normal one.
fn video_is_recovered(config: &ProcessConfig) -> bool {
    config.separate_audio_path.is_none() && is_recovered_recording(&config.video_path)
}

/// True when the recording sits in a folder the Mac app made when it recovered an interrupted recording.
fn is_recovered_recording(video: &Path) -> bool {
    absolute_path(video)
        .parent()
        .is_some_and(|folder| folder.join(RECOVERED_MARKER).exists())
}

/// The absolute path of something that exists, with links resolved; otherwise the path made absolute.
fn absolute_path(path: &Path) -> PathBuf {
    let resolved = fs::canonicalize(path)
        .or_else(|_| std::path::absolute(path))
        .unwrap_or_else(|_| path.to_path_buf());
    without_verbatim_prefix(resolved)
}

/// Windows `canonicalize` gives `\\?\C:\dir` (or `\\?\UNC\server\share`); the plain form is what other
/// programs expect.
fn without_verbatim_prefix(path: PathBuf) -> PathBuf {
    let text = path.to_string_lossy();
    if let Some(rest) = text.strip_prefix(r"\\?\UNC\") {
        return PathBuf::from(format!(r"\\{rest}"));
    }
    match text.strip_prefix(r"\\?\") {
        Some(rest) if rest.as_bytes().get(1) == Some(&b':') => PathBuf::from(rest),
        _ => path,
    }
}

/// Same as [`process_session`], reporting each stage to `on_progress`.
pub fn process_session_with_progress(
    config: &ProcessConfig,
    mut on_progress: impl FnMut(ProcessingStage),
) -> Result<ProcessResult, CoreError> {
    if let Some(job) = config.job.as_deref() {
        validate_job_id(job).map_err(CoreError::Usage)?;
    }
    if !config.video_path.is_file() {
        return Err(CoreError::VideoNotFound(config.video_path.clone()));
    }

    let feedback_root = config.project_dir.join("feedback");
    fs::create_dir_all(&feedback_root)?;
    report::ensure_gitignore(&feedback_root)?;

    // Named after when Record was pressed, like the macOS app
    let session_dir =
        claim_session_dir(&feedback_root.join(session_id_for(&recording_start(config))))?;
    if let Some(job) = config.job.as_deref() {
        // The desktop app checks this file against the receipt before it trusts either
        let mut file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(session_dir.join(JOB_FILE_NAME))?;
        std::io::Write::write_all(&mut file, job.as_bytes())?;
    }
    let screenshots_dir = session_dir.join("screenshots");
    fs::create_dir_all(&screenshots_dir)?;

    let work_dir = create_private_work_dir()?;
    let result = run_pipeline(
        config,
        &feedback_root,
        &session_dir,
        &work_dir,
        &mut on_progress,
    );
    let _ = fs::remove_dir_all(&work_dir);
    result
}

fn create_private_work_dir() -> std::io::Result<PathBuf> {
    let work_dir = env::temp_dir().join(format!("reelbrief-work-{}", unique_suffix()));
    // Fails if it already exists; on Unix only the owner can enter it (it holds the transcript).
    #[cfg_attr(not(unix), allow(unused_mut))]
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(&work_dir)?;
    Ok(work_dir)
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FileIdentity {
    len: u64,
    modified: Option<std::time::SystemTime>,
    #[cfg(unix)]
    dev: u64,
    #[cfg(unix)]
    ino: u64,
}

fn file_identity(path: &Path) -> std::io::Result<FileIdentity> {
    let meta = fs::metadata(path)?;
    Ok(FileIdentity {
        len: meta.len(),
        modified: meta.modified().ok(),
        #[cfg(unix)]
        dev: std::os::unix::fs::MetadataExt::dev(&meta),
        #[cfg(unix)]
        ino: std::os::unix::fs::MetadataExt::ino(&meta),
    })
}

/// Generate a standalone `.srt` next to a finished Video-mode recording without creating a brief,
/// screenshots, or modifying/removing the video. Never downloads tools or models.
pub fn generate_subtitles(config: &SubtitleConfig) -> Result<SubtitleOutcome, CoreError> {
    if !config.video_path.is_file() {
        return Err(CoreError::VideoNotFound(config.video_path.clone()));
    }
    let original_id = file_identity(&config.video_path)?;
    let srt_path = config.video_path.with_extension("srt");
    if fs::symlink_metadata(&srt_path).is_ok() {
        return Ok(SubtitleOutcome::AlreadyExists(srt_path));
    }

    let (audio_source, voice_stream) = if let Some(audio) = config.separate_audio_path.as_deref() {
        if !audio.is_file() {
            return Err(CoreError::AudioNotFound(audio.to_path_buf()));
        }
        let streams = media::audio_streams(audio)?;
        (audio, media::transcription_stream(&streams))
    } else {
        let streams = media::audio_streams(&config.video_path)?;
        // Video-mode subtitles require an exact "Microphone" track; computer sound and unnamed
        // tracks are never transcribed.
        (
            config.video_path.as_path(),
            media::strict_microphone_stream(&streams),
        )
    };
    let Some(voice_stream) = voice_stream else {
        return Ok(SubtitleOutcome::NoMicrophone);
    };

    // Check tools without downloading anything.
    let whisper_bin = match config.whisper.binary_path.as_deref() {
        Some(explicit) => explicit.is_file().then(|| explicit.to_path_buf()),
        None => deps::find_whisper_cli(),
    };
    if whisper_bin.is_none() {
        return Ok(SubtitleOutcome::ToolsMissing {
            tool: "whisper-cli".to_string(),
        });
    }
    if !deps::is_valid_model_file(&config.whisper.model_path) {
        return Ok(SubtitleOutcome::ToolsMissing {
            tool: "voice model".to_string(),
        });
    }

    let work_dir = create_private_work_dir()?;
    let run = (|| -> Result<Vec<TranscriptWord>, CoreError> {
        let wav_path = work_dir.join("audio_16k.wav");
        media::extract_audio_wav(audio_source, &wav_path, voice_stream)?;
        let (words, _) = whisper::transcribe_words(&wav_path, &config.whisper)?;
        Ok(words)
    })();
    let _ = fs::remove_dir_all(&work_dir);
    let words = run?;

    let text = subtitles::srt(&words);
    if text.is_empty() {
        return Ok(SubtitleOutcome::NoSpeech);
    }
    if file_identity(&config.video_path).ok().as_ref() != Some(&original_id) {
        return Err(CoreError::VideoNotFound(config.video_path.clone()));
    }
    match subtitles::write_srt_no_replace(&text, &srt_path) {
        Ok(()) => Ok(SubtitleOutcome::Written(srt_path)),
        Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
            Ok(SubtitleOutcome::AlreadyExists(srt_path))
        }
        Err(err) => Err(CoreError::Io(err)),
    }
}

fn run_pipeline(
    config: &ProcessConfig,
    feedback_root: &Path,
    session_dir: &Path,
    work_dir: &Path,
    on_progress: &mut dyn FnMut(ProcessingStage),
) -> Result<ProcessResult, CoreError> {
    let screenshots_dir = session_dir.join("screenshots");

    // 1. Duration
    on_progress(ProcessingStage::ReadingRecording);
    let probed_duration = media::duration(&config.video_path)
        .ok()
        .filter(|d| *d > 0.0);

    // 2. Speech -> words (whisper.cpp)
    let audio_source = config
        .separate_audio_path
        .as_deref()
        .unwrap_or(&config.video_path);
    let mut words: Vec<TranscriptWord> = Vec::new();
    let mut engine_name = None;
    let mut language_used = None;
    // Speech comes from the microphone track only; computer sound is never transcribed. If the tracks
    // cannot be read, that is an error: skipping silently would hide a missing ffprobe or a wrong path.
    if let Some(audio) = config.separate_audio_path.as_deref() {
        if !audio.is_file() {
            return Err(CoreError::AudioNotFound(audio.to_path_buf()));
        }
    }
    let audio_streams = media::audio_streams(audio_source)?;
    let recovered = video_is_recovered(config);
    let voice_stream = voice_stream_for(&audio_streams, recovered);
    if voice_stream.is_none() {
        if recovered {
            eprintln!(
                "[reelbrief] This recovered video's sound is not used for speech. To add your voice, pass the recovered Microphone.m4a with --audio."
            );
        } else if !audio_streams.is_empty() {
            eprintln!(
                "[reelbrief] The recording has only computer sound, no microphone: skipping transcription."
            );
        }
    }
    if let Some(voice_stream) = voice_stream {
        on_progress(ProcessingStage::Transcribing);
        let wav_path = work_dir.join("audio_16k.wav");
        media::extract_audio_wav(audio_source, &wav_path, voice_stream)?;
        let mut whisper_config = config.whisper.clone();
        if whisper_config.prompt.is_none() {
            let hints = vocabulary(config);
            if !hints.is_empty() {
                whisper_config.prompt = Some(hints.join(", "));
            }
        }
        let (spoken, detected_language) = whisper::transcribe_words(&wav_path, &whisper_config)?;
        words = spoken;
        engine_name = Some(whisper_config.engine_name());
        language_used = detected_language;
    }

    // 3. Scan the whole video once for screen changes
    on_progress(ProcessingStage::ScanningVideo);
    let interval = timeline::sample_interval(probed_duration.unwrap_or(0.0));
    let luma_frames = media::scan_luma(&config.video_path, interval)?;
    let duration_sec = probed_duration.unwrap_or_else(|| {
        luma_frames
            .last()
            .map(|f| f.time_sec + interval)
            .or_else(|| words.last().map(|w| w.end_sec))
            .unwrap_or(0.0)
    });

    // 4. Flags (hotkey/button + spoken "flag this"), clicks, notes
    let (voice_flag_times, spoken_words) = segmenter::extract_voice_flags(&words);
    // Android scrcpy stops writing frames when the screen is static at the end of a recording,
    // so spoken words and flags can legitimately extend past `duration_sec`.
    let audio_duration = config
        .separate_audio_path
        .as_deref()
        .and_then(|p| media::duration(p).ok())
        .unwrap_or(0.0);
    let max_timeline_sec = duration_sec
        .max(audio_duration)
        .max(spoken_words.last().map_or(0.0, |w| w.end_sec))
        + 2.0;
    let is_android_log = config.device_log_platform == Some(DeviceLogPlatform::AndroidLogcat);
    let mut events: Vec<SessionEvent> = config
        .event_log
        .as_ref()
        .map(|l| l.events.clone())
        .unwrap_or_default();
    events.extend(
        voice_flag_times
            .iter()
            .map(|&t| SessionEvent::flag(t, FlagSource::Voice)),
    );
    events.retain(|e| {
        if e.kind == SessionEventKind::Flag {
            e.time_sec >= 0.0 && (is_android_log || e.time_sec <= max_timeline_sec)
        } else {
            e.time_sec >= 0.0 && e.time_sec <= duration_sec + 1.0
        }
    });
    events.sort_by(|a, b| a.time_sec.total_cmp(&b.time_sec));
    let flag_times: Vec<f64> = events
        .iter()
        .filter(|e| e.kind == SessionEventKind::Flag)
        .map(|e| e.time_sec)
        .collect();

    let sentences = segmenter::sentences(&spoken_words);
    let mut notes = segmenter::build_notes(&sentences, &flag_times);
    segmenter::attach_steps(&mut notes, &events, 8);

    let transitions = timeline::detect_transitions(&luma_frames, config.sensitivity);
    let geometry = Geometry {
        content: content_bounds(&luma_frames, 6),
        click_space_size: config.event_log.as_ref().and_then(|l| {
            match (l.video_width, l.video_height) {
                (Some(w), Some(h)) if w > 0 && h > 0 => Some((w as f64, h as f64)),
                _ => None,
            }
        }),
    };

    // 5. Choose and render the pictures for each note
    let plans = planner::plan(&notes, &transitions, &events, duration_sec);

    let device_logs = match &config.device_log_path {
        Some(path) => {
            parse_log_file(
                path,
                config.device_log_platform,
                config.recording_start_epoch,
            )?
            .1
        }
        None => Vec::new(),
    };

    let mut last_screen: Option<(LumaFrame, String)> = None;
    let total = notes.len();
    for (note_idx, note) in notes.iter_mut().enumerate() {
        on_progress(ProcessingStage::AnalyzingFrames {
            current: note_idx + 1,
            total,
        });
        let plan = &plans[note_idx];
        let mut needed: Vec<f64> = Vec::new();
        let mut seen = HashSet::new();
        for p in plan {
            for t in std::iter::once(p.time_sec).chain(p.before_time_sec) {
                if seen.insert(frame_key(t)) {
                    needed.push(t);
                }
            }
        }
        let mut frames = FrameSet::new();
        for t in needed {
            if let Ok(img) = media::frame(&config.video_path, t) {
                frames.insert(frame_key(t), img);
            }
        }

        let mut shots: Vec<FeedbackShot> = Vec::new();
        for (shot_idx, planned) in plan.iter().enumerate() {
            let current_luma = frame_at(planned.time_sec, &luma_frames);

            // Same screen as the previous picture and nothing new to point at: reuse that image
            if planned.kind == ShotKind::Still
                && planned.reason == ShotReason::Context
                && planned.click.is_none()
            {
                if let (Some((prev_luma, prev_path)), Some(cur)) = (&last_screen, current_luma) {
                    if !is_visual_change(&compute_diff(prev_luma, cur), config.sensitivity) {
                        let mut shot = FeedbackShot::new(
                            ShotKind::Still,
                            ShotReason::Context,
                            planned.time_sec,
                            prev_path.clone(),
                        );
                        shot.reuses_earlier_image = true;
                        shots.push(shot);
                        continue;
                    }
                }
            }

            if !frames.contains_key(&frame_key(planned.time_sec)) {
                continue;
            }
            let letter = (b'a' + shot_idx.min(25) as u8) as char;
            let stem = format!("{:02}{letter}", note.index);
            let shot = render::render(
                planned,
                &stem,
                &frames,
                &geometry,
                &screenshots_dir,
                "screenshots",
            )?;
            if let Some(cur) = current_luma {
                let path = shot
                    .context_image_path
                    .clone()
                    .unwrap_or_else(|| shot.image_path.clone());
                last_screen = Some((cur.clone(), path));
            }
            shots.push(shot);
        }
        note.shots = shots;

        if !device_logs.is_empty() {
            let anchor = plan.first().map(|p| p.time_sec).unwrap_or(note.end_sec);
            let sliced = slice_logs_for_moment(&device_logs, anchor, DEFAULT_MAX_LOG_LINES);
            note.log_snippet = (!sliced.is_empty()).then_some(sliced);
        }
    }

    // 6. Reports
    on_progress(ProcessingStage::WritingReport);
    let session_id = session_dir
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    let metadata = SessionMetadata {
        schema_version: models::CURRENT_SCHEMA_VERSION,
        session_id,
        created_at: report::now_iso8601(),
        duration_sec,
        sensitivity: config.sensitivity,
        notes,
        words,
        raw_transcript: sentences
            .iter()
            .map(|s| TranscriptSegment {
                start_sec: s.start_sec,
                end_sec: s.end_sec,
                text: s.text.clone(),
            })
            .collect(),
        events,
        source_label: Some(config.source_label.clone()).filter(|s| !s.is_empty()),
        transcription_engine: engine_name,
        transcription_language: language_used,
        reviewed_at: None,
    };
    let paths = report::write_reports(&metadata, session_dir, feedback_root)?;

    // 7. Keep the raw recording (moved or copied into the session folder)
    on_progress(ProcessingStage::CleaningUp);
    let mut subtitle_path = None;
    let mut subtitle_error = None;
    let kept_video_path = if config.keep_video {
        let kept = keep_recording(config, session_dir, voice_stream)?;
        if config.write_subtitles {
            // Subtitles next to the kept video, like macOS (players, YouTube, a starting point for the AI)
            match subtitles::write_next_to(&metadata.words, &kept) {
                Ok(path) => subtitle_path = path,
                Err(err) => {
                    eprintln!(
                        "[reelbrief] Could not save subtitles next to {}: {err}",
                        kept.display()
                    );
                    subtitle_error = Some(err.to_string());
                }
            }
        }
        Some(kept)
    } else {
        None
    };

    // 8. `feedback/latest` moves only now that the whole run has succeeded. The recording may already
    // have been moved, so a link that cannot be updated is a warning, not a failure: the session folder
    // (named in the prompt) is the real location.
    let latest_link = session_dir
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .ok_or_else(|| std::io::Error::other("the session folder has no name"))
        .map_err(ReportError::from)
        .and_then(|name| report::update_latest_link(feedback_root, &name))
        .inspect_err(|err| eprintln!("[reelbrief] Could not update feedback/latest: {err}"))
        .ok();

    let prompt = agent_prompt(&absolute_path(session_dir), metadata.image_count());
    Ok(ProcessResult {
        session_dir: session_dir.to_path_buf(),
        feedback_md_path: paths.feedback_md,
        transcript_md_path: paths.transcript_md,
        session_json_path: paths.session_json,
        latest_link,
        screenshots_dir,
        kept_video_path,
        subtitle_path,
        subtitle_error,
        metadata,
        whisper_backend: config.whisper.backend,
        prompt,
    })
}

/// Saves the recording into the session folder as `ReelBrief_<session>.<ext>` (same stem as the folder,
/// so a copied video still says when it was made): moved, or copied with `keep_copy`, in which case the
/// input is never moved or deleted. With a separate microphone track, the two are combined
/// into `.mov` (video not re-encoded): `Microphone` first, then the sound the video already had. The
/// original is deleted (unless `keep_copy`) only after the combined file has been checked against it.
/// If the microphone cannot be told from computer sound, or the two cannot be combined and checked,
/// this is an error and both files stay where they are: the video is never saved without the
/// microphone as if it were complete.
///
/// The session folder belongs to this run (see [`claim_session_dir`]); files are written under a name
/// only this run uses and then published without replacing anything, and only files this run made are
/// removed on failure.
fn keep_recording(
    config: &ProcessConfig,
    session_dir: &Path,
    microphone_stream: Option<usize>,
) -> Result<PathBuf, CoreError> {
    if let Some(audio) = config.separate_audio_path.as_deref() {
        let Some(microphone_stream) = microphone_stream else {
            return Err(CoreError::KeepVideo(
                "the microphone recording has no microphone sound that can be told from computer sound"
                    .to_string(),
            ));
        };
        let muxed = session_dir.join(video_file_name(session_dir, "mov"));
        let temp = session_dir.join(format!(".{}.part.mov", unique_suffix()));
        let combined = media::mux(&config.video_path, audio, microphone_stream, &temp)
            .map_err(|e| CoreError::KeepVideo(e.to_string()))
            .and_then(|()| publish_no_replace(&temp, &muxed).map_err(CoreError::Io));
        return match combined {
            Ok(()) => {
                if !config.keep_copy {
                    let _ = fs::remove_file(&config.video_path);
                }
                Ok(muxed)
            }
            Err(err) => {
                let _ = fs::remove_file(&temp);
                Err(err)
            }
        };
    }
    let ext = config
        .video_path
        .extension()
        .map(|e| e.to_string_lossy().to_ascii_lowercase())
        .filter(|e| !e.is_empty())
        .unwrap_or_else(|| "mp4".to_string());
    let kept = session_dir.join(video_file_name(session_dir, &ext));
    if config.keep_copy {
        let temp = session_dir.join(format!(".{}.part", unique_suffix()));
        let copied =
            copy_checked(&config.video_path, &temp).and_then(|()| publish_no_replace(&temp, &kept));
        return match copied {
            Ok(()) => Ok(kept),
            Err(err) => {
                let _ = fs::remove_file(&temp);
                Err(CoreError::Io(err))
            }
        };
    }
    claim_file(&kept)?;
    if fs::rename(&config.video_path, &kept).is_err() {
        // Different volume: copy instead (the original stays where it was)
        let temp = session_dir.join(format!(".{}.part", unique_suffix()));
        let copied = fs::copy(&config.video_path, &temp).and_then(|_| fs::rename(&temp, &kept));
        if let Err(err) = copied {
            let _ = fs::remove_file(&temp);
            let _ = fs::remove_file(&kept);
            return Err(CoreError::Io(err));
        }
    }
    Ok(kept)
}

/// Copies `from` to `to` and checks that the copy is as long as the original.
fn copy_checked(from: &Path, to: &Path) -> std::io::Result<()> {
    let copied = fs::copy(from, to)?;
    if copied != fs::metadata(from)?.len() || copied != fs::metadata(to)?.len() {
        return Err(std::io::Error::other(
            "the copy is not as long as the recording",
        ));
    }
    Ok(())
}

/// Creates `path` as an empty file, failing if anything is already there.
fn claim_file(path: &Path) -> std::io::Result<()> {
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map(|_| ())
}

/// Moves `temp` to `dest` without ever replacing a file that is already at `dest`.
fn publish_no_replace(temp: &Path, dest: &Path) -> std::io::Result<()> {
    claim_file(dest)?;
    fs::rename(temp, dest).inspect_err(|_| {
        let _ = fs::remove_file(dest);
    })
}

/// The prompt the user pastes into their AI coding assistant (triage first, then fix). It names the
/// session folder itself (`session_dir`, absolute), which never changes, not `feedback/latest`, which
/// moves when the next session is made.
pub fn agent_prompt(session_dir: &Path, image_count: usize) -> String {
    let feedback_md = session_dir.join("FEEDBACK.md");
    let screenshots = format!(
        "{}{}",
        session_dir.join("screenshots").display(),
        std::path::MAIN_SEPARATOR
    );
    let read_line = if image_count > report::MANY_PICTURES {
        format!(
            "Read my app feedback in `{}`. It has {image_count} pictures (in `{}`): open each note's pictures when you work on that note, not all at once.",
            feedback_md.display(),
            screenshots
        )
    } else {
        format!(
            "Read my app feedback in `{}` and open every image it links (they are in `{}`).",
            feedback_md.display(),
            screenshots
        )
    };
    format!(
        "{read_line}\n\
         \n\
         Before changing any code:\n\
         1. Turn the notes into a numbered issue list: short title, where in the app, what happened vs. what I expected, steps to reproduce (use the recorded clicks), and a severity guess. One problem per issue. Keep ideas separate from bugs and skip narration.\n\
         2. Show me the list and ask about anything unclear.\n\
         \n\
         Then fix the issues one at a time, 🚩 flagged notes first, and tell me how you checked each fix.\n\
         \n\
         Housekeeping, do it silently: `transcript.md` and `session.json` in the same folder have the full transcript and raw data. The `feedback/` folder (recordings, screenshots, transcripts) must never be committed. ReelBrief puts a `.gitignore` in it for that. If this project is a git repository, check once (`git check-ignore` on FEEDBACK.md); only if it is NOT ignored, add `feedback/` to the project's `.gitignore` (and untrack anything already committed from it) and tell me. If it's already ignored or this isn't a git repository, skip this and don't mention it."
    )
}

/// Vocabulary hints for whisper: user hints, the project folder name, and app names from events.
fn vocabulary(config: &ProcessConfig) -> Vec<String> {
    let mut hints = config.vocabulary_hints.clone();
    if let Some(name) = config.project_dir.file_name() {
        hints.push(name.to_string_lossy().to_string());
    }
    if let Some(log) = &config.event_log {
        hints.extend(log.events.iter().filter_map(|e| e.app_name.clone()));
    }
    let mut seen = HashSet::new();
    hints
        .into_iter()
        .map(|h| h.trim().to_string())
        .filter(|h| !h.is_empty() && h.chars().count() < 40 && seen.insert(h.to_lowercase()))
        .take(20)
        .collect()
}

/// Local time as `yyyy-MM-dd_HH-mm-ss`.
fn session_id_for(time: &chrono::DateTime<chrono::Local>) -> String {
    time.format("%Y-%m-%d_%H-%M-%S").to_string()
}

#[cfg(test)]
fn make_session_id() -> String {
    session_id_for(&chrono::Local::now())
}

/// `ReelBrief_<session folder name>.<ext>`
pub fn video_file_name(session_dir: &Path, ext: &str) -> String {
    let id = session_dir
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    format!("ReelBrief_{id}.{ext}")
}

/// When Record was pressed: the recorder's start time if known, else the video's last write time
/// minus its length, else now.
fn recording_start(config: &ProcessConfig) -> chrono::DateTime<chrono::Local> {
    use chrono::TimeZone;
    let now = chrono::Local::now();
    if let Some(epoch) = config.recording_start_epoch {
        if let chrono::LocalResult::Single(t) =
            chrono::Local.timestamp_millis_opt((epoch * 1000.0) as i64)
        {
            return t;
        }
    }
    let modified = fs::metadata(&config.video_path)
        .and_then(|m| m.modified())
        .ok();
    if let (Some(modified), Ok(duration)) = (modified, media::duration(&config.video_path)) {
        if duration > 0.0 {
            let start: chrono::DateTime<chrono::Local> =
                (modified - std::time::Duration::from_secs_f64(duration)).into();
            if start <= now {
                return start;
            }
        }
    }
    now
}

/// Creates the session folder, choosing `path` or `path-2`, `path-3`, ... : a name is taken by the
/// creation itself (not by checking first), so two runs at the same time never share a folder.
fn claim_session_dir(path: &Path) -> std::io::Result<PathBuf> {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    let mut candidate = path.to_path_buf();
    let mut n = 2;
    loop {
        match fs::create_dir(&candidate) {
            Ok(()) => return Ok(candidate),
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
                candidate = path.with_file_name(format!("{name}-{n}"));
                n += 1;
            }
            Err(err) => return Err(err),
        }
    }
}

/// A name no other call in any process uses at the same time.
fn unique_suffix() -> String {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!(
        "{}-{nanos}-{}",
        std::process::id(),
        COUNTER.fetch_add(1, Ordering::Relaxed)
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agent_prompt_is_triage_first() {
        let session = Path::new("/work/app/feedback/2026-12-08_10-00-00");
        let prompt = agent_prompt(session, 3);
        let long = agent_prompt(session, 31);
        assert!(long.contains("It has 31 pictures"));
        assert!(!long.contains("open every image"));
        let sep = std::path::MAIN_SEPARATOR;
        assert!(prompt.starts_with(&format!(
            "Read my app feedback in `{}` and open every image it links",
            // built like the code does, so the separators match on Windows (`\`) too
            session.join("FEEDBACK.md").display()
        )));
        assert!(prompt.contains(&format!(
            "{}{sep}`).",
            session.join("screenshots").display()
        )));
        assert!(
            !prompt.contains("latest"),
            "the prompt names the session, not `feedback/latest`"
        );
        assert!(prompt.contains(&format!("screenshots{sep}`).")));
        assert!(prompt
            .contains("Before changing any code:\n1. Turn the notes into a numbered issue list"));
        assert!(prompt.contains("2. Show me the list and ask about anything unclear.\n\nThen fix the issues one at a time, 🚩 flagged notes first"));
    }

    #[test]
    fn vocabulary_dedupes_and_limits() {
        let mut config = ProcessConfig::new(PathBuf::from("v.mp4"), PathBuf::from("/x/ShopApp"));
        config.vocabulary_hints = vec![
            " Checkout ".into(),
            "checkout".into(),
            "".into(),
            "x".repeat(50),
        ];
        let mut log = RecordingEventLog::default();
        let mut e = SessionEvent::new(1.0, SessionEventKind::AppSwitch);
        e.app_name = Some("shopapp".into());
        log.events.push(e);
        config.event_log = Some(log);
        assert_eq!(
            vocabulary(&config),
            vec!["Checkout".to_string(), "ShopApp".to_string()]
        );
    }

    #[test]
    fn session_folder_gets_a_counter_when_the_name_is_taken() {
        let base = env::temp_dir().join(format!("reelbrief-unique-{}", unique_suffix()));
        fs::create_dir_all(&base).unwrap();
        let next = claim_session_dir(&base).unwrap();
        assert_eq!(
            next.file_name().unwrap().to_string_lossy(),
            format!("{}-2", base.file_name().unwrap().to_string_lossy())
        );
        assert!(next.is_dir());
        let _ = fs::remove_dir_all(&base);
        let _ = fs::remove_dir_all(&next);
        assert!(make_session_id().len() == 19);
    }

    #[test]
    fn kept_video_is_named_after_the_session() {
        let dir = Path::new("/tmp/feedback/2026-12-07_16-12-05");
        assert_eq!(
            video_file_name(dir, "mp4"),
            "ReelBrief_2026-12-07_16-12-05.mp4"
        );
    }

    #[test]
    fn session_is_named_after_recording_start() {
        let mut config =
            ProcessConfig::new(PathBuf::from("/nonexistent.mp4"), PathBuf::from("/tmp"));
        config.recording_start_epoch = Some(1_765_000_000.0);
        let expected = chrono::DateTime::from_timestamp(1_765_000_000, 0)
            .unwrap()
            .with_timezone(&chrono::Local);
        assert_eq!(
            session_id_for(&recording_start(&config)),
            session_id_for(&expected)
        );
    }

    fn ffmpeg_ok(args: &[&str]) -> bool {
        std::process::Command::new("ffmpeg")
            .args(["-y", "-v", "error"])
            .args(args)
            .stdin(std::process::Stdio::null())
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
    }

    #[test]
    fn kept_recording_has_microphone_first_and_original_goes_only_after_it_is_verified() {
        let base = env::temp_dir().join(format!("reelbrief-keep-{}", unique_suffix()));
        let session = base.join("2026-12-08_10-00-00");
        fs::create_dir_all(&session).unwrap();
        let video = base.join("screen.mp4");
        let mic = base.join("mic.wav");
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=2",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=2",
            "-map",
            "0:v",
            "-map",
            "1:a",
            "-metadata:s:a:0",
            "handler_name=Computer sound",
            "-c:v",
            "mpeg4",
            "-c:a",
            "aac",
            video.to_str().unwrap(),
        ]));
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            mic.to_str().unwrap()
        ]));

        let mut config = ProcessConfig::new(video.clone(), base.clone());
        config.separate_audio_path = Some(mic.clone());
        let kept = keep_recording(&config, &session, Some(0)).unwrap();
        assert_eq!(kept.extension().unwrap(), "mov");
        assert!(
            !video.exists(),
            "the original is removed once the combined file is verified"
        );
        let titles: Vec<_> = media::audio_streams(&kept)
            .unwrap()
            .into_iter()
            .map(|s| s.title.unwrap_or_default())
            .collect();
        assert_eq!(titles, vec!["Microphone", "Computer sound"]);

        // A microphone file that cannot be combined is an error; both files stay where they are
        let video2 = base.join("screen2.mp4");
        fs::copy(&kept, &video2).unwrap();
        let bad_mic = base.join("bad.wav");
        fs::write(&bad_mic, b"not audio").unwrap();
        config.video_path = video2.clone();
        config.separate_audio_path = Some(bad_mic.clone());
        let session2 = base.join("2026-12-08_11-00-00");
        fs::create_dir_all(&session2).unwrap();
        let err = keep_recording(&config, &session2, Some(0)).unwrap_err();
        assert!(matches!(err, CoreError::KeepVideo(_)), "{err:?}");
        assert!(video2.is_file() && bad_mic.is_file());
        assert_eq!(
            fs::read_dir(&session2).unwrap().count(),
            0,
            "nothing of ours is left behind"
        );

        // No identifiable microphone: never saved as if complete
        config.separate_audio_path = Some(mic.clone());
        let err = keep_recording(&config, &session2, None).unwrap_err();
        assert!(matches!(err, CoreError::KeepVideo(_)), "{err:?}");
        assert!(video2.is_file() && mic.is_file());
        assert_eq!(fs::read_dir(&session2).unwrap().count(), 0);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn embedded_audio_the_mov_cannot_hold_is_converted_and_both_tracks_are_kept() {
        let base = env::temp_dir().join(format!("reelbrief-keep-opus-{}", unique_suffix()));
        let session = base.join("2026-12-08_10-00-00");
        fs::create_dir_all(&session).unwrap();
        let video = base.join("screen.mkv");
        let mic = base.join("mic.wav");
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=2",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=2",
            "-map",
            "0:v",
            "-map",
            "1:a",
            "-metadata:s:a:0",
            "title=Computer sound",
            "-c:v",
            "mpeg4",
            "-c:a",
            "libopus",
            video.to_str().unwrap(),
        ]));
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            mic.to_str().unwrap()
        ]));
        let mut config = ProcessConfig::new(video.clone(), base.clone());
        config.separate_audio_path = Some(mic.clone());
        let kept = keep_recording(&config, &session, Some(0)).unwrap();
        assert!(!video.exists() && mic.is_file());
        let titles: Vec<_> = media::audio_streams(&kept)
            .unwrap()
            .into_iter()
            .map(|s| s.title.unwrap_or_default())
            .collect();
        assert_eq!(titles, vec!["Microphone", "Computer sound"]);
        assert_eq!(
            fs::read_dir(&session).unwrap().count(),
            1,
            "only the kept video is in the folder"
        );
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn keeping_never_replaces_or_removes_another_runs_video() {
        let base = env::temp_dir().join(format!("reelbrief-keep-race-{}", unique_suffix()));
        let session = base.join("2026-12-08_10-00-00");
        fs::create_dir_all(&session).unwrap();
        // Another run already saved its video here under the name this run would use
        let theirs = session.join(video_file_name(&session, "mp4"));
        fs::write(&theirs, b"the other run's only copy").unwrap();
        // This run's recording was already moved away by that run, so it cannot be moved or copied
        let config = ProcessConfig::new(base.join("gone.mp4"), base.clone());
        assert!(keep_recording(&config, &session, None).is_err());
        assert_eq!(fs::read(&theirs).unwrap(), b"the other run's only copy");

        // A recording that cannot be copied leaves nothing behind
        fs::remove_file(&theirs).unwrap();
        assert!(keep_recording(&config, &session, None).is_err());
        assert_eq!(fs::read_dir(&session).unwrap().count(), 0);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn runs_at_the_same_time_get_different_session_folders() {
        let base = env::temp_dir().join(format!("reelbrief-claim-{}", unique_suffix()));
        fs::create_dir_all(&base).unwrap();
        let wanted = base.join("2026-12-08_10-00-00");
        let claimed: Vec<PathBuf> = std::thread::scope(|scope| {
            let runs: Vec<_> = (0..16)
                .map(|_| scope.spawn(|| claim_session_dir(&wanted).unwrap()))
                .collect();
            runs.into_iter().map(|r| r.join().unwrap()).collect()
        });
        let distinct: HashSet<_> = claimed.iter().collect();
        assert_eq!(distinct.len(), 16, "{claimed:?}");
        assert!(claimed.iter().all(|d| d.is_dir()));
        assert!(claimed.contains(&wanted));
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn missing_microphone_file_is_reported() {
        let base = env::temp_dir().join(format!("reelbrief-noaudio-{}", unique_suffix()));
        fs::create_dir_all(&base).unwrap();
        let video = base.join("v.mp4");
        fs::write(&video, b"x").unwrap();
        let mut config = ProcessConfig::new(video, base.clone());
        config.separate_audio_path = Some(base.join("nope.wav"));
        let result = process_session(&config);
        assert!(
            matches!(result, Err(CoreError::AudioNotFound(_))),
            "{result:?}"
        );
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn windows_verbatim_prefixes_are_removed() {
        let plain = |s: &str| {
            without_verbatim_prefix(PathBuf::from(s))
                .to_string_lossy()
                .into_owned()
        };
        assert_eq!(
            plain(r"\\?\C:\Users\me\video.mp4"),
            r"C:\Users\me\video.mp4"
        );
        assert_eq!(
            plain(r"\\?\UNC\server\share\v.mp4"),
            r"\\server\share\v.mp4"
        );
        assert_eq!(plain("/home/me/v.mp4"), "/home/me/v.mp4");
        assert_eq!(plain(r"\\?\Volume{1234}\v.mp4"), r"\\?\Volume{1234}\v.mp4");
    }

    fn tiny_silent_video(path: &Path) {
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=2",
            "-c:v",
            "mpeg4",
            path.to_str().unwrap(),
        ]));
    }

    #[test]
    fn receipt_is_written_with_the_exact_fields_and_keep_copy_leaves_the_input_alone() {
        let base = env::temp_dir().join(format!("reelbrief-receipt-{}", unique_suffix()));
        let project = base.join("project");
        fs::create_dir_all(&project).unwrap();
        let video = base.join("screen.mp4");
        tiny_silent_video(&video);
        let receipt = base.join("receipt.json");

        let mut config = ProcessConfig::new(video.clone(), project.clone());
        config.keep_video = true;
        config.keep_copy = true;
        config.recording_start_epoch = Some(1_765_000_000.0);
        let result = process_session_with_receipt(&config, Some(&receipt), |_| {}).unwrap();

        assert!(
            video.is_file(),
            "keep-copy never moves or deletes the input"
        );
        let kept = result.kept_video_path.clone().unwrap();
        assert_eq!(
            fs::read(&kept).unwrap(),
            fs::read(&video).unwrap(),
            "byte-identical copy"
        );
        assert!(!base.join("receipt.json.tmp").exists());

        let json: serde_json::Value = serde_json::from_slice(&fs::read(&receipt).unwrap()).unwrap();
        let object = json.as_object().unwrap();
        let mut keys: Vec<_> = object.keys().map(String::as_str).collect();
        keys.sort_unstable();
        assert_eq!(
            keys,
            ["input", "prompt", "report", "session", "version", "video"]
        );
        let session = absolute_path(&result.session_dir);
        assert_eq!(json["version"], 1);
        assert_eq!(json["input"], absolute_path(&video).to_str().unwrap());
        assert_eq!(json["session"], session.to_str().unwrap());
        assert_eq!(
            json["report"],
            session.join("FEEDBACK.md").to_str().unwrap()
        );
        assert_eq!(json["video"], absolute_path(&kept).to_str().unwrap());
        assert!(kept.starts_with(&result.session_dir));
        assert_eq!(json["prompt"], result.prompt.as_str());
        let prompt = json["prompt"].as_str().unwrap();
        assert!(prompt.contains(session.to_str().unwrap()), "{prompt}");
        assert!(!prompt.contains("latest"), "{prompt}");
        assert!(session.join("FEEDBACK.md").is_file());
        #[cfg(unix)]
        assert_eq!(
            fs::read_link(project.join("feedback").join("latest")).unwrap(),
            PathBuf::from(result.session_dir.file_name().unwrap())
        );

        // Without keeping the video the receipt says so
        config.keep_video = false;
        config.recording_start_epoch = Some(1_765_000_100.0);
        let receipt2 = base.join("receipt2.json");
        process_session_with_receipt(&config, Some(&receipt2), |_| {}).unwrap();
        let json2: serde_json::Value =
            serde_json::from_slice(&fs::read(&receipt2).unwrap()).unwrap();
        assert!(json2["video"].is_null());
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn a_failed_keep_writes_no_receipt_and_leaves_latest_where_it_was() {
        let base = env::temp_dir().join(format!("reelbrief-keepfail-{}", unique_suffix()));
        let project = base.join("project");
        fs::create_dir_all(&project).unwrap();
        let video = base.join("screen.mp4");
        tiny_silent_video(&video);

        // An earlier session that completed: `latest` points at it
        let mut config = ProcessConfig::new(video.clone(), project.clone());
        config.recording_start_epoch = Some(1_765_000_000.0);
        let earlier = process_session(&config).unwrap();
        let latest = project.join("feedback").join("latest");
        #[cfg(unix)]
        let before = fs::read_link(&latest).unwrap();
        assert!(latest.join("FEEDBACK.md").is_file());

        // A microphone file that only has computer sound: the video cannot be kept as complete
        let audio = base.join("computer.mka");
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            "-metadata:s:a:0",
            "title=Computer sound",
            audio.to_str().unwrap(),
        ]));
        config.recording_start_epoch = Some(1_765_000_100.0);
        config.separate_audio_path = Some(audio.clone());
        config.keep_video = true;
        let receipt = base.join("receipt.json");
        let err = process_session_with_receipt(&config, Some(&receipt), |_| {}).unwrap_err();
        assert!(matches!(err, CoreError::KeepVideo(_)), "{err:?}");

        assert!(!receipt.exists() && !base.join("receipt.json.tmp").exists());
        assert!(video.is_file() && audio.is_file());
        #[cfg(unix)]
        assert_eq!(
            fs::read_link(&latest).unwrap(),
            before,
            "`latest` still points at the earlier session"
        );
        assert!(latest.join("FEEDBACK.md").is_file());
        assert_eq!(
            fs::canonicalize(&latest).unwrap(),
            fs::canonicalize(&earlier.session_dir).unwrap()
        );
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn keep_copy_with_a_separate_microphone_leaves_both_inputs() {
        let base = env::temp_dir().join(format!("reelbrief-copymux-{}", unique_suffix()));
        let session = base.join("2026-12-08_10-00-00");
        fs::create_dir_all(&session).unwrap();
        let video = base.join("screen.mp4");
        let mic = base.join("mic.wav");
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=2",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=2",
            "-map",
            "0:v",
            "-map",
            "1:a",
            "-metadata:s:a:0",
            "handler_name=Computer sound",
            "-c:v",
            "mpeg4",
            "-c:a",
            "aac",
            video.to_str().unwrap(),
        ]));
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            mic.to_str().unwrap()
        ]));
        let original = fs::read(&video).unwrap();
        let mut config = ProcessConfig::new(video.clone(), base.clone());
        config.separate_audio_path = Some(mic.clone());
        config.keep_copy = true;
        let kept = keep_recording(&config, &session, Some(0)).unwrap();
        assert_eq!(kept.extension().unwrap(), "mov");
        assert_eq!(
            fs::read(&video).unwrap(),
            original,
            "the input video is not touched"
        );
        assert!(mic.is_file());
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn mkv_with_opus_and_a_subtitle_keeps_the_subtitle_or_stays_where_it_is() {
        let base = env::temp_dir().join(format!("reelbrief-keepsub-{}", unique_suffix()));
        let session = base.join("2026-12-08_10-00-00");
        fs::create_dir_all(&session).unwrap();
        let srt = base.join("subs.srt");
        fs::write(&srt, "1\n00:00:00,500 --> 00:00:01,500\nHello there\n").unwrap();
        let video = base.join("screen.mkv");
        let mic = base.join("mic.wav");
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=2",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=2",
            "-i",
            srt.to_str().unwrap(),
            "-map",
            "0:v",
            "-map",
            "1:a",
            "-map",
            "2:s",
            "-metadata:s:a:0",
            "title=Computer sound",
            "-c:v",
            "mpeg4",
            "-c:a",
            "libopus",
            "-c:s",
            "srt",
            video.to_str().unwrap(),
        ]));
        assert!(ffmpeg_ok(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            mic.to_str().unwrap()
        ]));
        let mut config = ProcessConfig::new(video.clone(), base.clone());
        config.separate_audio_path = Some(mic.clone());
        match keep_recording(&config, &session, Some(0)) {
            Ok(kept) => {
                let streams = std::process::Command::new("ffprobe")
                    .args([
                        "-v",
                        "error",
                        "-select_streams",
                        "s",
                        "-show_entries",
                        "stream=codec_type",
                        "-of",
                        "csv=p=0",
                    ])
                    .arg(&kept)
                    .output()
                    .unwrap();
                assert_eq!(
                    String::from_utf8_lossy(&streams.stdout).trim(),
                    "subtitle",
                    "the subtitle was dropped"
                );
                assert!(!video.exists());
            }
            Err(err) => {
                assert!(matches!(err, CoreError::KeepVideo(_)), "{err:?}");
                assert!(video.is_file() && mic.is_file());
                assert_eq!(fs::read_dir(&session).unwrap().count(), 0);
            }
        }
        let _ = fs::remove_dir_all(&base);
    }

    fn audio_video(path: &Path, title: Option<&str>) {
        let mut args = vec![
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=2",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            "-map",
            "0:v",
            "-map",
            "1:a",
        ];
        let title_meta = title.map(|t| format!("title={t}"));
        let handler_meta = title.map(|t| format!("handler_name={t}"));
        if let (Some(title_meta), Some(handler_meta)) = (&title_meta, &handler_meta) {
            args.extend([
                "-metadata:s:a:0",
                title_meta,
                "-metadata:s:a:0",
                handler_meta,
            ]);
        }
        args.extend(["-c:v", "mpeg4", "-c:a", "aac", path.to_str().unwrap()]);
        assert!(ffmpeg_ok(&args));
    }

    fn stream_titles(titles: &[Option<&str>]) -> Vec<media::AudioStream> {
        titles
            .iter()
            .enumerate()
            .map(|(i, t)| media::AudioStream {
                index_in_audio: i,
                title: t.map(str::to_string),
            })
            .collect()
    }

    #[test]
    fn recovered_folder_video_trusts_only_an_exact_microphone_track() {
        let base = env::temp_dir().join(format!("reelbrief-recovered-{}", unique_suffix()));
        let marked = base.join("marked");
        let plain = base.join("plain");
        fs::create_dir_all(&marked).unwrap();
        fs::create_dir_all(&plain).unwrap();
        fs::write(marked.join(RECOVERED_MARKER), b"").unwrap();

        let in_marked = ProcessConfig::new(marked.join("v.mp4"), base.clone());
        let in_plain = ProcessConfig::new(plain.join("v.mp4"), base.clone());
        assert!(video_is_recovered(&in_marked));
        assert!(!video_is_recovered(&in_plain));
        // a separate microphone file keeps the normal rules, even beside a marker
        let mut with_audio = in_marked.clone();
        with_audio.separate_audio_path = Some(marked.join("Microphone.m4a"));
        assert!(!video_is_recovered(&with_audio));

        let generic = stream_titles(&[None]);
        let mixed = stream_titles(&[Some("Mixed sound"), Some("Audio")]);
        let titled = stream_titles(&[Some("Computer sound"), Some("Microphone")]);
        assert_eq!(voice_stream_for(&generic, true), None);
        assert_eq!(voice_stream_for(&mixed, true), None);
        assert_eq!(voice_stream_for(&titled, true), Some(1));
        // unmarked folder: unchanged behaviour (a lone untitled track is the voice)
        assert_eq!(voice_stream_for(&generic, false), Some(0));
        assert_eq!(voice_stream_for(&titled, false), Some(1));
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn untitled_sound_in_a_recovered_folder_is_not_transcribed() {
        let base = env::temp_dir().join(format!("reelbrief-recovered-run-{}", unique_suffix()));
        let folder = base.join("ReelBrief Recovered").join("clip");
        fs::create_dir_all(&folder).unwrap();
        fs::write(folder.join(RECOVERED_MARKER), b"").unwrap();
        let video = folder.join("recording.mp4");
        audio_video(&video, None);
        let config = ProcessConfig::new(video, base.join("project"));
        // no whisper is needed: the run must not try to transcribe
        let result = process_session(&config).unwrap();
        assert!(result.metadata.transcription_engine.is_none());
        assert!(result.metadata.words.is_empty());
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn job_is_written_to_the_session_and_the_receipt() {
        let base = env::temp_dir().join(format!("reelbrief-job-{}", unique_suffix()));
        let project = base.join("project");
        fs::create_dir_all(&project).unwrap();
        let video = base.join("screen.mp4");
        tiny_silent_video(&video);
        let receipt = base.join("receipt.json");
        let mut config = ProcessConfig::new(video.clone(), project.clone());
        config.job = Some("0b6c1f52-aaaa-4bbb-8ccc-123456789abc".to_string());
        let result = process_session_with_receipt(&config, Some(&receipt), |_| {}).unwrap();
        assert_eq!(
            fs::read_to_string(result.session_dir.join(JOB_FILE_NAME)).unwrap(),
            "0b6c1f52-aaaa-4bbb-8ccc-123456789abc"
        );
        let json: serde_json::Value = serde_json::from_slice(&fs::read(&receipt).unwrap()).unwrap();
        assert_eq!(json["version"], 2);
        assert_eq!(json["job"], "0b6c1f52-aaaa-4bbb-8ccc-123456789abc");

        // Bad ids are refused before anything is made
        for bad in ["", "a b", "../x", "é", &"a".repeat(65)] {
            let other_project = base.join("other");
            let mut bad_config = ProcessConfig::new(video.clone(), other_project.clone());
            bad_config.job = Some(bad.to_string());
            let err = process_session(&bad_config).unwrap_err();
            assert!(matches!(err, CoreError::Usage(_)), "{bad:?}: {err:?}");
            assert!(!other_project.exists());
        }
        assert!(validate_job_id(&"a".repeat(64)).is_ok());
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn receipt_never_replaces_the_recording_the_microphone_file_or_anything_else() {
        let base = env::temp_dir().join(format!("reelbrief-noclobber-{}", unique_suffix()));
        let project = base.join("project");
        fs::create_dir_all(&project).unwrap();
        let video = base.join("screen.mp4");
        tiny_silent_video(&video);
        let original = fs::read(&video).unwrap();
        let mut config = ProcessConfig::new(video.clone(), project.clone());
        config.keep_video = true;

        // the receipt is the recording (also spelled another way): refused, before any work
        for spelled in [
            video.clone(),
            base.join("sub").join("..").join("screen.mp4"),
        ] {
            fs::create_dir_all(base.join("sub")).unwrap();
            let err = process_session_with_receipt(&config, Some(&spelled), |_| {}).unwrap_err();
            assert!(matches!(err, CoreError::Usage(_)), "{err:?}");
            assert_eq!(fs::read(&video).unwrap(), original);
            assert!(!project.join("feedback").exists(), "no work was started");
        }
        #[cfg(unix)]
        {
            let link = base.join("link.json");
            std::os::unix::fs::symlink(&video, &link).unwrap();
            let err = process_session_with_receipt(&config, Some(&link), |_| {}).unwrap_err();
            assert!(matches!(err, CoreError::Usage(_)), "{err:?}");
            assert_eq!(fs::read(&video).unwrap(), original);
            assert!(!project.join("feedback").exists());
        }

        // the receipt is the separate microphone file
        let mic = base.join("mic.wav");
        fs::write(&mic, b"mic bytes").unwrap();
        let mut with_mic = config.clone();
        with_mic.separate_audio_path = Some(mic.clone());
        let err = process_session_with_receipt(&with_mic, Some(&mic), |_| {}).unwrap_err();
        assert!(matches!(err, CoreError::Usage(_)), "{err:?}");
        assert_eq!(fs::read(&mic).unwrap(), b"mic bytes");

        // some other file already there: untouched, refused before any work
        let existing = base.join("receipt.json");
        fs::write(&existing, b"keep me").unwrap();
        let err = process_session_with_receipt(&config, Some(&existing), |_| {}).unwrap_err();
        assert!(matches!(err, CoreError::Usage(_)), "{err:?}");
        assert_eq!(fs::read(&existing).unwrap(), b"keep me");
        assert!(!project.join("feedback").exists());

        // files named like staging names are never touched, and nothing is left behind
        let legacy = base.join("fresh.json.tmp");
        fs::write(&legacy, b"not yours").unwrap();
        let fresh = base.join("fresh.json");
        config.keep_video = false;
        let result = process_session_with_receipt(&config, Some(&fresh), |_| {}).unwrap();
        assert_eq!(fs::read(&legacy).unwrap(), b"not yours");
        assert!(fresh.is_file());

        // publishing over a file that appeared meanwhile fails and leaves it alone
        let before: Vec<_> = fs::read_dir(&base)
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        let err = write_receipt(&fresh, &video, None, &result).unwrap_err();
        assert_eq!(err.kind(), std::io::ErrorKind::AlreadyExists);
        let mut after: Vec<_> = fs::read_dir(&base)
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        let mut before = before;
        before.sort();
        after.sort();
        assert_eq!(before, after, "no staging file is left");
        let json: serde_json::Value = serde_json::from_slice(&fs::read(&fresh).unwrap()).unwrap();
        assert_eq!(json["version"], 1);
        assert!(json.get("job").is_none());
        let _ = fs::remove_dir_all(&base);
    }

    #[cfg(unix)]
    fn make_fake_whisper(dir: &Path, name: &str, json_body: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let script = dir.join(name);
        let body = format!(
            "#!/bin/sh\nout=\"\"\nwhile [ $# -gt 0 ]; do\n  if [ \"$1\" = \"-of\" ]; then out=\"$2\"; shift 2; else shift; fi\ndone\nprintf '%s' '{json_body}' > \"${{out}}.json\"\n"
        );
        fs::write(&script, body).unwrap();
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
        script
    }

    fn make_fake_model(dir: &Path) -> PathBuf {
        let model = dir.join("custom-model.bin");
        let mut f = fs::File::create(&model).unwrap();
        std::io::Write::write_all(&mut f, b"lmgg").unwrap();
        f.set_len(2 * 1024 * 1024).unwrap();
        model
    }

    #[test]
    #[cfg(unix)]
    fn generate_subtitles_checks_track_rules_tools_existing_and_writes_srt() {
        let base = env::temp_dir().join(format!("reelbrief-subjob-{}", unique_suffix()));
        fs::create_dir_all(&base).unwrap();
        let model = make_fake_model(&base);
        let whisper_json = r#"{"result":{"language":"en"},"transcription":[{"offsets":{"from":500,"to":900},"text":" Hello"},{"offsets":{"from":900,"to":1400},"text":" world."}]}"#;
        let whisper_bin = make_fake_whisper(&base, "fake-whisper-cli", whisper_json);
        let empty_bin = make_fake_whisper(
            &base,
            "fake-whisper-empty",
            r#"{"result":{"language":"en"},"transcription":[]}"#,
        );

        let computer_only = base.join("computer.mp4");
        audio_video(&computer_only, Some("Computer sound"));
        let unnamed = base.join("unnamed.mp4");
        audio_video(&unnamed, None);
        let mic_video = base.join("mic.mp4");
        audio_video(&mic_video, Some("Microphone"));

        let base_cfg = |video: &Path, bin: Option<PathBuf>, model_path: PathBuf| SubtitleConfig {
            video_path: video.to_path_buf(),
            separate_audio_path: None,
            whisper: WhisperConfig {
                binary_path: bin,
                model_path,
                language: Some("en".into()),
                prompt: None,
                threads: None,
                backend: HardwareBackend::Cpu,
            },
        };

        // Computer sound only and unnamed track must yield NoMicrophone
        assert_eq!(
            generate_subtitles(&base_cfg(&computer_only, Some(whisper_bin.clone()), model.clone())).unwrap(),
            SubtitleOutcome::NoMicrophone
        );
        assert_eq!(
            generate_subtitles(&base_cfg(&unnamed, Some(whisper_bin.clone()), model.clone())).unwrap(),
            SubtitleOutcome::NoMicrophone
        );

        // Missing whisper binary or damaged model -> ToolsMissing
        assert_eq!(
            generate_subtitles(&base_cfg(&mic_video, Some(base.join("missing-whisper")), model.clone())).unwrap(),
            SubtitleOutcome::ToolsMissing {
                tool: "whisper-cli".to_string()
            }
        );
        let bad_model = base.join("bad.bin");
        fs::write(&bad_model, b"<html>error</html>").unwrap();
        assert_eq!(
            generate_subtitles(&base_cfg(&mic_video, Some(whisper_bin.clone()), bad_model)).unwrap(),
            SubtitleOutcome::ToolsMissing {
                tool: "voice model".to_string()
            }
        );

        // Empty transcript -> NoSpeech (no .srt written)
        assert_eq!(
            generate_subtitles(&base_cfg(&mic_video, Some(empty_bin), model.clone())).unwrap(),
            SubtitleOutcome::NoSpeech
        );
        assert!(!mic_video.with_extension("srt").exists());

        // Real transcript -> Written next to the video
        let written = generate_subtitles(&base_cfg(&mic_video, Some(whisper_bin.clone()), model.clone())).unwrap();
        let expected_srt = mic_video.with_extension("srt");
        assert_eq!(written, SubtitleOutcome::Written(expected_srt.clone()));
        let srt_text = fs::read_to_string(&expected_srt).unwrap();
        assert!(srt_text.contains("Hello world."), "{srt_text}");

        // Existing .srt -> AlreadyExists and untouched
        assert_eq!(
            generate_subtitles(&base_cfg(&mic_video, Some(whisper_bin), model)).unwrap(),
            SubtitleOutcome::AlreadyExists(expected_srt.clone())
        );
        assert_eq!(fs::read_to_string(&expected_srt).unwrap(), srt_text);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    #[cfg(unix)]
    fn late_flags_past_static_video_tail_are_preserved() {
        let base = env::temp_dir().join(format!("reelbrief-lateflag-{}", unique_suffix()));
        fs::create_dir_all(&base).unwrap();
        let video = base.join("short.mp4");
        audio_video(&video, Some("Microphone")); // 2s video
        let model = make_fake_model(&base);
        // Spoken words extend to 5.0s; flag at 4.5s must survive even though video duration is 2.0s.
        let whisper_json = r#"{"result":{"language":"en"},"transcription":[{"offsets":{"from":4000,"to":4500},"text":" Late"},{"offsets":{"from":4500,"to":5000},"text":" note."}]}"#;
        let whisper_bin = make_fake_whisper(&base, "fake-whisper-cli", whisper_json);
        let mut config = ProcessConfig::new(video, base.join("project"));
        config.whisper.binary_path = Some(whisper_bin);
        config.whisper.model_path = model;
        config.whisper.backend = HardwareBackend::Cpu;
        config.event_log = Some(RecordingEventLog {
            events: vec![SessionEvent::flag(4.5, FlagSource::Hotkey)],
            ..Default::default()
        });
        let result = process_session(&config).unwrap();
        assert_eq!(result.metadata.flagged_count(), 1);
        assert!(result.metadata.events.iter().any(|e| e.kind == SessionEventKind::Flag && (e.time_sec - 4.5).abs() < 1e-6));
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    #[cfg(unix)]
    fn brief_with_video_records_subtitle_error_instead_of_ignoring_it() {
        let base = env::temp_dir().join(format!("reelbrief-suberr-{}", unique_suffix()));
        fs::create_dir_all(&base).unwrap();
        let video = base.join("clip.mp4");
        audio_video(&video, Some("Microphone"));
        let model = make_fake_model(&base);
        let whisper_json = r#"{"result":{"language":"en"},"transcription":[{"offsets":{"from":100,"to":600},"text":" Hello."}]}"#;
        let whisper_bin = make_fake_whisper(&base, "fake-whisper-cli", whisper_json);

        // First create a receipt test where we verify subtitle_error field is omitted when None
        let mut config = ProcessConfig::new(video, base.join("project"));
        config.keep_video = true;
        config.keep_copy = true;
        config.write_subtitles = true;
        config.whisper.binary_path = Some(whisper_bin);
        config.whisper.model_path = model;
        config.whisper.backend = HardwareBackend::Cpu;
        let result = process_session(&config).unwrap();
        assert!(result.subtitle_path.as_ref().is_some_and(|p| p.is_file()));
        assert!(result.subtitle_error.is_none());

        // Calling write_receipt with a populated subtitle_error includes "subtitleError"
        let mut failed_result = result.clone();
        failed_result.subtitle_error = Some("permission denied".to_string());
        let receipt = base.join("r.json");
        write_receipt(&receipt, &config.video_path, None, &failed_result).unwrap();
        let json: serde_json::Value = serde_json::from_slice(&fs::read(&receipt).unwrap()).unwrap();
        assert_eq!(json["subtitleError"], "permission denied");
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    #[cfg(unix)]
    fn silent_android_static_tail_flag_is_preserved() {
        let base = env::temp_dir().join(format!("reelbrief-androidtail-{}", unique_suffix()));
        fs::create_dir_all(&base).unwrap();
        let video = base.join("static.mp4");
        audio_video(&video, Some("Microphone")); // 2s video
        let model = make_fake_model(&base);
        let empty_whisper = make_fake_whisper(&base, "fake-whisper-empty", r#"{"result":{"language":"en"},"transcription":[]}"#);
        let mut config = ProcessConfig::new(video, base.join("project"));
        config.whisper.binary_path = Some(empty_whisper);
        config.whisper.model_path = model;
        config.whisper.backend = HardwareBackend::Cpu;
        config.device_log_platform = Some(DeviceLogPlatform::AndroidLogcat);
        config.event_log = Some(RecordingEventLog {
            events: vec![SessionEvent::flag(7.5, FlagSource::Hotkey)],
            ..Default::default()
        });
        let result = process_session(&config).unwrap();
        assert_eq!(result.metadata.flagged_count(), 1);
        assert!(result
            .metadata
            .events
            .iter()
            .any(|e| e.kind == SessionEventKind::Flag && (e.time_sec - 7.5).abs() < 1e-6));
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    #[cfg(unix)]
    fn generate_subtitles_refuses_replacement_video() {
        use std::os::unix::fs::PermissionsExt;
        let base = env::temp_dir().join(format!("reelbrief-replacevid-{}", unique_suffix()));
        fs::create_dir_all(&base).unwrap();
        let video = base.join("clip.mp4");
        audio_video(&video, Some("Microphone"));
        let replacement = base.join("replacement.mp4");
        audio_video(&replacement, Some("Microphone"));
        let model = make_fake_model(&base);

        // Fake whisper replaces video.mp4 with a different inode mid-transcription.
        let script = base.join("replace-whisper.sh");
        let body = format!(
            "#!/bin/sh\n\
             out=\"\"\n\
             while [ $# -gt 0 ]; do\n\
               if [ \"$1\" = \"-of\" ]; then out=\"$2\"; shift 2; else shift; fi\n\
             done\n\
             mv \"{}\" \"{}\"\n\
             printf '%s' '{{\"result\":{{\"language\":\"en\"}},\"transcription\":[{{\"offsets\":{{\"from\":100,\"to\":600}},\"text\":\" Hello.\"}}]}}' > \"$out.json\"\n",
            replacement.display(),
            video.display()
        );
        fs::write(&script, body).unwrap();
        let mut perms = fs::metadata(&script).unwrap().permissions();
        perms.set_mode(0o755);
        fs::set_permissions(&script, perms).unwrap();

        let cfg = SubtitleConfig {
            video_path: video.clone(),
            separate_audio_path: None,
            whisper: WhisperConfig {
                binary_path: Some(script),
                model_path: model,
                backend: HardwareBackend::Cpu,
                ..Default::default()
            },
        };
        let err = generate_subtitles(&cfg).unwrap_err();
        assert!(matches!(err, CoreError::VideoNotFound(_)), "unexpected err: {err:?}");
        assert!(!video.with_extension("srt").exists());
        let _ = fs::remove_dir_all(&base);
    }
}
