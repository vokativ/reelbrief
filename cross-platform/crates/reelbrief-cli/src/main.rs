use clap::{Parser, Subcommand, ValueEnum};
use reelbrief_core::deps::check_dependencies;
use reelbrief_core::diff::Sensitivity;
use reelbrief_core::logs::DeviceLogPlatform;
use reelbrief_core::models::RecordingEventLog;
use reelbrief_core::whisper::WhisperConfig;
use reelbrief_core::{process_session_with_receipt, ProcessConfig, ProcessingStage};
use std::path::PathBuf;
use std::process::ExitCode;

#[derive(Debug, Clone, Copy, ValueEnum)]
enum CliSensitivity {
    Low,
    Medium,
    High,
}

impl From<CliSensitivity> for Sensitivity {
    fn from(value: CliSensitivity) -> Self {
        match value {
            CliSensitivity::Low => Sensitivity::Low,
            CliSensitivity::Medium => Sensitivity::Medium,
            CliSensitivity::High => Sensitivity::High,
        }
    }
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum CliLogFormat {
    Android,
    Ios,
}

impl From<CliLogFormat> for DeviceLogPlatform {
    fn from(value: CliLogFormat) -> Self {
        match value {
            CliLogFormat::Android => DeviceLogPlatform::AndroidLogcat,
            CliLogFormat::Ios => DeviceLogPlatform::IosNdjson,
        }
    }
}

#[derive(Debug, Subcommand)]
enum Commands {
    /// Check local tools (ffmpeg, ffprobe, whisper-cli, adb, scrcpy) and print install help.
    Doctor,
}

/// Turn a local screen recording into an issue-first feedback brief: spoken notes, before/after screenshots
/// of what changed, recorded clicks, and synced device logs.
#[derive(Debug, Parser)]
#[command(
    name = "reelbrief-cli",
    version,
    about,
    args_conflicts_with_subcommands = true
)]
struct Cli {
    #[command(subcommand)]
    command: Option<Commands>,

    /// Path to the recorded video file (.mp4, .mov, .mkv).
    video: Option<PathBuf>,

    /// Project folder where `feedback/<session>/` and `feedback/latest` will be saved.
    #[arg(long)]
    project: Option<PathBuf>,

    /// `events.json` with flags / clicks / app switches recorded alongside the video.
    #[arg(long)]
    events: Option<PathBuf>,

    /// Spoken language, e.g. `en`, `de-DE`, `sr-RS` (default: auto-detect; English-only models use `en`).
    #[arg(long)]
    language: Option<String>,

    /// Optional separate microphone audio file (.wav, .m4a) for mobile or dual-track recordings.
    #[arg(long)]
    audio: Option<PathBuf>,

    /// Optional device log file (Android `adb logcat -v epoch,usec` or iOS `ndjson`).
    #[arg(long)]
    logs: Option<PathBuf>,

    /// Log format override (auto-detected if omitted).
    #[arg(long, value_enum)]
    log_format: Option<CliLogFormat>,

    /// Recording start timestamp in Unix epoch seconds for aligning mobile logs.
    #[arg(long)]
    start_epoch: Option<f64>,

    /// How small a screen change counts (low = major changes only, high = subtle UI changes).
    #[arg(long, value_enum, default_value_t = CliSensitivity::Medium)]
    sensitivity: CliSensitivity,

    /// Keep the recording as `feedback/<session>/ReelBrief_<session>.<ext>` (`.mov` when combined with `--audio`).
    #[arg(long, default_value_t = false)]
    keep_video: bool,

    /// With --keep-video: copy the recording into the session folder; the input video is never moved or deleted.
    #[arg(long, default_value_t = false)]
    keep_copy: bool,

    /// Write a JSON receipt (session, report, kept video, AI prompt) to this path when the whole run succeeded; never on failure. An existing file is never replaced (the run is refused before it starts), and the path must not be the video or the `--audio` file.
    #[arg(long)]
    receipt: Option<PathBuf>,

    /// Id of the desktop app's run (1 to 64 letters, digits or dashes): saved in `<session>/.reelbrief-job` and in the receipt (which becomes version 2).
    #[arg(long, value_parser = parse_job)]
    job: Option<String>,

    /// With --keep-video: don't save the `.srt` subtitle file next to the video.
    #[arg(long, default_value_t = false)]
    no_subtitles: bool,

    /// Path to a custom `whisper.cpp` GGML model (defaults to OS app data directory).
    #[arg(long)]
    model: Option<PathBuf>,

    /// Path to `whisper-cli` binary (auto-detected from PATH if omitted).
    #[arg(long)]
    whisper_bin: Option<PathBuf>,

    /// Label shown in FEEDBACK.md (for example: "Desktop" or "Android · Pixel 8").
    #[arg(long, visible_alias = "source", default_value = "Desktop")]
    source_label: String,
}

fn parse_job(value: &str) -> Result<String, String> {
    reelbrief_core::validate_job_id(value).map(|()| value.to_string())
}

fn main() -> ExitCode {
    let cli = Cli::parse();

    if matches!(cli.command, Some(Commands::Doctor)) {
        let status = check_dependencies();
        print!("{}", status.format_doctor_report());
        return if status.is_feedback_ready() {
            ExitCode::SUCCESS
        } else {
            ExitCode::FAILURE
        };
    }

    let Some(video) = cli.video else {
        eprintln!("Missing <video> path. Run `reelbrief-cli --help` or `reelbrief-cli doctor`.");
        return ExitCode::FAILURE;
    };
    let Some(project) = cli.project else {
        eprintln!("Missing `--project <dir>`. Run `reelbrief-cli --help` for usage.");
        return ExitCode::FAILURE;
    };

    let event_log = match cli
        .events
        .as_deref()
        .map(RecordingEventLog::load)
        .transpose()
    {
        Ok(log) => log,
        Err(err) => {
            eprintln!("reelbrief-cli error: could not read --events file: {err}");
            return ExitCode::FAILURE;
        }
    };

    let mut whisper = WhisperConfig {
        language: cli.language.filter(|l| !l.trim().is_empty()),
        ..WhisperConfig::default()
    };
    if let Some(model) = cli.model {
        whisper.model_path = model;
    }
    if let Some(bin) = cli.whisper_bin {
        whisper.binary_path = Some(bin);
    }

    let mut config = ProcessConfig::new(video, project);
    config.job = cli.job;
    config.separate_audio_path = cli.audio;
    config.device_log_path = cli.logs;
    config.device_log_platform = cli.log_format.map(Into::into);
    config.recording_start_epoch = cli.start_epoch;
    config.sensitivity = cli.sensitivity.into();
    config.keep_video = cli.keep_video;
    config.keep_copy = cli.keep_copy;
    config.write_subtitles = !cli.no_subtitles;
    config.source_label = cli.source_label;
    config.whisper = whisper;
    config.event_log = event_log;

    let progress = |stage: ProcessingStage| {
        let message = match stage {
            ProcessingStage::ReadingRecording => "Reading recording...".to_string(),
            ProcessingStage::Transcribing => "Transcribing locally with whisper.cpp...".to_string(),
            ProcessingStage::ScanningVideo => "Scanning video for screen changes...".to_string(),
            ProcessingStage::AnalyzingFrames { current, total } => {
                format!("Screenshots for note {current}/{total}...")
            }
            ProcessingStage::WritingReport => {
                "Writing FEEDBACK.md, transcript.md, session.json...".to_string()
            }
            ProcessingStage::CleaningUp => "Finishing...".to_string(),
        };
        eprintln!("[reelbrief-cli] {message}");
    };

    match process_session_with_receipt(&config, cli.receipt.as_deref(), progress) {
        Ok(result) => {
            let meta = &result.metadata;
            println!("Session ID: {}", meta.session_id);
            println!(
                "Notes: {} ({} flagged) · Images: {}",
                meta.active_notes().count(),
                meta.flagged_count(),
                meta.image_count()
            );
            println!(
                "Speech: {} · Backend: {}",
                meta.transcription_engine
                    .as_deref()
                    .unwrap_or("none (no audio)"),
                result.whisper_backend
            );
            println!("Report: {}", result.feedback_md_path.display());
            match &result.latest_link {
                Some(latest) => println!("Latest: {}", latest.display()),
                None => println!("Latest: not updated (the report above is complete)"),
            }
            if let Some(video) = &result.kept_video_path {
                println!("Video:  {}", video.display());
            }
            println!("\nAI Prompt:\n{}", result.prompt);
            ExitCode::SUCCESS
        }
        Err(err) => {
            eprintln!("reelbrief-cli error: {err}");
            if matches!(err, reelbrief_core::CoreError::Usage(_)) {
                ExitCode::from(2)
            } else {
                ExitCode::FAILURE
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_standard_cli_invocation() {
        let parsed = Cli::try_parse_from([
            "reelbrief-cli",
            "demo.mp4",
            "--project",
            "/tmp/my-app",
            "--audio",
            "mic.wav",
            "--logs",
            "logcat.txt",
            "--sensitivity",
            "high",
            "--keep-video",
            "--keep-copy",
            "--receipt",
            "/tmp/receipt.json",
            "--events",
            "events.json",
            "--language",
            "de-DE",
            "--source",
            "Android · Pixel 8",
        ])
        .expect("CLI arguments should parse");

        assert!(parsed.command.is_none());
        assert_eq!(parsed.video, Some(PathBuf::from("demo.mp4")));
        assert_eq!(parsed.project, Some(PathBuf::from("/tmp/my-app")));
        assert_eq!(parsed.audio, Some(PathBuf::from("mic.wav")));
        assert_eq!(parsed.logs, Some(PathBuf::from("logcat.txt")));
        assert!(matches!(parsed.sensitivity, CliSensitivity::High));
        assert!(parsed.keep_video);
        assert!(parsed.keep_copy);
        assert_eq!(parsed.receipt, Some(PathBuf::from("/tmp/receipt.json")));
        assert_eq!(parsed.events, Some(PathBuf::from("events.json")));
        assert_eq!(parsed.language.as_deref(), Some("de-DE"));
        assert_eq!(parsed.source_label, "Android · Pixel 8");
    }

    #[test]
    fn parses_doctor_subcommand() {
        let parsed = Cli::try_parse_from(["reelbrief-cli", "doctor"]).expect("doctor should parse");
        assert!(matches!(parsed.command, Some(Commands::Doctor)));
        assert!(parsed.video.is_none());
    }

    #[test]
    fn job_id_is_validated_when_parsing() {
        let ok = Cli::try_parse_from(["reelbrief-cli", "v.mp4", "--job", "ab12-CD"]).unwrap();
        assert_eq!(ok.job.as_deref(), Some("ab12-CD"));
        let long = "a".repeat(65);
        for bad in ["", "a b", "a/b", "a_b", long.as_str()] {
            assert!(Cli::try_parse_from(["reelbrief-cli", "v.mp4", "--job", bad]).is_err(), "{bad:?}");
        }
    }
}
