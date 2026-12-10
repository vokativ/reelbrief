use crate::models::TranscriptWord;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::env;
use std::fmt;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{LazyLock, Mutex};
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
            } else if Path::new("C:\\Windows\\System32\\vulkan-1.dll").exists()
                && resolve_whisper_binary(None)
                    .map_or(true, |bin| build_has_vulkan(&bin))
            {
                Self::Vulkan
            } else {
                // whisper.cpp has no DirectML backend: without a Vulkan build it runs on the CPU.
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

/// Whether the `whisper-cli` at `binary` ships a Vulkan GPU backend (`ggml-vulkan.dll` next to it).
/// CPU-only builds (e.g. the Microsoft Store package) lack it. Without a parent folder, assume yes.
#[cfg_attr(not(target_os = "windows"), allow(dead_code))]
fn build_has_vulkan(binary: &Path) -> bool {
    binary
        .parent()
        .map_or(true, |dir| dir.join("ggml-vulkan.dll").is_file())
}

pub use crate::models::TranscriptSegment;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WhisperConfig {
    pub binary_path: Option<PathBuf>,
    pub model_path: PathBuf,
    /// Spoken language (`en`, `de`, or a BCP-47 id like `sr-RS`). `None` = auto-detect.
    /// English-only models (`*.en.*`) always use `en`.
    pub language: Option<String>,
    /// Optional vocabulary hint passed to whisper as `--prompt` (app and screen names).
    pub prompt: Option<String>,
    pub threads: Option<usize>,
    pub backend: HardwareBackend,
}

impl Default for WhisperConfig {
    fn default() -> Self {
        Self {
            binary_path: None,
            model_path: default_model_path(),
            language: None,
            prompt: None,
            threads: None,
            backend: HardwareBackend::detect(),
        }
    }
}

impl WhisperConfig {
    /// The whisper `-l` value: `en` for English-only models, else the language code, else `auto`.
    pub fn language_arg(&self) -> String {
        let file_name = self
            .model_path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default();
        if file_name.contains(".en.") {
            return "en".to_string();
        }
        self.language_code().unwrap_or_else(|| "auto".to_string())
    }

    /// The language code part of `language` (`sr-RS` -> `sr`), if one was given.
    pub fn language_code(&self) -> Option<String> {
        let raw = self.language.as_deref()?.trim();
        let code = raw
            .split(['-', '_'])
            .next()
            .unwrap_or(raw)
            .to_ascii_lowercase();
        (!code.is_empty()).then_some(code)
    }

    /// Engine name shown in transcript.md / session.json, e.g. `whisper.cpp (ggml-base.en.bin)`.
    pub fn engine_name(&self) -> String {
        let model = self
            .model_path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_else(|| "model".to_string());
        format!("whisper.cpp ({model})")
    }
}

/// File name of the default voice model.
pub const DEFAULT_MODEL_FILE: &str = "ggml-base.en.bin";

/// The voice model to use when none is given: the one that ships with the app (`models\` next to the
/// running program, as in the Microsoft Store package) if it is there, else the per-user one
/// ([`user_model_path`]).
pub fn default_model_path() -> PathBuf {
    default_model_path_in(crate::deps::exe_dir().as_deref())
}

/// [`default_model_path`] for a program in `exe_dir`.
fn default_model_path_in(exe_dir: Option<&Path>) -> PathBuf {
    exe_dir
        .map(|dir| dir.join("models").join(DEFAULT_MODEL_FILE))
        .filter(|bundled| bundled.is_file())
        .unwrap_or_else(user_model_path)
}

/// Per-user voice model path per OS (`ggml-base.en.bin`): where the download command puts it.
pub fn user_model_path() -> PathBuf {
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

/// File name of the optional silence detector model that sits next to the voice model.
pub const VAD_MODEL_FILE: &str = "ggml-silero-v5.1.2.bin";

/// Where the silence detector model lives: next to the default voice model (the bundled `models\`
/// folder or the per-user one), whatever voice model is used.
pub fn default_vad_model_path() -> PathBuf {
    default_vad_model_path_in(crate::deps::exe_dir().as_deref())
}

fn default_vad_model_path_in(exe_dir: Option<&Path>) -> PathBuf {
    default_model_path_in(exe_dir).with_file_name(VAD_MODEL_FILE)
}

/// The silence detector model when it is installed (a non-empty file), else `None`.
pub fn installed_vad_model() -> Option<PathBuf> {
    let path = default_vad_model_path();
    fs::metadata(&path)
        .is_ok_and(|meta| meta.is_file() && meta.len() > 0)
        .then_some(path)
}

/// Whether this `whisper-cli` knows `--vad` (older builds do not). Asked once per binary; a failed
/// check counts as "no".
fn supports_vad(binary: &Path) -> bool {
    static CACHE: LazyLock<Mutex<HashMap<PathBuf, bool>>> = LazyLock::new(Default::default);
    if let Some(known) = CACHE.lock().ok().and_then(|c| c.get(binary).copied()) {
        return known;
    }
    let supported = Command::new(binary)
        .arg("--help")
        .output()
        .map(|out| {
            String::from_utf8_lossy(&out.stdout).contains("--vad")
                || String::from_utf8_lossy(&out.stderr).contains("--vad")
        })
        .unwrap_or(false);
    if let Ok(mut cache) = CACHE.lock() {
        cache.insert(binary.to_path_buf(), supported);
    }
    supported
}

/// The silence detector model to pass to this `whisper-cli`: only when the model is installed and the
/// binary supports it.
fn vad_model_for(binary: &Path) -> Option<PathBuf> {
    installed_vad_model().filter(|_| supports_vad(binary))
}

/// Find `whisper-cli`: an explicit path first, then the same lookup `reelbrief-cli doctor` uses.
pub fn resolve_whisper_binary(explicit: Option<&Path>) -> Option<PathBuf> {
    if let Some(path) = explicit {
        if path.is_file() {
            return Some(path.to_path_buf());
        }
    }

    crate::deps::find_whisper_cli()
}

/// Run local `whisper-cli` on a 16kHz mono WAV file with one word per segment (`-ml 1 -sow`) so every
/// word gets its own timestamp. Returns the words and the language Whisper actually used (the detected
/// one when the language was left on auto-detect).
pub fn transcribe_words(
    wav_path: &Path,
    config: &WhisperConfig,
) -> Result<(Vec<TranscriptWord>, Option<String>), WhisperError> {
    let (segments, language) = run_whisper(wav_path, config, true)?;
    Ok((words_from_word_segments(&segments), language))
}

/// Run local `whisper-cli` on a 16kHz mono WAV file and parse the JSON segments (sentence-level).
pub fn transcribe_wav(
    wav_path: &Path,
    config: &WhisperConfig,
) -> Result<Vec<TranscriptSegment>, WhisperError> {
    run_whisper(wav_path, config, false).map(|(segments, _)| segments)
}

/// The `whisper-cli` arguments (without the binary) for one run. `vad_model` turns on the silence
/// detector so word times stay right around pauses; the caller passes it only when it can be used.
pub fn whisper_args(
    wav_path: &Path,
    out_prefix: &Path,
    config: &WhisperConfig,
    word_level: bool,
    vad_model: Option<&Path>,
) -> Vec<String> {
    let mut args: Vec<String> = vec![
        "-m".into(),
        config.model_path.to_string_lossy().into(),
        "-f".into(),
        wav_path.to_string_lossy().into(),
        "-oj".into(),
    ];
    if word_level {
        args.extend(["-ml".into(), "1".into(), "-sow".into()]);
    }
    args.extend(["-of".into(), out_prefix.to_string_lossy().into()]);
    args.extend(["-l".into(), config.language_arg()]);
    if let Some(prompt) = config.prompt.as_deref().filter(|p| !p.trim().is_empty()) {
        args.extend(["--prompt".into(), prompt.to_string()]);
    }
    if let Some(threads) = config.threads {
        args.extend(["-t".into(), threads.to_string()]);
    }
    args.extend(config.backend.cli_args().into_iter().map(String::from));
    if let Some(vad_model) = vad_model {
        args.extend([
            "--vad".into(),
            "-vm".into(),
            vad_model.to_string_lossy().into(),
        ]);
    }
    args
}

fn run_whisper(
    wav_path: &Path,
    config: &WhisperConfig,
    word_level: bool,
) -> Result<(Vec<TranscriptSegment>, Option<String>), WhisperError> {
    let binary = resolve_whisper_binary(config.binary_path.as_deref())
        .ok_or(WhisperError::BinaryNotFound)?;
    if !config.model_path.is_file() {
        return Err(WhisperError::ModelNotFound(config.model_path.clone()));
    }
    let vad_model = vad_model_for(&binary);

    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    // Beside the input, which sits in the caller's private per-run folder, not the shared temp dir.
    let out_prefix = wav_path.with_file_name(format!("whisper-out-{}-{nonce}", std::process::id()));
    let json_path = PathBuf::from(format!("{}.json", out_prefix.display()));

    let mut attempt = run_whisper_once(
        &binary,
        wav_path,
        &out_prefix,
        &json_path,
        config,
        word_level,
        vad_model.as_deref(),
    );
    // A damaged silence-detector file must never break transcription: try once without it.
    if attempt.is_err() && vad_model.is_some() {
        eprintln!("whisper-cli failed with the silence detector; retrying without it");
        attempt = run_whisper_once(
            &binary,
            wav_path,
            &out_prefix,
            &json_path,
            config,
            word_level,
            None,
        );
    }
    let raw_json = attempt?;
    let language = parse_whisper_language(&raw_json).or_else(|| {
        let requested = config.language_arg();
        (requested != "auto").then_some(requested)
    });
    Ok((parse_whisper_json(&raw_json)?, language))
}

/// One `whisper-cli` run; returns its JSON text only if it exited cleanly and the JSON is valid.
fn run_whisper_once(
    binary: &Path,
    wav_path: &Path,
    out_prefix: &Path,
    json_path: &Path,
    config: &WhisperConfig,
    word_level: bool,
    vad_model: Option<&Path>,
) -> Result<String, WhisperError> {
    let _ = fs::remove_file(json_path);
    let output = Command::new(binary)
        .args(whisper_args(
            wav_path, out_prefix, config, word_level, vad_model,
        ))
        .output()?;
    if !output.status.success() {
        let _ = fs::remove_file(json_path);
        return Err(WhisperError::ExecutionFailed {
            code: output.status.code(),
            stderr: String::from_utf8_lossy(&output.stderr).trim().to_string(),
        });
    }
    let raw_json = fs::read_to_string(json_path);
    let _ = fs::remove_file(json_path);
    let raw_json = raw_json?;
    parse_whisper_json(&raw_json)?;
    Ok(raw_json)
}

/// The language whisper reports in `-oj` output (`result.language`, e.g. `en`).
pub fn parse_whisper_language(json: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(json).ok()?;
    let code = value.get("result")?.get("language")?.as_str()?.trim();
    (!code.is_empty()).then(|| code.to_ascii_lowercase())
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

/// Converts one-word-per-segment output into words. Punctuation-only tokens (e.g. a lone ".") are
/// attached to the previous word so sentence detection still works.
pub fn words_from_word_segments(segments: &[TranscriptSegment]) -> Vec<TranscriptWord> {
    let mut words: Vec<TranscriptWord> = Vec::new();
    for seg in segments {
        let pieces: Vec<&str> = seg.text.split(' ').filter(|p| !p.is_empty()).collect();
        if pieces.is_empty() {
            continue;
        }
        let span = (seg.end_sec - seg.start_sec).max(0.01) / pieces.len() as f64;
        for (i, piece) in pieces.iter().enumerate() {
            let punctuation_only = piece.chars().all(crate::segmenter::is_punctuation);
            if punctuation_only {
                if let Some(last) = words.last_mut() {
                    last.end_sec = last.end_sec.max(seg.end_sec);
                    last.text.push_str(piece);
                    continue;
                }
            }
            let start = seg.start_sec + i as f64 * span;
            words.push(TranscriptWord::new(start, start + span, *piece));
        }
    }
    words
}

fn clean_transcript_text(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    const IGNORED: &[&str] = &[
        "[BLANK_AUDIO]",
        "(BLANK_AUDIO)",
        "[SILENCE]",
        "(SILENCE)",
        "[MUSIC]",
        "(MUSIC)",
        "[INAUDIBLE]",
        "(INAUDIBLE)",
    ];
    let upper = trimmed.to_ascii_uppercase();
    if IGNORED.contains(&upper.as_str()) {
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
    fn vulkan_build_requires_ggml_vulkan_dll() {
        let dir = std::env::temp_dir().join(format!("rb_vk_test_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let bin = dir.join("whisper-cli.exe");
        std::fs::write(&bin, b"").unwrap();
        std::fs::write(dir.join("ggml-cpu-x64.dll"), b"").unwrap();
        assert!(!build_has_vulkan(&bin));
        std::fs::write(dir.join("ggml-vulkan.dll"), b"").unwrap();
        assert!(build_has_vulkan(&bin));
        let _ = std::fs::remove_dir_all(&dir);
    }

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
    fn word_segments_become_words_with_punctuation_attached() {
        let sample = r#"{"transcription": [
            {"offsets": {"from": 0, "to": 400}, "text": " The"},
            {"offsets": {"from": 400, "to": 900}, "text": " button"},
            {"offsets": {"from": 900, "to": 1000}, "text": "."},
            {"offsets": {"from": 1000, "to": 1100}, "text": " [BLANK_AUDIO]"},
            {"offsets": {"from": 2000, "to": 2600}, "text": " Flag"},
            {"offsets": {"from": 2600, "to": 3000}, "text": " this!"}
        ]}"#;
        let words = words_from_word_segments(&parse_whisper_json(sample).unwrap());
        let texts: Vec<_> = words.iter().map(|w| w.text.as_str()).collect();
        assert_eq!(texts, vec!["The", "button.", "Flag", "this!"]);
        assert_eq!(words[1].start_sec, 0.4);
        assert_eq!(words[1].end_sec, 1.0);
        assert_eq!(words[2].start_sec, 2.0);
    }

    #[test]
    fn language_comes_from_whisper_output() {
        let json = r#"{"result":{"language":"DE"},"transcription":[]}"#;
        assert_eq!(parse_whisper_language(json).as_deref(), Some("de"));
        assert_eq!(parse_whisper_language(r#"{"transcription":[]}"#), None);
    }

    #[test]
    fn whisper_args_use_word_timing_language_and_prompt() {
        let mut config = WhisperConfig {
            model_path: PathBuf::from("/m/ggml-base.en.bin"),
            language: Some("de-DE".into()),
            prompt: Some("Checkout, Settings".into()),
            backend: HardwareBackend::Vulkan,
            ..WhisperConfig::default()
        };
        let args = whisper_args(Path::new("a.wav"), Path::new("out"), &config, true, None);
        let joined = args.join(" ");
        assert!(joined.contains("-oj -ml 1 -sow -of out"));
        assert!(
            joined.contains("-l en"),
            "English-only model forces en: {joined}"
        );
        assert!(args
            .windows(2)
            .any(|w| w[0] == "--prompt" && w[1] == "Checkout, Settings"));

        config.model_path = PathBuf::from("/m/ggml-small.bin");
        assert_eq!(config.language_arg(), "de");
        config.language = None;
        assert_eq!(config.language_arg(), "auto");
        assert_eq!(config.engine_name(), "whisper.cpp (ggml-small.bin)");
    }

    #[test]
    fn whisper_args_add_the_silence_detector_only_when_given_a_model() {
        let config = WhisperConfig {
            model_path: PathBuf::from("/m/ggml-base.en.bin"),
            ..WhisperConfig::default()
        };
        let without = whisper_args(Path::new("a.wav"), Path::new("out"), &config, true, None);
        assert!(!without.iter().any(|a| a == "--vad" || a == "-vm"));

        let vad = Path::new("/m/ggml-silero-v5.1.2.bin");
        let with = whisper_args(
            Path::new("a.wav"),
            Path::new("out"),
            &config,
            true,
            Some(vad),
        );
        assert!(with
            .windows(3)
            .any(|w| w[0] == "--vad" && w[1] == "-vm" && w[2] == "/m/ggml-silero-v5.1.2.bin"));
        // everything else is unchanged
        let rest: Vec<_> = with.iter().take(without.len()).collect();
        assert_eq!(rest, without.iter().collect::<Vec<_>>());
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

    #[test]
    fn the_bundled_models_folder_wins_when_it_has_the_voice_model() {
        let exe_dir =
            std::env::temp_dir().join(format!("reelbrief-bundle-test-{}", std::process::id()));
        let models = exe_dir.join("models");
        let _ = fs::remove_dir_all(&exe_dir);
        fs::create_dir_all(&models).unwrap();

        // An empty bundle folder (or none at all) falls back to the per-user model
        assert_eq!(default_model_path_in(Some(&exe_dir)), user_model_path());
        assert_eq!(default_model_path_in(None), user_model_path());

        fs::write(models.join(DEFAULT_MODEL_FILE), b"lmgg").unwrap();
        assert_eq!(
            default_model_path_in(Some(&exe_dir)),
            models.join(DEFAULT_MODEL_FILE)
        );
        // The silence detector is looked for next to whichever voice model is used
        assert_eq!(
            default_vad_model_path_in(Some(&exe_dir)),
            models.join(VAD_MODEL_FILE)
        );
        assert_eq!(
            default_vad_model_path_in(None),
            user_model_path().with_file_name(VAD_MODEL_FILE)
        );
        let _ = fs::remove_dir_all(&exe_dir);
    }
}
