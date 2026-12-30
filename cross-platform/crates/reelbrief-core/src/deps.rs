use crate::whisper::{self, HardwareBackend};
use serde::{Deserialize, Serialize};
use std::env;
use std::ffi::OsStr;
use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

/// Plain-words name of ffmpeg lacking the HEVC/H.264 decoders in missing-item lists.
const VIDEO_CODECS_LABEL: &str = "video codecs (H.265)";
/// Plain-words name of the voice model in missing-item lists.
const VOICE_MODEL_LABEL: &str = "voice model";
const VOICE_MODEL_URL: &str =
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin";
const VOICE_MODEL_SIZE: &str = "~148 MB";
/// Optional silence detector model (better word timing around pauses), stored next to the voice model.
const SILENCE_DETECTOR_URL: &str =
    "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin";
/// SHA-256 of the silence detector model (885098 bytes). The download command checks it.
const SILENCE_DETECTOR_SHA256: &str =
    "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum HostOs {
    Windows,
    Linux,
    MacOs,
    Other,
}

impl fmt::Display for HostOs {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Windows => write!(f, "Windows"),
            Self::Linux => write!(f, "Linux"),
            Self::MacOs => write!(f, "macOS"),
            Self::Other => write!(f, "Unknown OS"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PackageManager {
    Winget,
    Apt,
    Dnf,
    Pacman,
    Brew,
    Manual,
}

impl fmt::Display for PackageManager {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Winget => write!(f, "winget"),
            Self::Apt => write!(f, "apt"),
            Self::Dnf => write!(f, "dnf"),
            Self::Pacman => write!(f, "pacman"),
            Self::Brew => write!(f, "brew"),
            Self::Manual => write!(f, "manual"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DependencyStatus {
    pub os: HostOs,
    pub package_manager: PackageManager,
    /// Lowercase `ID` and `ID_LIKE` words from `/etc/os-release` (Linux only; empty when unknown).
    #[serde(default)]
    pub distro_ids: Vec<String>,
    pub has_ffmpeg: bool,
    pub has_ffprobe: bool,
    /// ffmpeg can decode H.265 (HEVC) and H.264 screen recordings. Fedora's own `ffmpeg-free` cannot.
    /// Only checked when ffmpeg is found.
    pub has_video_decoders: bool,
    pub has_whisper_cli: bool,
    /// A usable voice model (`ggml-base.en.bin`) exists at `whisper::default_model_path()`: a
    /// complete ggml file, not an empty or half-downloaded one.
    pub has_whisper_model: bool,
    /// The optional silence detector model exists next to the voice model. Not needed for readiness:
    /// without it transcription still works, only word times around pauses are less exact.
    #[serde(default)]
    pub has_vad_model: bool,
    pub has_adb: bool,
    pub has_scrcpy: bool,
}

impl DependencyStatus {
    /// True when core local feedback processing (`ffmpeg`, `ffprobe`, `whisper-cli` and the voice model) is ready.
    pub fn is_feedback_ready(&self) -> bool {
        self.has_ffmpeg
            && self.has_ffprobe
            && self.has_video_decoders
            && self.has_whisper_cli
            && self.has_whisper_model
    }

    /// ffmpeg is installed but cannot read H.265/H.264 recordings.
    fn lacks_video_decoders(&self) -> bool {
        self.has_ffmpeg && !self.has_video_decoders
    }

    /// True when Android USB screen + log capture (`adb`, `scrcpy`) is ready.
    pub fn is_android_ready(&self) -> bool {
        self.has_adb && self.has_scrcpy
    }

    /// Logical missing tools needed for Feedback mode.
    pub fn missing_feedback_tools(&self) -> Vec<&'static str> {
        let mut missing = Vec::new();
        if !self.has_ffmpeg || !self.has_ffprobe {
            missing.push("ffmpeg");
        }
        if self.lacks_video_decoders() {
            missing.push(VIDEO_CODECS_LABEL);
        }
        if !self.has_whisper_cli {
            missing.push("whisper-cli");
        }
        if !self.has_whisper_model {
            missing.push(VOICE_MODEL_LABEL);
        }
        missing
    }

    /// Logical missing tools needed for Android USB capture.
    pub fn missing_android_tools(&self) -> Vec<&'static str> {
        let mut missing = Vec::new();
        if !self.has_adb {
            missing.push("adb");
        }
        if !self.has_scrcpy {
            missing.push("scrcpy");
        }
        missing
    }

    /// Exact copy-paste native install command for missing Feedback tools.
    pub fn install_command(&self) -> Option<String> {
        self.install_command_for(false)
    }

    /// Exact copy-paste native install command for missing tools (optionally including Android tools).
    pub fn install_command_for(&self, include_android: bool) -> Option<String> {
        let missing_ffmpeg = !self.has_ffmpeg || !self.has_ffprobe;
        let missing_whisper = !self.has_whisper_cli;
        let missing_model = !self.has_whisper_model;
        let missing_adb = include_android && !self.has_adb;
        let missing_scrcpy = include_android && !self.has_scrcpy;

        let mut lines: Vec<String> = Vec::new();

        match self.package_manager {
            PackageManager::Brew => {
                let mut pkgs = Vec::new();
                if missing_ffmpeg {
                    pkgs.push("ffmpeg");
                }
                if missing_whisper {
                    pkgs.push("whisper-cpp");
                }
                if missing_adb {
                    pkgs.push("android-platform-tools");
                }
                if missing_scrcpy {
                    pkgs.push("scrcpy");
                }
                if !pkgs.is_empty() {
                    lines.push(format!("brew install {}", pkgs.join(" ")));
                }
            }
            PackageManager::Winget => {
                let mut cmds = Vec::new();
                if missing_ffmpeg {
                    cmds.push("winget install -e --id Gyan.FFmpeg");
                }
                if missing_adb {
                    cmds.push("winget install -e --id Google.PlatformTools");
                }
                if missing_scrcpy {
                    cmds.push("winget install -e --id Genymobile.scrcpy");
                }
                if !cmds.is_empty() {
                    lines.push(cmds.join(" && "));
                }
                if missing_whisper {
                    lines.push("# Download whisper-cli.exe from https://github.com/ggml-org/whisper.cpp/releases and add it to PATH".to_string());
                }
            }
            PackageManager::Apt => {
                // Debian's main repositories do not carry scrcpy (Ubuntu's do)
                let scrcpy_in_main = self.distro_ids.iter().any(|id| id == "ubuntu");
                let mut pkgs = Vec::new();
                if missing_ffmpeg {
                    pkgs.push("ffmpeg");
                }
                if missing_adb {
                    pkgs.push("adb");
                }
                if missing_scrcpy && scrcpy_in_main {
                    pkgs.push("scrcpy");
                }
                if !pkgs.is_empty() {
                    lines.push(format!("sudo apt install -y {}", pkgs.join(" ")));
                }
                if missing_scrcpy && !scrcpy_in_main {
                    lines.push(
                        "# scrcpy: Debian's own repositories may not have it; on Ubuntu run sudo apt install scrcpy, otherwise see https://github.com/Genymobile/scrcpy/blob/master/doc/linux.md"
                            .to_string(),
                    );
                }
                if missing_whisper {
                    lines.push(
                        "# whisper-cli: sudo apt install whisper.cpp-tools (Debian 14 testing, Ubuntu 26.10+); otherwise build whisper.cpp from https://github.com/ggml-org/whisper.cpp"
                            .to_string(),
                    );
                }
            }
            PackageManager::Dnf => {
                // Fedora's own `ffmpeg-free` cannot read the HEVC (H.265) recordings Macs make, so the
                // first-run guidance is the full ffmpeg from RPM Fusion (it ships ffprobe too).
                if missing_adb {
                    lines.push("sudo dnf install -y android-tools".to_string());
                }
                if missing_scrcpy {
                    // scrcpy is not in Fedora's own repositories.
                    lines.push(
                        "sudo dnf copr enable -y zeno/scrcpy && sudo dnf install -y scrcpy"
                            .to_string(),
                    );
                }
                if missing_whisper {
                    lines.push(
                        "# whisper-cli: Fedora's whisper-cpp package has no command-line tool; build whisper.cpp from https://github.com/ggml-org/whisper.cpp"
                            .to_string(),
                    );
                }
                if missing_ffmpeg || self.lacks_video_decoders() {
                    lines.push(
                        "# ffmpeg: use the full build from RPM Fusion. Fedora's ffmpeg-free cannot read H.265 recordings (the kind Macs make)."
                            .to_string(),
                    );
                    lines.push(
                        "sudo dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm"
                            .to_string(),
                    );
                    lines.push(if missing_ffmpeg {
                        "sudo dnf install -y ffmpeg --allowerasing".to_string()
                    } else {
                        "sudo dnf swap -y ffmpeg-free ffmpeg --allowerasing".to_string()
                    });
                }
            }
            PackageManager::Pacman => {
                let mut pkgs = Vec::new();
                if missing_ffmpeg {
                    pkgs.push("ffmpeg");
                }
                if missing_whisper {
                    pkgs.push("whisper-cpp");
                }
                if missing_adb {
                    pkgs.push("android-tools");
                }
                if missing_scrcpy {
                    pkgs.push("scrcpy");
                }
                if !pkgs.is_empty() {
                    lines.push(format!("sudo pacman -S --needed {}", pkgs.join(" ")));
                }
            }
            PackageManager::Manual => {
                let mut missing: Vec<&str> = self
                    .missing_feedback_tools()
                    .into_iter()
                    .filter(|tool| *tool != VOICE_MODEL_LABEL && *tool != VIDEO_CODECS_LABEL)
                    .collect();
                if include_android {
                    missing.extend(self.missing_android_tools());
                }
                if !missing.is_empty() {
                    lines.push(format!(
                        "Install {} and ensure they are on your PATH.",
                        missing.join(", ")
                    ));
                }
            }
        }

        if self.lacks_video_decoders() && self.package_manager != PackageManager::Dnf {
            lines.push(
                "# Your ffmpeg cannot read H.265 or H.264 recordings. Install a full ffmpeg build (one that includes the HEVC and H.264 decoders)."
                    .to_string(),
            );
        }

        if missing_model {
            lines.push(self.model_download_command());
        }

        if lines.is_empty() {
            None
        } else {
            Some(lines.join("\n"))
        }
    }

    /// Copy-paste command that downloads the voice model to `whisper::default_model_path()`. It saves
    /// to a temporary file made just for this download, checks its SHA-256 against the published
    /// checksum, and only then moves it into place, so an error page, a half-finished or a damaged
    /// download is never mistaken for the model (and a second download at the same time cannot clash).
    pub fn model_download_command(&self) -> String {
        self.download_command(
            &whisper::default_model_path(),
            VOICE_MODEL_URL,
            VOICE_MODEL_SHA256,
            "voice model",
        )
    }

    /// Same safe download for the optional silence detector model, saved next to the voice model.
    pub fn vad_model_download_command(&self) -> String {
        self.download_command(
            &whisper::default_vad_model_path(),
            SILENCE_DETECTOR_URL,
            SILENCE_DETECTOR_SHA256,
            "silence detector",
        )
    }

    /// Download `url` to `path` through a temporary file, moving it into place only after its SHA-256
    /// matches `sha`. `what` names the file in the Windows error message.
    fn download_command(&self, path: &Path, url: &str, sha: &str, what: &str) -> String {
        let dir = path.parent().unwrap_or_else(|| Path::new("."));
        if self.os == HostOs::Windows {
            format!(
                "New-Item -ItemType Directory -Force \"{dir}\"; $part = \"{path}.\" + [guid]::NewGuid().ToString('N') + \".part\"; try {{ Invoke-WebRequest -Uri {url} -OutFile $part -ErrorAction Stop; if ((Get-FileHash -Algorithm SHA256 $part).Hash -ne '{sha}') {{ throw 'The downloaded {what} is damaged (its checksum does not match). Run this again.' }}; Move-Item -Force $part \"{path}\" }} catch {{ Remove-Item -Force $part -ErrorAction SilentlyContinue; throw }}",
                dir = dir.display(),
                path = path.display()
            )
        } else {
            // macOS has `shasum`, not `sha256sum`
            let hasher = if self.os == HostOs::MacOs {
                "shasum -a 256"
            } else {
                "sha256sum"
            };
            format!(
                "mkdir -p \"{dir}\" && sh -c 'part=$(mktemp \"$1.XXXXXX\") || exit 1; if curl -fL -o \"$part\" \"$2\" && echo \"$3  $part\" | $4 -c - && mv \"$part\" \"$1\"; then exit 0; fi; rm -f \"$part\"; exit 1' sh \"{path}\" {url} {sha} '{hasher}'",
                dir = dir.display(),
                path = path.display()
            )
        }
    }

    /// Ready-to-paste prompt for an AI coding agent tailored to this OS and missing tools.
    pub fn ai_install_prompt(&self) -> Option<String> {
        let missing = self.missing_feedback_tools();
        if missing.is_empty() {
            return None;
        }

        let tools_list = missing.join(", ");
        let pm_hint = match self.package_manager {
            PackageManager::Manual => "my system package manager".to_string(),
            pm => pm.to_string(),
        };

        let mut prompt = format!(
            "Install the missing local tools for ReelBrief on {} using {}: {}. Ensure they are on my PATH and verify with `reelbrief-cli doctor`.",
            self.os, pm_hint, tools_list
        );
        if !self.has_whisper_model {
            prompt.push_str(&format!(
                " The voice model is a {} file; download it with: `{}`",
                VOICE_MODEL_SIZE,
                self.model_download_command()
            ));
        }
        Some(prompt)
    }

    /// Crisp, Hemingway-style status report for `reelbrief-cli doctor`.
    pub fn format_doctor_report(&self) -> String {
        let mut out = String::new();
        out.push_str("ReelBrief Doctor\n");
        out.push_str("================\n");
        out.push_str(&format!(
            "System: {} ({})\n\n",
            self.os, self.package_manager
        ));

        out.push_str("Tools:\n");
        out.push_str(&format!("  {} ffmpeg\n", check_mark(self.has_ffmpeg)));
        out.push_str(&format!("  {} ffprobe\n", check_mark(self.has_ffprobe)));
        if self.has_ffmpeg {
            out.push_str(&format!(
                "  {} ffmpeg can read H.265 and H.264 recordings\n",
                check_mark(self.has_video_decoders)
            ));
        }
        out.push_str(&format!(
            "  {} whisper-cli\n",
            check_mark(self.has_whisper_cli)
        ));
        out.push_str(&format!(
            "  {} voice model (ggml-base.en.bin, {})\n",
            check_mark(self.has_whisper_model),
            VOICE_MODEL_SIZE
        ));
        out.push_str(&format!(
            "  {} adb (optional: Android logs)\n",
            check_mark(self.has_adb)
        ));
        out.push_str(&format!(
            "  {} scrcpy (optional: Android screen)\n",
            check_mark(self.has_scrcpy)
        ));
        out.push_str(&format!(
            "  {} silence detector (optional: better word timing, ggml-silero-v5.1.2.bin)\n\n",
            if self.has_vad_model { "[OK]" } else { "[--]" }
        ));

        out.push_str("Modes:\n");
        if self.is_feedback_ready() {
            out.push_str("  [OK] Feedback & Screenshots: Ready\n");
        } else {
            out.push_str(&format!(
                "  [!!] Feedback & Screenshots: Missing {}\n",
                self.missing_feedback_tools().join(", ")
            ));
        }

        if self.is_android_ready() {
            out.push_str("  [OK] Android USB Mode: Ready\n");
        } else {
            out.push_str(&format!(
                "  [--] Android USB Mode: Optional — missing {}\n",
                self.missing_android_tools().join(", ")
            ));
        }

        if let Some(cmd) = self.install_command() {
            out.push_str("\nInstall missing tools:\n");
            for line in cmd.lines() {
                out.push_str(&format!("  {line}\n"));
            }
        }

        if !self.has_vad_model {
            out.push_str("\nOptional: download the silence detector for better word timing:\n");
            out.push_str(&format!("  {}\n", self.vad_model_download_command()));
        }

        if let Some(prompt) = self.ai_install_prompt() {
            out.push_str("\nPaste to your AI agent:\n");
            out.push_str(&format!("  \"{prompt}\"\n"));
        }

        if self.is_feedback_ready() {
            out.push_str("\nEverything needed for local feedback notes is ready.\n");
        }

        out
    }
}

fn check_mark(ok: bool) -> &'static str {
    if ok {
        "[OK]"
    } else {
        "[!!]"
    }
}

/// Detect the current host operating system.
pub fn detect_host_os() -> HostOs {
    #[cfg(target_os = "windows")]
    {
        HostOs::Windows
    }
    #[cfg(target_os = "linux")]
    {
        HostOs::Linux
    }
    #[cfg(target_os = "macos")]
    {
        HostOs::MacOs
    }
    #[cfg(not(any(target_os = "windows", target_os = "linux", target_os = "macos")))]
    {
        HostOs::Other
    }
}

/// Detect the host package manager via fast filesystem checks (zero subprocesses).
pub fn detect_package_manager(os: HostOs) -> PackageManager {
    match os {
        HostOs::Windows => PackageManager::Winget,
        HostOs::MacOs => PackageManager::Brew,
        HostOs::Linux => {
            if Path::new("/usr/bin/apt-get").is_file() {
                PackageManager::Apt
            } else if Path::new("/usr/bin/dnf").is_file() {
                PackageManager::Dnf
            } else if Path::new("/usr/bin/pacman").is_file() {
                PackageManager::Pacman
            } else {
                PackageManager::Manual
            }
        }
        HostOs::Other => PackageManager::Manual,
    }
}

/// Where each tool was found (`None` = missing) and where the two models are expected.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FoundPaths {
    pub ffmpeg: Option<PathBuf>,
    pub ffprobe: Option<PathBuf>,
    pub whisper_cli: Option<PathBuf>,
    pub adb: Option<PathBuf>,
    pub scrcpy: Option<PathBuf>,
    /// The voice model the engine would use ([`whisper::default_model_path`]), present or not.
    pub voice_model: PathBuf,
    /// The silence detector model path ([`whisper::default_vad_model_path`]), present or not.
    pub vad_model: PathBuf,
}

/// [`check_dependencies`] with the paths that were found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Inspection {
    pub status: DependencyStatus,
    pub paths: FoundPaths,
}

/// Check the app's own folder, `PATH` and common OS install locations for ReelBrief's local tools.
pub fn check_dependencies() -> DependencyStatus {
    inspect_dependencies().status
}

/// Same checks as [`check_dependencies`], keeping where everything was found.
pub fn inspect_dependencies() -> Inspection {
    let os = detect_host_os();
    let package_manager = detect_package_manager(os);
    let ffmpeg = find_tool("ffmpeg", &["ffmpeg"]);
    let ffprobe = find_tool("ffprobe", &["ffprobe"]);
    let whisper_cli = find_whisper_cli();
    let (adb, scrcpy) = find_android_tools();
    let voice_model = whisper::default_model_path();
    let vad_model = whisper::default_vad_model_path();

    let status = DependencyStatus {
        os,
        package_manager,
        distro_ids: if os == HostOs::Linux {
            std::fs::read_to_string("/etc/os-release")
                .map(|text| distro_ids(&text))
                .unwrap_or_default()
        } else {
            Vec::new()
        },
        has_ffmpeg: ffmpeg.is_some(),
        has_ffprobe: ffprobe.is_some(),
        has_video_decoders: ffmpeg.as_deref().is_some_and(ffmpeg_reads_screen_video),
        has_whisper_cli: whisper_cli.is_some(),
        has_whisper_model: is_valid_model_file(&voice_model),
        has_vad_model: whisper::installed_vad_model().is_some(),
        has_adb: adb.is_some(),
        has_scrcpy: scrcpy.is_some(),
    };
    Inspection {
        status,
        paths: FoundPaths {
            ffmpeg,
            ffprobe,
            whisper_cli,
            adb,
            scrcpy,
            voice_model,
            vad_model,
        },
    }
}

impl DependencyStatus {
    /// The `reelbrief-cli doctor --json` report, one JSON object for the desktop app's Setup window:
    ///
    /// - `version` (1), `os` (`windows`/`linux`/`macos`/`other`)
    /// - `ready`: the brief can be made (ffmpeg, ffprobe, video codecs, whisper-cli, voice model)
    /// - `androidReady`: adb and scrcpy are there; `missing`: plain names of what `ready` still lacks
    /// - `backend` / `backendName`: the speech-to-text acceleration that would be used (`vulkan`, `Vulkan`)
    /// - `tools`: `{name, found, path, required, hint}` for ffmpeg, ffprobe, whisper-cli, adb, scrcpy;
    ///   `path` is null when missing, `hint` (an install command or a one-line instruction) is null when found
    /// - `videoDecoders`: `{found, required, hint}`, whether ffmpeg reads H.265 / H.264 recordings
    /// - `voiceModel` / `vadModel`: `{found, path, valid, required, hint}`; `found` = a file is there,
    ///   `valid` = it is complete (the voice model is checked by size, type and SHA-256)
    pub fn doctor_json(&self, paths: &FoundPaths, backend: HardwareBackend) -> serde_json::Value {
        let path_text =
            |path: &Option<PathBuf>| path.as_deref().map(|p| p.to_string_lossy().into_owned());
        let tool = |name: &str, found: bool, path: &Option<PathBuf>, required: bool| {
            let hint = if found {
                None
            } else {
                self.hint_without(|only| match name {
                    "ffmpeg" | "ffprobe" => {
                        only.has_ffmpeg = false;
                        only.has_ffprobe = false;
                    }
                    "whisper-cli" => only.has_whisper_cli = false,
                    "adb" => only.has_adb = false,
                    _ => only.has_scrcpy = false,
                })
            };
            serde_json::json!({
                "name": name,
                "found": found,
                "path": path_text(path),
                "required": required,
                "hint": hint,
            })
        };
        let model = |path: &Path, found: bool, valid: bool, required: bool, hint: String| {
            let hint = (!valid).then_some(hint);
            serde_json::json!({
                "found": found,
                "path": path.to_string_lossy(),
                "valid": valid,
                "required": required,
                "hint": hint,
            })
        };
        let decoders_hint = (self.has_ffmpeg && !self.has_video_decoders)
            .then(|| self.hint_without(|only| only.has_video_decoders = false))
            .flatten();

        let mut voice_model = model(
            &paths.voice_model,
            paths.voice_model.is_file(),
            self.has_whisper_model,
            true,
            self.model_download_command(),
        );
        // The desktop may repair only the per-user file, never a model in the application package.
        if self.os == HostOs::Linux
            && !self.has_whisper_model
            && paths.voice_model == whisper::user_model_path()
        {
            voice_model["download"] = serde_json::json!({
                "url": VOICE_MODEL_URL,
                "sha256": VOICE_MODEL_SHA256,
                "bytes": VOICE_MODEL_BYTES,
            });
        }
        serde_json::json!({
            "version": 1,
            "os": self.os,
            "ready": self.is_feedback_ready(),
            "androidReady": self.is_android_ready(),
            "missing": self.missing_feedback_tools(),
            "backend": backend,
            "backendName": backend.to_string(),
            "tools": [
                tool("ffmpeg", self.has_ffmpeg, &paths.ffmpeg, true),
                tool("ffprobe", self.has_ffprobe, &paths.ffprobe, true),
                tool("whisper-cli", self.has_whisper_cli, &paths.whisper_cli, true),
                tool("adb", self.has_adb, &paths.adb, false),
                tool("scrcpy", self.has_scrcpy, &paths.scrcpy, false),
            ],
            "videoDecoders": {
                "found": self.has_video_decoders,
                "required": true,
                "hint": decoders_hint,
            },
            "voiceModel": voice_model,
            "vadModel": model(
                &paths.vad_model,
                paths.vad_model.is_file(),
                self.has_vad_model,
                false,
                self.vad_model_download_command(),
            ),
        })
    }

    /// The install command for what `lack` marks as missing, with everything else counted as present.
    fn hint_without(&self, lack: impl FnOnce(&mut DependencyStatus)) -> Option<String> {
        let mut only = DependencyStatus {
            has_ffmpeg: true,
            has_ffprobe: true,
            has_video_decoders: true,
            has_whisper_cli: true,
            has_whisper_model: true,
            has_vad_model: true,
            has_adb: true,
            has_scrcpy: true,
            ..self.clone()
        };
        lack(&mut only);
        only.install_command_for(true)
    }
}

/// Lowercase `ID` and `ID_LIKE` words of an `/etc/os-release` file.
fn distro_ids(os_release: &str) -> Vec<String> {
    let mut ids = Vec::new();
    for line in os_release.lines() {
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        if key.trim() == "ID" || key.trim() == "ID_LIKE" {
            ids.extend(
                value
                    .trim()
                    .trim_matches(['"', '\''])
                    .split_whitespace()
                    .map(str::to_ascii_lowercase),
            );
        }
    }
    ids
}

/// Smallest size a real voice model can have (the smallest whisper.cpp model is ~75 MB).
const MIN_MODEL_BYTES: u64 = 1_000_000;

/// SHA-256 of the default voice model (`ggml-base.en.bin`), from its published file pointer at
/// https://huggingface.co/ggerganov/whisper.cpp/raw/main/ggml-base.en.bin. The download command checks it.
const VOICE_MODEL_SHA256: &str = "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002";
const VOICE_MODEL_BYTES: u64 = 147_964_211;

/// A published whisper.cpp model: the exact size of the file with this name and, where we pin it, its
/// SHA-256.
struct KnownModel {
    name: &'static str,
    bytes: u64,
    sha256: Option<&'static str>,
}

/// Published whisper.cpp models by file name (same source as above). A file with one of these names
/// must have exactly that size (a cut-off download is never accepted), and the default model's content
/// must match its pinned SHA-256 too (a damaged or swapped file of the right size is never accepted).
const KNOWN_MODELS: [KnownModel; 4] = [
    KnownModel {
        name: "ggml-base.en.bin",
        bytes: VOICE_MODEL_BYTES,
        sha256: Some(VOICE_MODEL_SHA256),
    },
    KnownModel {
        name: "ggml-base.bin",
        bytes: 147_951_465,
        sha256: None,
    },
    KnownModel {
        name: "ggml-small.en.bin",
        bytes: 487_614_201,
        sha256: None,
    },
    KnownModel {
        name: "ggml-tiny.en.bin",
        bytes: 77_704_715,
        sha256: None,
    },
];

/// What the size and magic checks say about a model file.
#[derive(Debug, PartialEq, Eq)]
enum ModelShape {
    /// Not a model, or cut off.
    Rejected,
    /// Looks right and nothing more is pinned for it (a custom model, or a known one we have no hash for).
    Accepted,
    /// Looks right; its content must hash to this SHA-256.
    NeedsHash(&'static str),
}

/// Whether a file of this name, size and first four bytes can be a whisper.cpp model: starts with the
/// ggml (`ggml` written little-endian, so `lmgg` on disk) or GGUF magic, has exactly the published size
/// when the name is a known model, and is otherwise at least [`MIN_MODEL_BYTES`] long (a custom model).
fn model_shape(models: &[KnownModel], file_name: &str, len: u64, magic: &[u8; 4]) -> ModelShape {
    if magic != b"lmgg" && magic != b"GGUF" {
        return ModelShape::Rejected;
    }
    match models.iter().find(|m| m.name == file_name) {
        Some(m) if len == m.bytes => m.sha256.map_or(ModelShape::Accepted, ModelShape::NeedsHash),
        Some(_) => ModelShape::Rejected,
        None if len > MIN_MODEL_BYTES => ModelShape::Accepted,
        None => ModelShape::Rejected,
    }
}

/// SHA-256 of everything `reader` yields, streamed (the model is ~150 MB, never held in memory).
fn sha256_hex(mut reader: impl std::io::Read) -> std::io::Result<String> {
    use sha2::{Digest, Sha256};
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        match reader.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => hasher.update(&buf[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(hasher
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect())
}

/// Checks a model file against `models`: the size and magic checks of [`model_shape`], then the pinned
/// SHA-256 (streamed) for a known model that has one. A custom model keeps the magic and size checks only.
fn check_model_file(path: &Path, models: &[KnownModel]) -> bool {
    use std::io::{Read, Seek};
    let Ok(mut file) = std::fs::File::open(path) else {
        return false;
    };
    let Ok(meta) = file.metadata() else {
        return false;
    };
    if !meta.is_file() {
        return false;
    }
    let mut magic = [0u8; 4];
    if file.read_exact(&mut magic).is_err() {
        return false;
    }
    let name = path.file_name().map(|n| n.to_string_lossy());
    match model_shape(models, name.as_deref().unwrap_or(""), meta.len(), &magic) {
        ModelShape::Rejected => false,
        ModelShape::Accepted => true,
        ModelShape::NeedsHash(expected) => {
            file.rewind().is_ok()
                && sha256_hex(std::io::BufReader::new(file)).is_ok_and(|actual| actual == expected)
        }
    }
}

/// A whisper.cpp model file that is complete and, for the default model, has the published content: see
/// [`check_model_file`]. An HTML error page, a partial download or a damaged file of the right size fails
/// this. Hashing ~150 MB takes a moment, so a file that passed is remembered while its path, size and
/// modification time stay the same.
pub fn is_valid_model_file(path: &Path) -> bool {
    use std::sync::Mutex;
    use std::time::SystemTime;
    static PASSED: Mutex<Option<(PathBuf, u64, Option<SystemTime>)>> = Mutex::new(None);
    let stamp = std::fs::metadata(path)
        .ok()
        .map(|m| (m.len(), m.modified().ok()));
    if let Some((len, modified)) = stamp {
        let remembered = PASSED.lock().ok().is_some_and(|passed| {
            passed
                .as_ref()
                .is_some_and(|(p, l, m)| p == path && *l == len && *m == modified)
        });
        if remembered {
            return true;
        }
    }
    let ok = check_model_file(path, &KNOWN_MODELS);
    if let (true, Some((len, modified))) = (ok, stamp) {
        if let Ok(mut passed) = PASSED.lock() {
            *passed = Some((path.to_path_buf(), len, modified));
        }
    }
    ok
}

/// Whether `ffmpeg -decoders` lists H.265 (HEVC) and H.264 video decoders.
fn ffmpeg_reads_screen_video(ffmpeg: &Path) -> bool {
    let Ok(output) = std::process::Command::new(ffmpeg)
        .args(["-hide_banner", "-decoders"])
        .stdin(std::process::Stdio::null())
        .output()
    else {
        return false;
    };
    output.status.success()
        && decoder_list_covers_screen_video(&String::from_utf8_lossy(&output.stdout))
}

/// Parses `ffmpeg -decoders` lines like ` V....D hevc    HEVC (High Efficiency Video Coding)`.
fn decoder_list_covers_screen_video(list: &str) -> bool {
    let mut hevc = false;
    let mut h264 = false;
    for line in list.lines() {
        let mut parts = line.split_whitespace();
        let (Some(flags), Some(name)) = (parts.next(), parts.next()) else {
            continue;
        };
        if !flags.starts_with('V') || flags.len() != 6 {
            continue;
        }
        match name {
            "hevc" => hevc = true,
            "h264" | "libopenh264" => h264 = true,
            _ => {}
        }
    }
    hevc && h264
}

/// Find `adb` and `scrcpy`, respecting `ANDROID_HOME`, `ANDROID_SDK_ROOT`, and
/// `REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS=1`, and preferring the `adb` sitting beside `scrcpy`.
pub fn find_android_tools() -> (Option<PathBuf>, Option<PathBuf>) {
    find_android_tools_in(
        exe_dir().as_deref(),
        env::var_os("PATH").as_deref(),
        env::var_os("ANDROID_HOME").as_deref(),
        env::var_os("ANDROID_SDK_ROOT").as_deref(),
        ignore_system_android_tools_from(
            env::var("REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS")
                .ok()
                .as_deref(),
        ),
    )
}

fn ignore_system_android_tools_from(val: Option<&str>) -> bool {
    matches!(
        val.map(|v| v.trim().to_ascii_lowercase()).as_deref(),
        Some("1" | "true")
    )
}

fn android_sdk_dirs(android_home: Option<&OsStr>, android_sdk_root: Option<&OsStr>) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    for var in [android_home, android_sdk_root].into_iter().flatten() {
        if var.is_empty() {
            continue;
        }
        let candidate = PathBuf::from(var).join("platform-tools");
        if !dirs.contains(&candidate) {
            dirs.push(candidate);
        }
    }
    dirs
}

fn android_helper_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    #[cfg(target_os = "windows")]
    if let Ok(local_app_data) = env::var("LOCALAPPDATA") {
        let base = PathBuf::from(&local_app_data);
        dirs.push(base.join("ReelBrief").join("tools").join("android"));
        // MSIX packages store unvirtualized AppData under LocalCache\Local so child processes can see it.
        let packages = base.join("Packages");
        if let Ok(entries) = std::fs::read_dir(packages) {
            for entry in entries.flatten() {
                let name = entry.file_name();
                if let Some(s) = name.to_str() {
                    if s.starts_with("NemanjaG.ReelBrief") {
                        let p = entry
                            .path()
                            .join("LocalCache")
                            .join("Local")
                            .join("ReelBrief")
                            .join("tools")
                            .join("android");
                        if p.is_dir() && !dirs.contains(&p) {
                            dirs.push(p);
                        }
                    }
                }
            }
        }
    }
    #[cfg(not(target_os = "windows"))]
    if let Ok(home) = env::var("HOME") {
        dirs.push(
            PathBuf::from(home)
                .join(".local")
                .join("share")
                .join("ReelBrief")
                .join("tools")
                .join("android"),
        );
    }
    dirs
}

fn find_android_tools_in(
    exe_dir: Option<&Path>,
    path_var: Option<&OsStr>,
    android_home: Option<&OsStr>,
    android_sdk_root: Option<&OsStr>,
    ignore_system: bool,
) -> (Option<PathBuf>, Option<PathBuf>) {
    let common = common_search_dirs();
    let helpers = android_helper_dirs();
    find_android_tools_in_dirs(
        exe_dir,
        path_var,
        android_home,
        android_sdk_root,
        &common,
        &helpers,
        ignore_system,
    )
}

fn find_android_tools_in_dirs(
    exe_dir: Option<&Path>,
    path_var: Option<&OsStr>,
    android_home: Option<&OsStr>,
    android_sdk_root: Option<&OsStr>,
    common_dirs: &[PathBuf],
    helper_dirs: &[PathBuf],
    ignore_system: bool,
) -> (Option<PathBuf>, Option<PathBuf>) {
    let mut dirs = Vec::new();
    if let Some(dir) = exe_dir {
        dirs.push(dir.to_path_buf());
        dirs.push(dir.join("tools"));
    }
    if !ignore_system {
        dirs.extend(android_sdk_dirs(android_home, android_sdk_root));
        if let Some(path_var) = path_var {
            dirs.extend(env::split_paths(path_var));
        }
        dirs.extend(common_dirs.iter().cloned());
    }
    dirs.extend(helper_dirs.iter().cloned());
    let scrcpy = find_tool_in("scrcpy", &["scrcpy"], &dirs);
    let adb = scrcpy
        .as_deref()
        .and_then(|s| {
            let mut beside = Vec::new();
            if let Ok(real) = std::fs::canonicalize(s) {
                if let Some(parent) = crate::without_verbatim_prefix(real).parent() {
                    beside.push(parent.to_path_buf());
                }
            }
            if let Some(parent) = s.parent() {
                let p = parent.to_path_buf();
                if !beside.contains(&p) {
                    beside.push(p);
                }
            }
            find_tool_in("adb", &["adb"], &beside)
        })
        .or_else(|| find_tool_in("adb", &["adb"], &dirs));
    (adb, scrcpy)
}

/// Find `whisper-cli` (or its older `whisper-cpp` name) the same way doctor and the engine both do.
pub fn find_whisper_cli() -> Option<PathBuf> {
    find_tool("whisper-cli", &["whisper-cli", "whisper-cpp"])
}

/// Where the running program lives, resolved: the Microsoft Store's app execution alias
/// (`reelbrief-cli.exe` under `WindowsApps`) may report its own path instead of the install folder's, so
/// this canonicalizes it. The bundled tools and models sit in or below this folder. `None` when the
/// program's path cannot be told.
pub fn exe_dir() -> Option<PathBuf> {
    static DIR: LazyLock<Option<PathBuf>> = LazyLock::new(|| {
        let exe = env::current_exe().ok()?;
        let exe = std::fs::canonicalize(&exe).unwrap_or(exe);
        crate::without_verbatim_prefix(exe)
            .parent()
            .map(Path::to_path_buf)
    });
    DIR.clone()
}

/// Search the app's own folder and its `tools` subfolder (where the packaged app bundles ffmpeg and
/// whisper-cli), then `PATH`, then common OS directories, for a binary name.
pub fn find_tool(primary: &str, aliases: &[&str]) -> Option<PathBuf> {
    let dirs = search_dirs(exe_dir().as_deref(), env::var_os("PATH").as_deref());
    find_tool_in(primary, aliases, &dirs)
}

/// The folders [`find_tool`] looks in, best first: the program's folder `exe_dir`, its `tools`
/// subfolder, the folders of `path_var`, then [`common_search_dirs`].
fn search_dirs(exe_dir: Option<&Path>, path_var: Option<&OsStr>) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(dir) = exe_dir {
        dirs.push(dir.to_path_buf());
        dirs.push(dir.join("tools"));
    }
    if let Some(path_var) = path_var {
        dirs.extend(env::split_paths(path_var));
    }
    dirs.extend(common_search_dirs());
    dirs
}

fn find_tool_in(primary: &str, aliases: &[&str], dirs: &[PathBuf]) -> Option<PathBuf> {
    let mut names: Vec<String> = Vec::new();
    for &alias in aliases {
        if cfg!(windows) {
            names.push(format!("{alias}.exe"));
        }
        names.push(alias.to_string());
    }
    if names.is_empty() {
        names.push(primary.to_string());
    }

    dirs.iter()
        .flat_map(|dir| names.iter().map(move |name| dir.join(name)))
        .find(|candidate| is_executable_file(candidate))
}

/// A regular file the user can run (on Unix: with an execute bit; a stray data file named like a tool
/// does not count).
fn is_executable_file(path: &Path) -> bool {
    let Ok(meta) = std::fs::metadata(path) else {
        return false;
    };
    if !meta.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        meta.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

fn common_search_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();

    #[cfg(target_os = "macos")]
    {
        dirs.push(PathBuf::from("/opt/homebrew/bin"));
        dirs.push(PathBuf::from("/usr/local/bin"));
        if let Ok(home) = env::var("HOME") {
            dirs.push(
                PathBuf::from(&home)
                    .join("Library")
                    .join("Android")
                    .join("sdk")
                    .join("platform-tools"),
            );
            dirs.push(PathBuf::from(home).join(".local").join("bin"));
        }
    }

    #[cfg(target_os = "linux")]
    {
        dirs.push(PathBuf::from("/usr/local/bin"));
        dirs.push(PathBuf::from("/usr/bin"));
        if let Ok(home) = env::var("HOME") {
            dirs.push(PathBuf::from(&home).join(".local").join("bin"));
            dirs.push(
                PathBuf::from(home)
                    .join("Android")
                    .join("Sdk")
                    .join("platform-tools"),
            );
        }
    }

    #[cfg(target_os = "windows")]
    {
        if let Ok(local_app_data) = env::var("LOCALAPPDATA") {
            dirs.push(
                PathBuf::from(&local_app_data)
                    .join("Microsoft")
                    .join("WinGet")
                    .join("Links"),
            );
            dirs.push(
                PathBuf::from(&local_app_data)
                    .join("Android")
                    .join("Sdk")
                    .join("platform-tools"),
            );
            dirs.extend(winget_scrcpy_dirs(
                &PathBuf::from(&local_app_data)
                    .join("Microsoft")
                    .join("WinGet")
                    .join("Packages"),
            ));
        }
        dirs.push(PathBuf::from("C:\\Program Files\\ffmpeg\\bin"));
    }

    dirs
}

/// The folders winget unpacks scrcpy into (it makes no `Links` shim for it), newest version first:
/// `<packages_dir>\Genymobile.scrcpy_*\scrcpy-win*-v<version>`. scrcpy's own `adb` sits in the same folder.
#[cfg(any(target_os = "windows", test))]
fn winget_scrcpy_dirs(packages_dir: &Path) -> Vec<PathBuf> {
    fn subdirs(dir: &Path) -> Vec<(String, PathBuf)> {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return Vec::new();
        };
        entries
            .filter_map(Result::ok)
            .filter(|entry| entry.path().is_dir())
            .filter_map(|entry| Some((entry.file_name().to_str()?.to_string(), entry.path())))
            .collect()
    }
    /// Numeric parts of the version after the last `-v` of a folder name (`scrcpy-win64-v10.0` -> [10, 0]).
    fn version(name: &str) -> Vec<u64> {
        name.rsplit_once("-v")
            .map(|(_, version)| {
                version
                    .split('.')
                    .map(|part| part.parse().unwrap_or(0))
                    .collect()
            })
            .unwrap_or_default()
    }

    let mut found: Vec<(Vec<u64>, String, PathBuf)> = Vec::new();
    for (package_name, package) in subdirs(packages_dir) {
        if !package_name.to_ascii_lowercase().starts_with("genymobile.scrcpy_") {
            continue;
        }
        for (name, path) in subdirs(&package) {
            if name.to_ascii_lowercase().starts_with("scrcpy-win") {
                found.push((version(&name), name, path));
            }
        }
    }
    found.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| b.1.cmp(&a.1)));
    found.into_iter().map(|(_, _, path)| path).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn status_missing_all(os: HostOs, package_manager: PackageManager) -> DependencyStatus {
        DependencyStatus {
            os,
            package_manager,
            has_ffmpeg: false,
            has_ffprobe: false,
            distro_ids: Vec::new(),
            has_video_decoders: false,
            has_whisper_cli: false,
            has_whisper_model: false,
            has_vad_model: false,
            has_adb: false,
            has_scrcpy: false,
        }
    }

    #[test]
    fn generates_windows_winget_command_and_ai_prompt() {
        let status = status_missing_all(HostOs::Windows, PackageManager::Winget);
        let cmd = status.install_command().expect("should emit command");
        assert!(cmd.contains("winget install -e --id Gyan.FFmpeg"));
        assert!(cmd.contains("whisper-cli.exe"));
        assert!(cmd.contains("Invoke-WebRequest -Uri https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"));

        let prompt = status.ai_install_prompt().expect("should emit prompt");
        assert!(prompt.contains("Windows"));
        assert!(prompt.contains("winget"));
        assert!(prompt.contains("ffmpeg, whisper-cli, voice model"));
        assert!(prompt.contains("Invoke-WebRequest"));
    }

    #[test]
    fn generates_ubuntu_debian_apt_command_and_ai_prompt() {
        let status = status_missing_all(HostOs::Linux, PackageManager::Apt);
        let cmd = status.install_command().expect("should emit command");
        assert!(cmd.contains("sudo apt install -y ffmpeg"));
        assert!(cmd.contains("# whisper-cli: sudo apt install whisper.cpp-tools"));
        assert!(cmd.contains("mkdir -p"));

        let prompt = status.ai_install_prompt().expect("should emit prompt");
        assert!(prompt.contains("Linux"));
        assert!(prompt.contains("apt"));
    }

    #[test]
    fn generates_fedora_dnf_command_and_ai_prompt() {
        let status = status_missing_all(HostOs::Linux, PackageManager::Dnf);
        let cmd = status.install_command().expect("should emit command");
        assert!(cmd.contains("sudo dnf install -y ffmpeg --allowerasing"));
        assert!(!cmd.contains("scrcpy"));
        assert!(
            cmd.contains("# whisper-cli: Fedora's whisper-cpp package has no command-line tool")
        );

        let with_android = status
            .install_command_for(true)
            .expect("should emit command");
        assert!(with_android.contains("sudo dnf install -y android-tools"));
        assert!(with_android
            .contains("sudo dnf copr enable -y zeno/scrcpy && sudo dnf install -y scrcpy"));

        let prompt = status.ai_install_prompt().expect("should emit prompt");
        assert!(prompt.contains("dnf"));
    }

    #[test]
    fn generates_arch_pacman_command_and_ai_prompt() {
        let status = status_missing_all(HostOs::Linux, PackageManager::Pacman);
        let cmd = status.install_command().expect("should emit command");
        assert_eq!(
            cmd.lines().next(),
            Some("sudo pacman -S --needed ffmpeg whisper-cpp")
        );
        assert!(cmd.contains("curl -fL -o"));
        assert!(cmd.contains("mktemp"));
        assert!(cmd.contains("&& mv "));

        let prompt = status.ai_install_prompt().expect("should emit prompt");
        assert!(prompt.contains("pacman"));
    }

    #[test]
    fn generates_macos_brew_command_and_ai_prompt() {
        let status = status_missing_all(HostOs::MacOs, PackageManager::Brew);
        let cmd = status.install_command().expect("should emit command");
        assert_eq!(cmd.lines().next(), Some("brew install ffmpeg whisper-cpp"));

        let prompt = status.ai_install_prompt().expect("should emit prompt");
        assert!(prompt.contains("macOS"));
        assert!(prompt.contains("brew"));
    }

    #[test]
    fn ready_status_returns_no_install_command_or_prompt() {
        let status = DependencyStatus {
            os: HostOs::MacOs,
            package_manager: PackageManager::Brew,
            has_ffmpeg: true,
            has_ffprobe: true,
            distro_ids: Vec::new(),
            has_video_decoders: true,
            has_whisper_cli: true,
            has_whisper_model: true,
            has_vad_model: false,
            has_adb: true,
            has_scrcpy: true,
        };
        assert!(status.is_feedback_ready());
        assert!(status.is_android_ready());
        assert!(status.install_command().is_none());
        assert!(status.ai_install_prompt().is_none());
        assert!(status.format_doctor_report().contains("Ready"));
    }

    #[test]
    fn missing_only_the_voice_model_is_not_ready() {
        let status = DependencyStatus {
            os: HostOs::Linux,
            package_manager: PackageManager::Pacman,
            has_ffmpeg: true,
            has_ffprobe: true,
            distro_ids: Vec::new(),
            has_video_decoders: true,
            has_whisper_cli: true,
            has_whisper_model: false,
            has_vad_model: false,
            has_adb: true,
            has_scrcpy: true,
        };
        assert!(!status.is_feedback_ready());
        assert_eq!(status.missing_feedback_tools(), vec!["voice model"]);

        let cmd = status.install_command().expect("should emit command");
        assert!(!cmd.contains("pacman"));
        assert!(cmd.starts_with("mkdir -p"));
        assert!(cmd.contains("ggml-base.en.bin"));

        let report = status.format_doctor_report();
        assert!(report.contains("[!!] voice model"));
        assert!(report.contains("Missing voice model"));
    }

    fn fedora_with_ffmpeg_free() -> DependencyStatus {
        DependencyStatus {
            os: HostOs::Linux,
            package_manager: PackageManager::Dnf,
            distro_ids: vec!["fedora".into()],
            has_ffmpeg: true,
            has_ffprobe: true,
            has_video_decoders: false,
            has_whisper_cli: true,
            has_whisper_model: true,
            has_vad_model: false,
            has_adb: true,
            has_scrcpy: true,
        }
    }

    #[test]
    fn fedora_without_ffmpeg_is_pointed_at_rpm_fusion_not_ffmpeg_free() {
        let status = status_missing_all(HostOs::Linux, PackageManager::Dnf);
        let cmd = status.install_command().expect("should emit command");
        assert!(cmd.contains("rpmfusion-free-release"));
        assert!(cmd.contains("sudo dnf install -y ffmpeg --allowerasing"));
        assert!(!cmd.contains("install -y ffmpeg-free"), "{cmd}");
    }

    #[test]
    fn fedora_ffmpeg_free_without_hevc_is_not_ready_and_gets_rpm_fusion_steps() {
        let status = fedora_with_ffmpeg_free();
        assert!(!status.is_feedback_ready());
        let cmd = status.install_command().expect("should emit command");
        assert!(cmd.contains("rpmfusion-free-release"));
        assert!(cmd.contains("sudo dnf swap -y ffmpeg-free ffmpeg --allowerasing"));
        assert!(status
            .format_doctor_report()
            .contains("[!!] ffmpeg can read H.265 and H.264"));
    }

    #[test]
    fn decoder_list_needs_hevc_and_h264() {
        let full = " V....D h264                 H.264 / AVC\n V....D hevc                 HEVC\n A....D aac AAC\n";
        assert!(decoder_list_covers_screen_video(full));
        let free = " V....D libopenh264          OpenH264 H.264\n V....D av1 Alliance for Open Media AV1\n";
        assert!(!decoder_list_covers_screen_video(free));
        let not_video = " V....D libopenh264 x\n A....D hevc AudioNamedHevc\n";
        assert!(!decoder_list_covers_screen_video(not_video));
    }

    #[test]
    fn debian_gets_scrcpy_on_its_own_line_ubuntu_in_the_main_line() {
        let mut status = status_missing_all(HostOs::Linux, PackageManager::Apt);
        status.has_ffmpeg = true;
        status.has_ffprobe = true;
        status.has_video_decoders = true;
        status.distro_ids = distro_ids("ID=debian\nVERSION_ID=\"13\"\n");
        let cmd = status.install_command_for(true).unwrap();
        let apt = cmd.lines().find(|l| l.starts_with("sudo apt")).unwrap();
        assert_eq!(apt, "sudo apt install -y adb");
        assert!(cmd.contains("# scrcpy:"));

        status.distro_ids = distro_ids("ID=linuxmint\nID_LIKE=\"ubuntu debian\"\n");
        let cmd = status.install_command_for(true).unwrap();
        assert!(cmd.contains("sudo apt install -y adb scrcpy"));
    }

    #[test]
    fn model_file_must_be_big_enough_and_have_the_ggml_magic() {
        let dir = std::env::temp_dir().join(format!("reelbrief-model-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let write = |name: &str, head: &[u8], len: usize| {
            let path = dir.join(name);
            let mut bytes = head.to_vec();
            bytes.resize(len, 0);
            std::fs::write(&path, bytes).unwrap();
            path
        };
        assert!(is_valid_model_file(&write("good.bin", b"lmgg", 2_000_000)));
        assert!(!is_valid_model_file(&write(
            "html.bin",
            b"<!DOCTYPE html>",
            2_000_000
        )));
        assert!(!is_valid_model_file(&write("short.bin", b"lmgg", 1000)));
        assert!(!is_valid_model_file(&dir.join("missing.bin")));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn known_models_must_have_exactly_the_published_size() {
        let name = "ggml-base.en.bin";
        let shape =
            |name: &str, len: u64, magic: &[u8; 4]| model_shape(&KNOWN_MODELS, name, len, magic);
        assert_eq!(
            shape(name, 147_964_211, b"lmgg"),
            ModelShape::NeedsHash(VOICE_MODEL_SHA256)
        );
        // A 2 MB prefix of the real file, or one byte short or long, is not the model
        assert_eq!(shape(name, 2_000_000, b"lmgg"), ModelShape::Rejected);
        assert_eq!(shape(name, 147_964_210, b"lmgg"), ModelShape::Rejected);
        assert_eq!(shape(name, 147_964_212, b"lmgg"), ModelShape::Rejected);
        assert_eq!(shape(name, 147_964_211, b"<!DO"), ModelShape::Rejected);
        // A custom model is accepted by magic and a minimum size, with no hash
        assert_eq!(
            shape("my-model.bin", 2_000_000, b"GGUF"),
            ModelShape::Accepted
        );
        assert_eq!(
            shape("my-model.bin", 2_000_000, b"\0\0\0\0"),
            ModelShape::Rejected
        );
        assert_eq!(shape("my-model.bin", 1_000, b"GGUF"), ModelShape::Rejected);
    }

    #[test]
    fn a_known_model_of_the_right_size_but_the_wrong_content_is_rejected() {
        let dir = std::env::temp_dir().join(format!("reelbrief-model-hash-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let content = |fill: u8| {
            let mut bytes = b"lmgg".to_vec();
            bytes.resize(5_000, fill);
            bytes
        };
        let good = content(7);
        // SHA-256 of `lmgg` followed by 4996 bytes of 0x07 (computed with another implementation)
        let sha = "bb53f1254fffde8ee0fd03cec47fc1dc7d2166104d3e5536284c4f2362a287ea";
        assert_eq!(sha256_hex(&good[..]).unwrap(), sha);
        let models = [
            KnownModel {
                name: "pinned.bin",
                bytes: 5_000,
                sha256: Some(sha),
            },
            KnownModel {
                name: "unpinned.bin",
                bytes: 5_000,
                sha256: None,
            },
        ];
        std::fs::write(dir.join("pinned.bin"), &good).unwrap();
        assert!(check_model_file(&dir.join("pinned.bin"), &models));
        // Same size, same magic, one byte different: not the model
        let mut damaged = good.clone();
        damaged[2_500] ^= 1;
        std::fs::write(dir.join("pinned.bin"), &damaged).unwrap();
        assert!(!check_model_file(&dir.join("pinned.bin"), &models));
        // A known name we pin no hash for keeps the size and magic checks only
        std::fs::write(dir.join("unpinned.bin"), &damaged).unwrap();
        assert!(check_model_file(&dir.join("unpinned.bin"), &models));
        // A custom model is never hashed
        std::fs::write(dir.join("custom.bin"), content(9).repeat(1_000)).unwrap();
        assert!(check_model_file(&dir.join("custom.bin"), &models));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn model_file_named_like_a_known_model_is_checked_on_disk() {
        let dir =
            std::env::temp_dir().join(format!("reelbrief-model-known-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("ggml-base.en.bin");
        let mut bytes = b"lmgg".to_vec();
        bytes.resize(2_000_000, 0);
        std::fs::write(&path, bytes).unwrap();
        assert!(
            !is_valid_model_file(&path),
            "a cut-off known model must not pass"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn model_download_checks_the_published_checksum_before_moving_into_place() {
        for (os, pm) in [
            (HostOs::Linux, PackageManager::Pacman),
            (HostOs::MacOs, PackageManager::Brew),
            (HostOs::Windows, PackageManager::Winget),
        ] {
            let cmd = status_missing_all(os, pm).model_download_command();
            assert!(cmd.contains(VOICE_MODEL_SHA256), "{os}: {cmd}");
            assert!(cmd.contains("ggml-base.en.bin"), "{os}");
            let check = cmd
                .find(if os == HostOs::Windows {
                    "Get-FileHash"
                } else {
                    "-c -"
                })
                .unwrap();
            let place = cmd
                .find(if os == HostOs::Windows {
                    "Move-Item"
                } else {
                    "mv "
                })
                .unwrap();
            assert!(
                check < place,
                "{os}: the file must be checked before it is moved into place"
            );
        }
        let linux = status_missing_all(HostOs::Linux, PackageManager::Apt).model_download_command();
        assert!(linux.contains("mktemp") && linux.contains("sha256sum"));
        let mac = status_missing_all(HostOs::MacOs, PackageManager::Brew).model_download_command();
        assert!(mac.contains("shasum -a 256"));
    }

    #[test]
    fn silence_detector_download_checks_its_checksum_and_lands_next_to_the_voice_model() {
        for (os, pm) in [
            (HostOs::Linux, PackageManager::Pacman),
            (HostOs::MacOs, PackageManager::Brew),
            (HostOs::Windows, PackageManager::Winget),
        ] {
            let cmd = status_missing_all(os, pm).vad_model_download_command();
            assert!(cmd.contains(SILENCE_DETECTOR_SHA256), "{os}: {cmd}");
            assert!(cmd.contains(SILENCE_DETECTOR_URL), "{os}");
            assert!(cmd.contains("ggml-silero-v5.1.2.bin"), "{os}");
            assert!(!cmd.contains(VOICE_MODEL_URL), "{os}");
            let check = cmd
                .find(if os == HostOs::Windows {
                    "Get-FileHash"
                } else {
                    "-c -"
                })
                .unwrap();
            let place = cmd
                .find(if os == HostOs::Windows {
                    "Move-Item"
                } else {
                    "mv "
                })
                .unwrap();
            assert!(
                check < place,
                "{os}: check the file before moving it into place"
            );
        }
        let mac =
            status_missing_all(HostOs::MacOs, PackageManager::Brew).vad_model_download_command();
        assert!(mac.contains("shasum -a 256"));
    }

    #[test]
    fn missing_silence_detector_is_optional_and_never_blocks_readiness() {
        let mut status = fedora_with_ffmpeg_free();
        status.has_video_decoders = true;
        status.has_vad_model = false;
        assert!(status.is_feedback_ready());
        assert!(status.missing_feedback_tools().is_empty());
        assert!(status.install_command().is_none());

        let report = status.format_doctor_report();
        assert!(
            report.contains("[--] silence detector (optional"),
            "{report}"
        );
        assert!(report.contains("ggml-silero-v5.1.2.bin"));
        assert!(report.contains("Everything needed for local feedback notes is ready."));

        status.has_vad_model = true;
        let report = status.format_doctor_report();
        assert!(report.contains("[OK] silence detector"), "{report}");
        assert!(!report.contains("Optional: download the silence detector"));
    }

    #[cfg(unix)]
    #[test]
    fn find_tool_skips_files_without_the_execute_bit() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("reelbrief-find-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let tool = dir.join("reelbrief-fake-tool");
        std::fs::write(&tool, "#!/bin/sh\n").unwrap();
        std::fs::set_permissions(&tool, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(!is_executable_file(&tool));
        std::fs::set_permissions(&tool, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert!(is_executable_file(&tool));
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn executable(dir: &Path, name: &str) -> PathBuf {
        std::fs::create_dir_all(dir).unwrap();
        let file = dir.join(if cfg!(windows) {
            format!("{name}.exe")
        } else {
            name.to_string()
        });
        std::fs::write(&file, "x").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        file
    }

    #[test]
    fn search_order_is_app_folder_then_tools_then_path_then_common_dirs() {
        let app = PathBuf::from("app");
        let path_var = env::join_paths(["first", "second"]).unwrap();
        let dirs = search_dirs(Some(&app), Some(&path_var));
        assert_eq!(
            dirs[..4],
            [
                PathBuf::from("app"),
                PathBuf::from("app").join("tools"),
                PathBuf::from("first"),
                PathBuf::from("second"),
            ]
        );
        assert_eq!(dirs[4..], common_search_dirs()[..]);

        // Without a known app folder the lookup is what it always was
        assert_eq!(
            search_dirs(None, Some(&path_var))[0],
            PathBuf::from("first")
        );
    }

    #[test]
    fn winget_scrcpy_folders_come_newest_version_first_compared_numerically() {
        let root = std::env::temp_dir().join(format!("reelbrief-winget-pkgs-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let package = root.join("Genymobile.scrcpy_Microsoft.Winget.Source_8wekyb3d8bbwe");
        for version in ["3.3.2", "5.0.1", "10.0"] {
            std::fs::create_dir_all(package.join(format!("scrcpy-win64-v{version}"))).unwrap();
        }
        // Other packages, stray files and other folders are ignored
        std::fs::create_dir_all(root.join("Other.Package_x").join("scrcpy-win64-v99.0")).unwrap();
        std::fs::create_dir_all(package.join("docs")).unwrap();
        std::fs::write(package.join("scrcpy-win64-v77.0"), "x").unwrap();

        let dirs = winget_scrcpy_dirs(&root);
        assert_eq!(
            dirs,
            [
                package.join("scrcpy-win64-v10.0"),
                package.join("scrcpy-win64-v5.0.1"),
                package.join("scrcpy-win64-v3.3.2"),
            ]
        );

        let scrcpy = executable(&package.join("scrcpy-win64-v5.0.1"), "scrcpy");
        let adb = executable(&package.join("scrcpy-win64-v5.0.1"), "adb");
        assert_eq!(find_tool_in("scrcpy", &["scrcpy"], &dirs), Some(scrcpy));
        assert_eq!(find_tool_in("adb", &["adb"], &dirs), Some(adb));

        assert!(winget_scrcpy_dirs(&root.join("missing")).is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn finds_bundled_tools_in_the_app_folder_and_its_tools_subfolder() {
        let app =
            std::env::temp_dir().join(format!("reelbrief-bundled-tools-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&app);
        std::fs::create_dir_all(&app).unwrap();
        let find = |name: &str| find_tool_in(name, &[name], &search_dirs(Some(&app), None));

        let in_tools = executable(&app.join("tools"), "reelbrief-bundled-a");
        assert_eq!(find("reelbrief-bundled-a"), Some(in_tools));
        assert_eq!(find("reelbrief-bundled-missing"), None);

        // The same name next to the program wins over the one in tools\
        let beside = executable(&app, "reelbrief-bundled-b");
        executable(&app.join("tools"), "reelbrief-bundled-b");
        assert_eq!(find("reelbrief-bundled-b"), Some(beside));
        let _ = std::fs::remove_dir_all(&app);
    }

    #[test]
    fn a_folder_named_like_a_tool_is_not_a_tool() {
        let app =
            std::env::temp_dir().join(format!("reelbrief-bundled-dir-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&app);
        let file_name = if cfg!(windows) {
            "reelbrief-bundled-c.exe"
        } else {
            "reelbrief-bundled-c"
        };
        std::fs::create_dir_all(app.join("tools").join(file_name)).unwrap();
        assert_eq!(
            find_tool_in(
                "reelbrief-bundled-c",
                &["reelbrief-bundled-c"],
                &search_dirs(Some(&app), None)
            ),
            None
        );
        let _ = std::fs::remove_dir_all(&app);
    }

    fn found_paths() -> FoundPaths {
        FoundPaths {
            ffmpeg: Some(PathBuf::from("C:/app/tools/ffmpeg.exe")),
            ffprobe: Some(PathBuf::from("C:/app/tools/ffprobe.exe")),
            whisper_cli: Some(PathBuf::from("C:/app/tools/whisper-cli.exe")),
            adb: Some(PathBuf::from("C:/sdk/adb.exe")),
            scrcpy: None,
            voice_model: PathBuf::from("C:/app/models/ggml-base.en.bin"),
            vad_model: PathBuf::from("C:/app/models/ggml-silero-v5.1.2.bin"),
        }
    }

    #[test]
    fn doctor_offers_download_only_for_missing_linux_user_model() {
        let mut status = status_missing_all(HostOs::Linux, PackageManager::Pacman);
        let mut paths = found_paths();
        let report = |status: &DependencyStatus, paths: &FoundPaths| {
            status.doctor_json(paths, HardwareBackend::Cpu)["voiceModel"]["download"].clone()
        };
        assert!(report(&status, &paths).is_null());
        paths.voice_model = whisper::user_model_path();
        let offer = report(&status, &paths);
        assert_eq!(offer["url"], VOICE_MODEL_URL);
        assert_eq!(offer["sha256"], VOICE_MODEL_SHA256);
        assert_eq!(offer["bytes"], VOICE_MODEL_BYTES);
        status.has_whisper_model = true;
        assert!(report(&status, &paths).is_null());
    }

    #[test]
    fn doctor_json_reports_found_tools_without_install_hints() {
        let mut status = status_missing_all(HostOs::Windows, PackageManager::Winget);
        status.has_ffmpeg = true;
        status.has_ffprobe = true;
        status.has_video_decoders = true;
        status.has_whisper_cli = true;
        status.has_whisper_model = true;
        status.has_adb = true;
        let json = status.doctor_json(&found_paths(), HardwareBackend::Vulkan);

        assert_eq!(json["version"], 1);
        assert_eq!(json["os"], "windows");
        assert_eq!(json["ready"], true);
        assert_eq!(json["androidReady"], false);
        assert_eq!(json["backend"], "vulkan");
        assert_eq!(json["backendName"], "Vulkan");
        assert_eq!(json["missing"].as_array().unwrap().len(), 0);

        let tools = json["tools"].as_array().unwrap();
        let names: Vec<_> = tools.iter().map(|t| t["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["ffmpeg", "ffprobe", "whisper-cli", "adb", "scrcpy"]);
        assert_eq!(tools[0]["found"], true);
        assert_eq!(tools[0]["path"], "C:/app/tools/ffmpeg.exe");
        assert_eq!(tools[0]["required"], true);
        assert!(
            tools[0]["hint"].is_null(),
            "nothing to install for a tool that was found"
        );
        assert!(tools[2]["hint"].is_null());
        assert_eq!(tools[3]["required"], false);
        assert_eq!(tools[4]["found"], false);
        assert!(tools[4]["path"].is_null());
        assert_eq!(tools[4]["hint"], "winget install -e --id Genymobile.scrcpy");

        assert_eq!(json["videoDecoders"]["found"], true);
        assert!(json["videoDecoders"]["hint"].is_null());
        assert_eq!(json["voiceModel"]["valid"], true);
        assert_eq!(json["voiceModel"]["path"], "C:/app/models/ggml-base.en.bin");
        assert_eq!(json["voiceModel"]["required"], true);
        assert!(json["voiceModel"]["hint"].is_null());
        assert_eq!(json["vadModel"]["valid"], false);
        assert_eq!(json["vadModel"]["required"], false);
        assert!(json["vadModel"]["hint"]
            .as_str()
            .unwrap()
            .contains("ggml-silero-v5.1.2.bin"));
    }

    #[test]
    fn doctor_json_is_not_ready_and_hints_only_for_what_is_missing() {
        let mut status = status_missing_all(HostOs::Windows, PackageManager::Winget);
        status.has_ffmpeg = true;
        status.has_ffprobe = true;
        status.has_video_decoders = true;
        let mut paths = found_paths();
        paths.whisper_cli = None;
        let json = status.doctor_json(&paths, HardwareBackend::Cpu);

        assert_eq!(json["ready"], false);
        assert_eq!(
            json["missing"],
            serde_json::json!(["whisper-cli", "voice model"])
        );
        let whisper_cli = &json["tools"][2];
        assert_eq!(whisper_cli["found"], false);
        let hint = whisper_cli["hint"].as_str().unwrap();
        assert!(
            hint.contains("whisper-cli.exe") && !hint.contains("Gyan.FFmpeg"),
            "{hint}"
        );
        assert!(json["tools"][0]["hint"].is_null());
        assert_eq!(json["voiceModel"]["valid"], false);
        assert!(json["voiceModel"]["hint"]
            .as_str()
            .unwrap()
            .contains("Invoke-WebRequest"));
    }

    #[test]
    fn doctor_json_explains_ffmpeg_without_video_codecs() {
        let status = fedora_with_ffmpeg_free();
        let json = status.doctor_json(&found_paths(), HardwareBackend::Cpu);
        assert_eq!(json["ready"], false);
        assert_eq!(json["videoDecoders"]["found"], false);
        assert!(json["videoDecoders"]["hint"]
            .as_str()
            .unwrap()
            .contains("dnf swap -y ffmpeg-free ffmpeg"));
        assert!(json["tools"][0]["hint"].is_null());
    }

    #[test]
    fn android_discovery_honors_sdk_env_beside_scrcpy_and_ignore_flag() {
        let raw_root =
            std::env::temp_dir().join(format!("reelbrief-android-deps-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&raw_root);
        std::fs::create_dir_all(&raw_root).unwrap();
        // Canonicalize so Windows 8.3 short temp paths (RUNNER~1) match the canonicalized paths returned by discovery.
        let root = crate::without_verbatim_prefix(std::fs::canonicalize(&raw_root).unwrap());
        let sdk_home = root.join("sdk-home");
        let sdk_root = root.join("sdk-root");
        let scrcpy_dir = root.join("scrcpy-bin");
        let other_dir = root.join("other-bin");
        let bundled = root.join("app");
        std::fs::create_dir_all(&bundled).unwrap();

        let adb_in_home = executable(&sdk_home.join("platform-tools"), "adb");
        let _adb_in_root = executable(&sdk_root.join("platform-tools"), "adb");
        let path_var = env::join_paths([&other_dir]).unwrap();

        // ANDROID_HOME takes precedence over ANDROID_SDK_ROOT when no scrcpy sits beside adb
        let (adb, scrcpy) = find_android_tools_in_dirs(
            Some(&bundled),
            Some(&path_var),
            Some(sdk_home.as_os_str()),
            Some(sdk_root.as_os_str()),
            &[],
            &[],
            false,
        );
        assert_eq!(adb, Some(adb_in_home));
        assert_eq!(scrcpy, None);

        // When scrcpy has an adb next to it, that adb wins over ANDROID_HOME
        let scrcpy_bin = executable(&scrcpy_dir, "scrcpy");
        let adb_beside = executable(&scrcpy_dir, "adb");
        let path_with_scrcpy = env::join_paths([&scrcpy_dir, &other_dir]).unwrap();
        let (adb, scrcpy_found) = find_android_tools_in_dirs(
            Some(&bundled),
            Some(&path_with_scrcpy),
            Some(sdk_home.as_os_str()),
            Some(sdk_root.as_os_str()),
            &[],
            &[],
            false,
        );
        assert_eq!(scrcpy_found, Some(scrcpy_bin));
        assert_eq!(adb, Some(adb_beside));

        // ignore_system skips PATH, SDK env vars, and common dirs (only app dir, app/tools, and helper_dirs)
        assert!(ignore_system_android_tools_from(Some("1")));
        assert!(ignore_system_android_tools_from(Some("true")));
        assert!(!ignore_system_android_tools_from(Some("0")));
        assert!(!ignore_system_android_tools_from(None));
        let (adb_ignored, scrcpy_ignored) = find_android_tools_in_dirs(
            Some(&bundled),
            Some(&path_with_scrcpy),
            Some(sdk_home.as_os_str()),
            Some(sdk_root.as_os_str()),
            &[scrcpy_dir.clone()],
            &[],
            true,
        );
        assert_eq!(adb_ignored, None);
        assert_eq!(scrcpy_ignored, None);
        // On-demand helper dir is still honored even when system tools are ignored
        let helper_dir = root.join("helper");
        let helper_scrcpy = executable(&helper_dir, "scrcpy");
        let helper_adb = executable(&helper_dir, "adb");
        let (adb_helper, scrcpy_helper) = find_android_tools_in_dirs(
            Some(&bundled),
            Some(&path_with_scrcpy),
            Some(sdk_home.as_os_str()),
            Some(sdk_root.as_os_str()),
            &[],
            &[helper_dir],
            true,
        );
        assert_eq!(adb_helper, Some(helper_adb));
        assert_eq!(scrcpy_helper, Some(helper_scrcpy));
        // Bundled tool inside app/tools still wins even when system tools are ignored
        let bundled_adb = executable(&bundled.join("tools"), "adb");
        let (adb_bundled, _) = find_android_tools_in_dirs(
            Some(&bundled),
            Some(&path_with_scrcpy),
            Some(sdk_home.as_os_str()),
            Some(sdk_root.as_os_str()),
            &[],
            &[],
            true,
        );
        assert_eq!(adb_bundled, Some(bundled_adb));
        let _ = std::fs::remove_dir_all(&root);
    }
}
