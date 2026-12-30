use clap::{Parser, Subcommand, ValueEnum};
use reelbrief_core::deps::inspect_dependencies;
use reelbrief_core::diff::Sensitivity;
use reelbrief_core::logs::DeviceLogPlatform;
use reelbrief_core::models::RecordingEventLog;
use reelbrief_core::review::{self, ReviewEdits, ReviewError};
use reelbrief_core::whisper::{HardwareBackend, WhisperConfig};
use reelbrief_core::{
    generate_subtitles, preflight_review_receipt, process_session_with_receipt, review_prompt,
    write_review_receipt, ProcessConfig, ProcessingStage, SubtitleConfig,
};
use std::path::{Path, PathBuf};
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
    Doctor {
        /// Print one JSON object for the desktop app instead of text, and exit 0 whenever it was printed
        /// (`ready` in it says whether a brief can be made).
        #[arg(long)]
        json: bool,
    },
    /// Apply "Check your notes" edits to a finished brief (remove notes, fix wording, set types) and rewrite
    /// its FEEDBACK.md, transcript.md and session.json, or list suggested note types with --suggest.
    Review {
        /// The brief's folder (`feedback/<session>`), the one with session.json in it.
        session: PathBuf,

        /// `edits.json` with the changes: `{"sortIntoTypes":true,"notes":[{"index":1,"removed":false,"text":"…","kind":"bug"}]}`.
        #[arg(long, required_unless_present = "suggest")]
        notes: Option<PathBuf>,

        /// Print suggested note types as JSON and change nothing.
        #[arg(long, conflicts_with_all = ["notes", "receipt"])]
        suggest: bool,

        /// Write a JSON receipt `{"version":1,"session":…,"report":…,"prompt":…}` to this path once the edits are saved; never on failure, and a file that is already there is never replaced (the review is refused before it starts).
        #[arg(long)]
        receipt: Option<PathBuf>,
    },
    /// Write a standalone `.srt` subtitle file next to a finished Video-mode recording (creates no brief or screenshots).
    Subtitles {
        /// Path to the saved video file (.mp4, .mov, .mkv).
        video: PathBuf,

        /// Optional separate microphone audio file (.wav, .m4a).
        #[arg(long)]
        audio: Option<PathBuf>,

        /// Spoken language, e.g. `en`, `de-DE`, `sr-RS` (default: auto-detect; English-only models use `en`).
        #[arg(long)]
        language: Option<String>,

        /// Path to a custom `whisper.cpp` GGML model (defaults to OS app data directory).
        #[arg(long)]
        model: Option<PathBuf>,

        /// Path to `whisper-cli` binary (auto-detected from PATH if omitted).
        #[arg(long)]
        whisper_bin: Option<PathBuf>,
    },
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

    /// Emit structured progress JSON lines on stderr prefixed with `REELBRIEF_PROGRESS:`.
    #[arg(long, default_value_t = false)]
    progress_json: bool,
}

fn parse_job(value: &str) -> Result<String, String> {
    reelbrief_core::validate_job_id(value).map(|()| value.to_string())
}

fn doctor(json: bool) -> ExitCode {
    let inspection = inspect_dependencies();
    let status = &inspection.status;
    if json {
        let report = status.doctor_json(&inspection.paths, HardwareBackend::detect());
        println!("{report}");
        return ExitCode::SUCCESS;
    }
    print!("{}", status.format_doctor_report());
    if status.is_feedback_ready() {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}

fn review_failure(err: &ReviewError) -> ExitCode {
    eprintln!("reelbrief-cli error: {err}");
    if matches!(err, ReviewError::InvalidEdits(_)) {
        ExitCode::from(2)
    } else {
        ExitCode::FAILURE
    }
}

fn run_review(
    session: &Path,
    notes: Option<&Path>,
    suggest: bool,
    receipt: Option<&Path>,
) -> ExitCode {
    if suggest {
        return match review::load_session(session) {
            Ok(metadata) => {
                println!("{}", review::suggestions_report(&metadata));
                ExitCode::SUCCESS
            }
            Err(err) => review_failure(&err),
        };
    }
    let Some(notes) = notes else {
        eprintln!("Missing `--notes <edits.json>`. Run `reelbrief-cli review --help` for usage.");
        return ExitCode::from(2);
    };
    if let Some(receipt) = receipt {
        if let Err(reason) = preflight_review_receipt(receipt) {
            eprintln!("reelbrief-cli error: {reason}");
            return ExitCode::from(2);
        }
    }
    let edits = match ReviewEdits::load(notes) {
        Ok(edits) => edits,
        Err(err) => return review_failure(&err),
    };
    let saved = match review::review_session(session, &edits) {
        Ok(saved) => saved,
        Err(err) => return review_failure(&err),
    };

    let prompt = review_prompt(session, &saved);
    if let Some(receipt) = receipt {
        if let Err(err) = write_review_receipt(receipt, session, &prompt) {
            eprintln!(
                "reelbrief-cli error: the reviewed brief was saved in {}, but the handoff file {} could not be written: {err}",
                session.display(),
                receipt.display()
            );
            return ExitCode::FAILURE;
        }
    }

    println!("Session ID: {}", saved.session_id);
    println!(
        "Notes: {} ({} flagged) · Images: {}",
        saved.active_notes().count(),
        saved.flagged_count(),
        saved.image_count()
    );
    println!("Report: {}", session.join("FEEDBACK.md").display());
    println!("\nAI Prompt:\n{prompt}");
    ExitCode::SUCCESS
}

fn run_subtitles(
    video: PathBuf,
    audio: Option<PathBuf>,
    language: Option<String>,
    model: Option<PathBuf>,
    whisper_bin: Option<PathBuf>,
) -> ExitCode {
    let mut whisper = WhisperConfig {
        language: language.filter(|l| !l.trim().is_empty()),
        ..WhisperConfig::default()
    };
    if let Some(model) = model {
        whisper.model_path = model;
    }
    if let Some(bin) = whisper_bin {
        whisper.binary_path = Some(bin);
    }
    let config = SubtitleConfig {
        video_path: video,
        separate_audio_path: audio,
        whisper,
    };
    match generate_subtitles(&config) {
        Ok(outcome) => {
            println!("{}", outcome.to_json());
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

fn main() -> ExitCode {
    let cli = Cli::parse();

    match cli.command {
        Some(Commands::Doctor { json }) => return doctor(json),
        Some(Commands::Review {
            session,
            notes,
            suggest,
            receipt,
        }) => return run_review(&session, notes.as_deref(), suggest, receipt.as_deref()),
        Some(Commands::Subtitles {
            video,
            audio,
            language,
            model,
            whisper_bin,
        }) => return run_subtitles(video, audio, language, model, whisper_bin),
        None => {}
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

    let progress_json = cli.progress_json;
    let progress = |stage: ProcessingStage| {
        if progress_json {
            eprintln!("REELBRIEF_PROGRESS:{}", stage.to_progress_json());
        } else {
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
        }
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
        assert!(matches!(
            parsed.command,
            Some(Commands::Doctor { json: false })
        ));
        assert!(parsed.video.is_none());
    }

    #[test]
    fn parses_doctor_json() {
        let parsed = Cli::try_parse_from(["reelbrief-cli", "doctor", "--json"]).unwrap();
        assert!(matches!(
            parsed.command,
            Some(Commands::Doctor { json: true })
        ));
    }

    #[test]
    fn parses_review_with_notes_and_receipt() {
        let parsed = Cli::try_parse_from([
            "reelbrief-cli",
            "review",
            "feedback/2026-12-07_10-33-46",
            "--notes",
            "edits.json",
            "--receipt",
            "receipt.json",
        ])
        .unwrap();
        let Some(Commands::Review {
            session,
            notes,
            suggest,
            receipt,
        }) = parsed.command
        else {
            panic!("expected the review subcommand");
        };
        assert_eq!(session, PathBuf::from("feedback/2026-12-07_10-33-46"));
        assert_eq!(notes, Some(PathBuf::from("edits.json")));
        assert_eq!(receipt, Some(PathBuf::from("receipt.json")));
        assert!(!suggest);
    }

    #[test]
    fn review_needs_notes_unless_suggesting_and_suggesting_changes_nothing() {
        assert!(Cli::try_parse_from(["reelbrief-cli", "review", "s"]).is_err());
        assert!(Cli::try_parse_from(["reelbrief-cli", "review", "s", "--suggest"]).is_ok());
        for conflicting in [["--notes", "e.json"], ["--receipt", "r.json"]] {
            let mut args = vec!["reelbrief-cli", "review", "s", "--suggest"];
            args.extend(conflicting);
            assert!(Cli::try_parse_from(args).is_err(), "{conflicting:?}");
        }
    }

    #[test]
    fn job_id_is_validated_when_parsing() {
        let ok = Cli::try_parse_from(["reelbrief-cli", "v.mp4", "--job", "ab12-CD"]).unwrap();
        assert_eq!(ok.job.as_deref(), Some("ab12-CD"));
        let long = "a".repeat(65);
        for bad in ["", "a b", "a/b", "a_b", long.as_str()] {
            assert!(
                Cli::try_parse_from(["reelbrief-cli", "v.mp4", "--job", bad]).is_err(),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn parses_subtitles_subcommand_and_progress_json() {
        let parsed = Cli::try_parse_from([
            "reelbrief-cli",
            "subtitles",
            "video.mp4",
            "--audio",
            "mic.wav",
            "--language",
            "en",
        ])
        .unwrap();
        let Some(Commands::Subtitles {
            video,
            audio,
            language,
            model,
            whisper_bin,
        }) = parsed.command
        else {
            panic!("expected subtitles subcommand");
        };
        assert_eq!(video, PathBuf::from("video.mp4"));
        assert_eq!(audio, Some(PathBuf::from("mic.wav")));
        assert_eq!(language.as_deref(), Some("en"));
        assert!(model.is_none() && whisper_bin.is_none());

        let prog = Cli::try_parse_from([
            "reelbrief-cli",
            "v.mp4",
            "--project",
            "/tmp/p",
            "--progress-json",
        ])
        .unwrap();
        assert!(prog.progress_json);
    }
}
