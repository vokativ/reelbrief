use serde::{Deserialize, Serialize};
use std::env;
use std::fmt;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum WhisperError {
    #[error("whisper-cli binary not found in PATH or standard locations")]
    BinaryNotFound,
    #[error("whisper model not found at {0}")]
    ModelNotFound(PathBuf),
    #[error("failed to run whisper-cli: {0}")]
    SpawnFailed(#[from] std::io::Error),
    #[error("whisper-cli exited with status {code:?}: {stderr}")]
    ExecutionFailed { code: Option<i32>, stderr: String },
    #[error("failed to parse whisper JSON output: {0}")]
    InvalidJson(#[from] serde_json::Error),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum HardwareBackend {
    CoreMlMetal,
    Vulkan,
    OpenVino,
    DirectMl,
    Cpu,
}

impl fmt::Display for HardwareBackend {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::CoreMlMetal => write!(f, "CoreML/Metal"),
            Self::Vulkan => write!(f, "Vulkan"),
            Self::OpenVino => write!(f, "OpenVINO"),
            Self::DirectMl => write!(f, "DirectML"),
            Self::Cpu => write!(f, "CPU"),
        }
    }
}

impl HardwareBackend {
    /// Detect the best local acceleration backend for the current OS.
    /// Users can override with `REELBRIEF_WHISPER_BACKEND=vulkan|openvino|directml|coreml|cpu`.
    pub fn detect() -> Self {
        if let Ok(override_val) = env::var("REELBRIEF_WHISPER_BACKEND") {
            match override_val.trim().to_ascii_lowercase().as_str() {
                "coreml" | "metal" | "coreml-metal" => return Self::CoreMlMetal,
                "vulkan" => return Self::Vulkan,
                "openvino" => return Self::OpenVino,
                "directml" => return Self::DirectMl,
                "cpu" => return Self::Cpu,
                _ => {}
            }
        }

        #[cfg(target_os = "macos")]
        {
            Self::CoreMlMetal
        }

        #[cfg(target_os = "windows")]
        {
            if env::var_os("OPENVINO_DIR").is_some() {
                Self::OpenVino
            } else if Path::new("C:\\Windows\\System32\\vulkan-1.dll").exists() {
                Self::Vulkan
            } else if Path::new("C:\\Windows\\System32\\DirectML.dll").exists() {
                Self::DirectMl
            } else {
                Self::Cpu
            }
        }

        #[cfg(target_os = "linux")]
        {
            if env::var_os("OPENVINO_DIR").is_some() {
                Self::OpenVino
            } else if Path::new("/dev/dri").exists() {
                Self::Vulkan
            } else {
                Self::Cpu
            }
        }

        #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
        {
            Self::Cpu
        }
    }

    /// Extra flags passed to `whisper-cli` for this backend.
    pub fn cli_args(self) -> Vec<&'static str> {
        match self {
            Self::CoreMlMetal | Self::Vulkan | Self::DirectMl => Vec::new(),
            Self::OpenVino => vec!["--ov-e-device", "NPU"],
            Self::Cpu => vec!["--no-gpu"],
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WhisperConfig {
    pub binary_path: Option<PathBuf>,
    pub model_path: PathBuf,
    pub language: String,
    pub threads: Option<usize>,
    pub backend: HardwareBackend,
}

impl Default for WhisperConfig {
    fn default() -> Self {
        Self {
            binary_path: None,
            model_path: default_model_path(),
            language: "en".to_string(),
            threads: None,
            backend: HardwareBackend::detect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TranscriptSegment {
    pub start_sec: f64,
    pub end_sec: f64,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CoalescedMoment {
    pub start_sec: f64,
    pub end_sec: f64,
    pub text: String,
}

/// Default local model path per OS (`ggml-base.en.bin`).
pub fn default_model_path() -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        if let Ok(local_app_data) = env::var("LOCALAPPDATA") {
            return PathBuf::from(local_app_data)
                .join("ReelBrief")
                .join("models")
                .join("ggml-base.en.bin");
        }
    }

    #[cfg(target_os = "macos")]
    {
        if let Ok(home) = env::var("HOME") {
            return PathBuf::from(home)
                .join("Library")
                .join("Application Support")
                .join("ReelBrief")
                .join("models")
                .join("ggml-base.en.bin");
        }
    }

    #[cfg(target_os = "linux")]
    {
        if let Ok(xdg) = env::var("XDG_DATA_HOME") {
            if !xdg.is_empty() {
                return PathBuf::from(xdg)
                    .join("reelbrief")
                    .join("models")
                    .join("ggml-base.en.bin");
            }
        }
        if let Ok(home) = env::var("HOME") {
            return PathBuf::from(home)
                .join(".local")
                .join("share")
                .join("reelbrief")
                .join("models")
                .join("ggml-base.en.bin");
        }
    }

    PathBuf::from("models").join("ggml-base.en.bin")
}

/// Find `whisper-cli` in an explicit path, `PATH`, or common OS install directories.
pub fn resolve_whisper_binary(explicit: Option<&Path>) -> Option<PathBuf> {
    if let Some(path) = explicit {
        if path.is_file() {
            return Some(path.to_path_buf());
        }
    }

    let names: &[&str] = if cfg!(windows) {
        &["whisper-cli.exe", "whisper.exe"]
    } else {
        &["whisper-cli", "whisper-cpp"]
    };

    if let Some(path_var) = env::var_os("PATH") {
        for dir in env::split_paths(&path_var) {
            for name in names {
                let candidate = dir.join(name);
                if candidate.is_file() {
                    return Some(candidate);
                }
            }
        }
    }

    let fallbacks: &[&str] = if cfg!(target_os = "macos") {
        &["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"]
    } else if cfg!(target_os = "linux") {
        &["/usr/local/bin/whisper-cli", "/usr/bin/whisper-cli"]
    } else {
        &[]
    };

    for candidate in fallbacks {
        let path = PathBuf::from(candidate);
        if path.is_file() {
            return Some(path);
        }
    }

    None
}

/// Run local `whisper-cli` on a 16kHz mono WAV file and parse the JSON segments.
pub fn transcribe_wav(
    wav_path: &Path,
    config: &WhisperConfig,
) -> Result<Vec<TranscriptSegment>, WhisperError> {
    let binary = resolve_whisper_binary(config.binary_path.as_deref())
        .ok_or(WhisperError::BinaryNotFound)?;
    if !config.model_path.is_file() {
        return Err(WhisperError::ModelNotFound(config.model_path.clone()));
    }

    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let out_prefix = env::temp_dir().join(format!("reelbrief-whisper-{nonce}"));
    let json_path = PathBuf::from(format!("{}.json", out_prefix.display()));

    let mut cmd = Command::new(&binary);
    cmd.arg("-m")
        .arg(&config.model_path)
        .arg("-f")
        .arg(wav_path)
        .arg("-l")
        .arg(&config.language)
        .arg("-oj")
        .arg("-of")
        .arg(&out_prefix);

    if let Some(threads) = config.threads {
        cmd.arg("-t").arg(threads.to_string());
    }
    for flag in config.backend.cli_args() {
        cmd.arg(flag);
    }

    let output = cmd.output()?;
    if !output.status.success() {
        let _ = fs::remove_file(&json_path);
        return Err(WhisperError::ExecutionFailed {
            code: output.status.code(),
            stderr: String::from_utf8_lossy(&output.stderr).trim().to_string(),
        });
    }

    let raw_json = fs::read_to_string(&json_path)?;
    let _ = fs::remove_file(&json_path);
    parse_whisper_json(&raw_json)
}

#[derive(Debug, Deserialize)]
struct WhisperJsonOutput {
    #[serde(default)]
    transcription: Vec<WhisperJsonItem>,
}

#[derive(Debug, Deserialize)]
struct WhisperJsonItem {
    offsets: Option<WhisperOffsets>,
    timestamps: Option<WhisperTimestamps>,
    #[serde(default)]
    text: String,
}

#[derive(Debug, Deserialize)]
struct WhisperOffsets {
    from: u64,
    to: u64,
}

#[derive(Debug, Deserialize)]
struct WhisperTimestamps {
    from: String,
    to: String,
}

/// Parse `whisper-cli -oj` JSON into clean transcript segments.
pub fn parse_whisper_json(json: &str) -> Result<Vec<TranscriptSegment>, WhisperError> {
    let parsed: WhisperJsonOutput = serde_json::from_str(json)?;
    let mut segments = Vec::with_capacity(parsed.transcription.len());

    for item in parsed.transcription {
        let cleaned = clean_transcript_text(&item.text);
        if cleaned.is_empty() {
            continue;
        }

        let (start_sec, end_sec) = if let Some(offsets) = item.offsets {
            (offsets.from as f64 / 1000.0, offsets.to as f64 / 1000.0)
        } else if let Some(ts) = item.timestamps {
            (
                parse_srt_timestamp(&ts.from).unwrap_or(0.0),
                parse_srt_timestamp(&ts.to).unwrap_or(0.0),
            )
        } else {
            (0.0, 0.0)
        };

        segments.push(TranscriptSegment {
            start_sec,
            end_sec: end_sec.max(start_sec),
            text: cleaned,
        });
    }

    Ok(segments)
}

/// Coalesce short speech fragments into coherent feedback moments.
pub fn coalesce_segments(
    segments: &[TranscriptSegment],
    max_gap_sec: f64,
    max_duration_sec: f64,
) -> Vec<CoalescedMoment> {
    let mut result: Vec<CoalescedMoment> = Vec::new();

    for seg in segments {
        let text = seg.text.trim();
        if text.is_empty() {
            continue;
        }

        if let Some(last) = result.last_mut() {
            let gap = seg.start_sec - last.end_sec;
            let combined_duration = seg.end_sec - last.start_sec;
            if gap <= max_gap_sec && combined_duration <= max_duration_sec {
                last.end_sec = seg.end_sec.max(last.end_sec);
                if !last.text.ends_with(' ') {
                    last.text.push(' ');
                }
                last.text.push_str(text);
                continue;
            }
        }

        result.push(CoalescedMoment {
            start_sec: seg.start_sec,
            end_sec: seg.end_sec,
            text: text.to_string(),
        });
    }

    result
}

fn clean_transcript_text(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let upper = trimmed.to_ascii_uppercase();
    if upper == "[BLANK_AUDIO]" || upper == "(MUSIC)" || upper == "[SILENCE]" {
        return String::new();
    }
    trimmed.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn parse_srt_timestamp(raw: &str) -> Option<f64> {
    let normalized = raw.trim().replace(',', ".");
    let mut parts = normalized.split(':');
    let hours: f64 = parts.next()?.parse().ok()?;
    let minutes: f64 = parts.next()?.parse().ok()?;
    let seconds: f64 = parts.next()?.parse().ok()?;
    Some(hours * 3600.0 + minutes * 60.0 + seconds)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_whisper_json_offsets_and_filters_blank_audio() {
        let sample = r#"{
            "transcription": [
                { "offsets": { "from": 0, "to": 1200 }, "text": " [BLANK_AUDIO] " },
                { "offsets": { "from": 1500, "to": 4200 }, "text": " The save button is clipped. " },
                { "timestamps": { "from": "00:00:05,000", "to": "00:00:07,500" }, "text": "Move it left." }
            ]
        }"#;

        let segments = parse_whisper_json(sample).expect("valid whisper json");
        assert_eq!(segments.len(), 2);
        assert_eq!(segments[0].start_sec, 1.5);
        assert_eq!(segments[0].end_sec, 4.2);
        assert_eq!(segments[0].text, "The save button is clipped.");
        assert_eq!(segments[1].start_sec, 5.0);
        assert_eq!(segments[1].end_sec, 7.5);
    }

    #[test]
    fn coalesces_nearby_segments_within_gap_and_duration() {
        let segments = vec![
            TranscriptSegment {
                start_sec: 1.0,
                end_sec: 3.0,
                text: "First part.".to_string(),
            },
            TranscriptSegment {
                start_sec: 4.0,
                end_sec: 6.0,
                text: "Second part.".to_string(),
            },
            TranscriptSegment {
                start_sec: 12.0,
                end_sec: 14.0,
                text: "Separate thought.".to_string(),
            },
        ];

        let moments = coalesce_segments(&segments, 1.8, 18.0);
        assert_eq!(moments.len(), 2);
        assert_eq!(moments[0].start_sec, 1.0);
        assert_eq!(moments[0].end_sec, 6.0);
        assert_eq!(moments[0].text, "First part. Second part.");
        assert_eq!(moments[1].start_sec, 12.0);
        assert_eq!(moments[1].text, "Separate thought.");
    }

    #[test]
    fn cpu_backend_emits_no_gpu_flag() {
        assert_eq!(HardwareBackend::Cpu.cli_args(), vec!["--no-gpu"]);
        assert_eq!(
            HardwareBackend::OpenVino.cli_args(),
            vec!["--ov-e-device", "NPU"]
        );
        assert!(HardwareBackend::Vulkan.cli_args().is_empty());
    }
}
