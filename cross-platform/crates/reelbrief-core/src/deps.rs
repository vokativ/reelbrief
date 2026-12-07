use crate::whisper;
use serde::{Deserialize, Serialize};
use std::env;
use std::fmt;
use std::path::{Path, PathBuf};

/// Plain-words name of the voice model in missing-item lists.
const VOICE_MODEL_LABEL: &str = "voice model";
const VOICE_MODEL_URL: &str =
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin";
const VOICE_MODEL_SIZE: &str = "~148 MB";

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
    pub has_ffmpeg: bool,
    pub has_ffprobe: bool,
    pub has_whisper_cli: bool,
    /// The voice model file (`ggml-base.en.bin`) exists at `whisper::default_model_path()`.
    pub has_whisper_model: bool,
    pub has_adb: bool,
    pub has_scrcpy: bool,
}

impl DependencyStatus {
    /// True when core local feedback processing (`ffmpeg`, `ffprobe`, `whisper-cli` and the voice model) is ready.
    pub fn is_feedback_ready(&self) -> bool {
        self.has_ffmpeg && self.has_ffprobe && self.has_whisper_cli && self.has_whisper_model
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
                let mut pkgs = Vec::new();
                if missing_ffmpeg {
                    pkgs.push("ffmpeg");
                }
                if missing_adb {
                    pkgs.push("adb");
                }
                if missing_scrcpy {
                    pkgs.push("scrcpy");
                }
                if !pkgs.is_empty() {
                    lines.push(format!("sudo apt install -y {}", pkgs.join(" ")));
                }
                if missing_whisper {
                    lines.push(
                        "# whisper-cli: sudo apt install whisper.cpp-tools (Debian 14 testing, Ubuntu 26.10+); otherwise build whisper.cpp from https://github.com/ggml-org/whisper.cpp"
                            .to_string(),
                    );
                }
            }
            PackageManager::Dnf => {
                // Plain `ffmpeg` needs RPM Fusion; `ffmpeg-free` ships ffmpeg and ffprobe.
                let mut pkgs = Vec::new();
                if missing_ffmpeg {
                    pkgs.push("ffmpeg-free");
                }
                if missing_adb {
                    pkgs.push("android-tools");
                }
                if !pkgs.is_empty() {
                    lines.push(format!("sudo dnf install -y {}", pkgs.join(" ")));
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
                    .filter(|tool| *tool != VOICE_MODEL_LABEL)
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

        if missing_model {
            lines.push(self.model_download_command());
        }

        if lines.is_empty() {
            None
        } else {
            Some(lines.join("\n"))
        }
    }

    /// Copy-paste command that downloads the voice model to `whisper::default_model_path()`.
    pub fn model_download_command(&self) -> String {
        let path = whisper::default_model_path();
        let dir = path.parent().unwrap_or_else(|| Path::new("."));
        if self.os == HostOs::Windows {
            format!(
                "New-Item -ItemType Directory -Force \"{}\"; Invoke-WebRequest -Uri {} -OutFile \"{}\"",
                dir.display(),
                VOICE_MODEL_URL,
                path.display()
            )
        } else {
            format!(
                "mkdir -p \"{}\" && curl -L -o \"{}\" {}",
                dir.display(),
                path.display(),
                VOICE_MODEL_URL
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
            "  {} scrcpy (optional: Android screen)\n\n",
            check_mark(self.has_scrcpy)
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

/// Check `PATH` and common OS install locations for ReelBrief's local tools.
pub fn check_dependencies() -> DependencyStatus {
    let os = detect_host_os();
    let package_manager = detect_package_manager(os);

    DependencyStatus {
        os,
        package_manager,
        has_ffmpeg: find_tool("ffmpeg", &["ffmpeg"]).is_some(),
        has_ffprobe: find_tool("ffprobe", &["ffprobe"]).is_some(),
        has_whisper_cli: find_whisper_cli().is_some(),
        has_whisper_model: whisper::default_model_path().is_file(),
        has_adb: find_tool("adb", &["adb"]).is_some(),
        has_scrcpy: find_tool("scrcpy", &["scrcpy"]).is_some(),
    }
}

/// Find `whisper-cli` (or its older `whisper-cpp` name) the same way doctor and the engine both do.
pub fn find_whisper_cli() -> Option<PathBuf> {
    find_tool("whisper-cli", &["whisper-cli", "whisper-cpp"])
}

/// Search `PATH` and common OS directories for a binary name.
pub fn find_tool(primary: &str, aliases: &[&str]) -> Option<PathBuf> {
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

    if let Some(path_var) = env::var_os("PATH") {
        for dir in env::split_paths(&path_var) {
            for name in &names {
                let candidate = dir.join(name);
                if candidate.is_file() {
                    return Some(candidate);
                }
            }
        }
    }

    for dir in common_search_dirs() {
        for name in &names {
            let candidate = dir.join(name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }

    None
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
                PathBuf::from(local_app_data)
                    .join("Android")
                    .join("Sdk")
                    .join("platform-tools"),
            );
        }
        dirs.push(PathBuf::from("C:\\Program Files\\ffmpeg\\bin"));
    }

    dirs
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
            has_whisper_cli: false,
            has_whisper_model: false,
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
        assert!(cmd.contains("sudo dnf install -y ffmpeg-free"));
        assert!(!cmd.contains("scrcpy"));
        assert!(
            cmd.contains("# whisper-cli: Fedora's whisper-cpp package has no command-line tool")
        );

        let with_android = status
            .install_command_for(true)
            .expect("should emit command");
        assert!(with_android.contains("sudo dnf install -y ffmpeg-free android-tools"));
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
        assert!(cmd.contains("curl -L -o"));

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
            has_whisper_cli: true,
            has_whisper_model: true,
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
            has_whisper_cli: true,
            has_whisper_model: false,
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
}
