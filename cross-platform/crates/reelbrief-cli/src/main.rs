use clap::{Parser, Subcommand, ValueEnum};
use reelbrief_core::deps::check_dependencies;
use reelbrief_core::diff::Sensitivity;
use reelbrief_core::logs::DeviceLogPlatform;
use reelbrief_core::whisper::WhisperConfig;
use reelbrief_core::{process_session, ProcessConfig};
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

/// Turn a local screen recording into written feedback notes, before/after screenshots, and synced device logs.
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

    /// Visual diff sensitivity for before/after screenshot stitching.
    #[arg(long, value_enum, default_value_t = CliSensitivity::Medium)]
    sensitivity: CliSensitivity,

    /// Copy the raw video into `feedback/<session>/recording.mp4`.
    #[arg(long, default_value_t = false)]
    keep_video: bool,

    /// Path to a custom `whisper.cpp` GGML model (defaults to OS app data directory).
    #[arg(long)]
    model: Option<PathBuf>,

    /// Path to `whisper-cli` binary (auto-detected from PATH if omitted).
    #[arg(long)]
    whisper_bin: Option<PathBuf>,

    /// Label shown in FEEDBACK.md (for example: "Desktop" or "Android · Pixel 8").
    #[arg(long, default_value = "Desktop")]
    source_label: String,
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

    let mut whisper = WhisperConfig::default();
    if let Some(model) = cli.model {
        whisper.model_path = model;
    }
    if let Some(bin) = cli.whisper_bin {
        whisper.binary_path = Some(bin);
    }

    let mut config = ProcessConfig::new(video, project);
    config.separate_audio_path = cli.audio;
    config.device_log_path = cli.logs;
    config.device_log_platform = cli.log_format.map(Into::into);
    config.recording_start_epoch = cli.start_epoch;
    config.sensitivity = cli.sensitivity.into();
    config.keep_video = cli.keep_video;
    config.source_label = cli.source_label;
    config.whisper = whisper;

    match process_session(&config) {
        Ok(result) => {
            println!("Saved {} feedback notes.", result.moment_count);
            println!("Backend: {}", result.whisper_backend);
            println!("Report:  {}", result.feedback_md_path.display());
            println!("\nAI Prompt:\n{}", result.prompt);
            ExitCode::SUCCESS
        }
        Err(err) => {
            eprintln!("reelbrief-cli error: {err}");
            ExitCode::FAILURE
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
        ])
        .expect("CLI arguments should parse");

        assert!(parsed.command.is_none());
        assert_eq!(parsed.video, Some(PathBuf::from("demo.mp4")));
        assert_eq!(parsed.project, Some(PathBuf::from("/tmp/my-app")));
        assert_eq!(parsed.audio, Some(PathBuf::from("mic.wav")));
        assert_eq!(parsed.logs, Some(PathBuf::from("logcat.txt")));
        assert!(matches!(parsed.sensitivity, CliSensitivity::High));
        assert!(parsed.keep_video);
    }

    #[test]
    fn parses_doctor_subcommand() {
        let parsed =
            Cli::try_parse_from(["reelbrief-cli", "doctor"]).expect("doctor should parse");
        assert!(matches!(parsed.command, Some(Commands::Doctor)));
        assert!(parsed.video.is_none());
    }
}
