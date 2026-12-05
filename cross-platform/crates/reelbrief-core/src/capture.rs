use serde::{Deserialize, Serialize};
use std::env;
use std::path::PathBuf;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum CaptureError {
    #[error("capture backend '{backend}' does not support source '{source_kind}'")]
    UnsupportedSource {
        backend: &'static str,
        source_kind: &'static str,
    },
    #[error("missing required output path: {0}")]
    MissingOutput(&'static str),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum CaptureSource {
    Desktop {
        display_index: usize,
    },
    Android {
        serial: Option<String>,
        use_scrcpy: bool,
    },
    IosSimulator {
        udid: String,
    },
}

impl CaptureSource {
    pub fn kind_name(&self) -> &'static str {
        match self {
            Self::Desktop { .. } => "desktop",
            Self::Android { .. } => "android",
            Self::IosSimulator { .. } => "ios-simulator",
        }
    }

    pub fn display_label(&self) -> String {
        match self {
            Self::Desktop { .. } => "Desktop".to_string(),
            Self::Android { serial, .. } => match serial {
                Some(s) => format!("Android · {s}"),
                None => "Android Device".to_string(),
            },
            Self::IosSimulator { udid } => format!("iOS Simulator · {udid}"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CaptureOptions {
    pub output_video: PathBuf,
    pub output_audio: Option<PathBuf>,
    pub output_logs: Option<PathBuf>,
    pub framerate: u32,
    pub record_mic: bool,
    pub record_system_audio: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CommandSpec {
    pub program: String,
    pub args: Vec<String>,
    pub description: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CapturePlan {
    pub video: CommandSpec,
    pub audio: Option<CommandSpec>,
    pub logs: Option<CommandSpec>,
    pub platform_notes: String,
}

/// Cross-platform capture backend abstraction.
/// Each OS or mobile backend produces concrete local commands without requiring a WebView or cloud service.
pub trait CaptureBackend: Send + Sync {
    fn name(&self) -> &'static str;
    fn build_plan(
        &self,
        source: &CaptureSource,
        options: &CaptureOptions,
    ) -> Result<CapturePlan, CaptureError>;
    fn is_available(&self) -> bool;
}

/// Windows 10/11 desktop capture using `ffmpeg` (`ddagrab` + `wasapi`).
#[derive(Debug, Default, Clone, Copy)]
pub struct WindowsDesktopBackend;

impl CaptureBackend for WindowsDesktopBackend {
    fn name(&self) -> &'static str {
        "windows-ddagrab-wasapi"
    }

    fn build_plan(
        &self,
        source: &CaptureSource,
        options: &CaptureOptions,
    ) -> Result<CapturePlan, CaptureError> {
        let CaptureSource::Desktop { display_index } = source else {
            return Err(CaptureError::UnsupportedSource {
                backend: self.name(),
                source_kind: source.kind_name(),
            });
        };

        let fps = options.framerate.max(1);
        let mut args = vec![
            "-y".to_string(),
            "-f".to_string(),
            "lavfi".to_string(),
            "-i".to_string(),
            format!("ddagrab=output_idx={display_index}:framerate={fps}"),
        ];

        if options.record_mic {
            args.extend([
                "-f".to_string(),
                "wasapi".to_string(),
                "-i".to_string(),
                "default".to_string(),
            ]);
        }

        args.extend([
            "-c:v".to_string(),
            "h264_mf".to_string(),
            "-pix_fmt".to_string(),
            "yuv420p".to_string(),
        ]);

        if options.record_mic {
            args.extend(["-c:a".to_string(), "aac".to_string()]);
        }

        args.push(options.output_video.to_string_lossy().into_owned());

        let audio = if options.record_system_audio {
            options.output_audio.as_ref().map(|audio_path| CommandSpec {
                program: "ffmpeg".to_string(),
                args: vec![
                    "-y".to_string(),
                    "-f".to_string(),
                    "wasapi".to_string(),
                    "-loopback".to_string(),
                    "1".to_string(),
                    "-i".to_string(),
                    "default".to_string(),
                    "-acodec".to_string(),
                    "pcm_s16le".to_string(),
                    "-ar".to_string(),
                    "16000".to_string(),
                    "-ac".to_string(),
                    "1".to_string(),
                    audio_path.to_string_lossy().into_owned(),
                ],
                description: "Capture Windows WASAPI loopback audio".to_string(),
            })
        } else {
            None
        };

        Ok(CapturePlan {
            video: CommandSpec {
                program: "ffmpeg".to_string(),
                args,
                description: "Capture Windows desktop via DXGI ddagrab and WASAPI".to_string(),
            },
            audio,
            logs: None,
            platform_notes:
                "Uses DXGI Desktop Duplication (ddagrab) with Media Foundation H.264 and WASAPI audio."
                    .to_string(),
        })
    }

    fn is_available(&self) -> bool {
        cfg!(target_os = "windows") && command_exists("ffmpeg")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LinuxDisplayServer {
    WaylandPipeWire,
    X11Grab,
}

impl LinuxDisplayServer {
    pub fn detect() -> Self {
        if let Ok(session_type) = env::var("XDG_SESSION_TYPE") {
            if session_type.eq_ignore_ascii_case("wayland") {
                return Self::WaylandPipeWire;
            }
        }
        if env::var_os("WAYLAND_DISPLAY").is_some() {
            Self::WaylandPipeWire
        } else {
            Self::X11Grab
        }
    }
}

/// Linux desktop capture supporting PipeWire (Wayland) and `ffmpeg x11grab` (X11).
#[derive(Debug, Clone, Copy)]
pub struct LinuxDesktopBackend {
    pub display_server: LinuxDisplayServer,
}

impl Default for LinuxDesktopBackend {
    fn default() -> Self {
        Self {
            display_server: LinuxDisplayServer::detect(),
        }
    }
}

impl CaptureBackend for LinuxDesktopBackend {
    fn name(&self) -> &'static str {
        match self.display_server {
            LinuxDisplayServer::WaylandPipeWire => "linux-pipewire",
            LinuxDisplayServer::X11Grab => "linux-x11grab",
        }
    }

    fn build_plan(
        &self,
        source: &CaptureSource,
        options: &CaptureOptions,
    ) -> Result<CapturePlan, CaptureError> {
        let CaptureSource::Desktop { display_index } = source else {
            return Err(CaptureError::UnsupportedSource {
                backend: self.name(),
                source_kind: source.kind_name(),
            });
        };

        let fps = options.framerate.max(1);
        let out_video = options.output_video.to_string_lossy().into_owned();

        match self.display_server {
            LinuxDisplayServer::WaylandPipeWire => {
                let video = CommandSpec {
                    program: "gst-launch-1.0".to_string(),
                    args: vec![
                        "-e".to_string(),
                        "pipewiresrc".to_string(),
                        "!".to_string(),
                        format!("video/x-raw,framerate={fps}/1"),
                        "!".to_string(),
                        "videoconvert".to_string(),
                        "!".to_string(),
                        "x264enc".to_string(),
                        "tune=zerolatency".to_string(),
                        "!".to_string(),
                        "mp4mux".to_string(),
                        "!".to_string(),
                        "filesink".to_string(),
                        format!("location={out_video}"),
                    ],
                    description:
                        "Capture Wayland desktop from PipeWire stream (via xdg-desktop-portal)"
                            .to_string(),
                };

                let audio = if options.record_mic {
                    options.output_audio.as_ref().map(|audio_path| CommandSpec {
                        program: "pw-record".to_string(),
                        args: vec![
                            "--rate".to_string(),
                            "16000".to_string(),
                            "--channels".to_string(),
                            "1".to_string(),
                            audio_path.to_string_lossy().into_owned(),
                        ],
                        description: "Record default PipeWire microphone to 16kHz WAV".to_string(),
                    })
                } else {
                    None
                };

                Ok(CapturePlan {
                    video,
                    audio,
                    logs: None,
                    platform_notes:
                        "Wayland uses xdg-desktop-portal ScreenCast + PipeWire for video and pw-record for mic audio."
                            .to_string(),
                })
            }
            LinuxDisplayServer::X11Grab => {
                let display_var = env::var("DISPLAY").unwrap_or_else(|_| ":0.0".to_string());
                let mut args = vec![
                    "-y".to_string(),
                    "-f".to_string(),
                    "x11grab".to_string(),
                    "-framerate".to_string(),
                    fps.to_string(),
                    "-i".to_string(),
                    format!("{display_var}+0,0"),
                ];

                if options.record_mic {
                    args.extend([
                        "-f".to_string(),
                        "pulse".to_string(),
                        "-i".to_string(),
                        "default".to_string(),
                    ]);
                }

                args.extend([
                    "-c:v".to_string(),
                    "libx264".to_string(),
                    "-preset".to_string(),
                    "ultrafast".to_string(),
                    "-pix_fmt".to_string(),
                    "yuv420p".to_string(),
                ]);

                if options.record_mic {
                    args.extend(["-c:a".to_string(), "aac".to_string()]);
                }
                args.push(out_video);

                Ok(CapturePlan {
                    video: CommandSpec {
                        program: "ffmpeg".to_string(),
                        args,
                        description: format!(
                            "Capture X11 display {display_index} via ffmpeg x11grab"
                        ),
                    },
                    audio: None,
                    logs: None,
                    platform_notes:
                        "X11 uses ffmpeg x11grab with PulseAudio/PipeWire-Pulse default mic input."
                            .to_string(),
                })
            }
        }
    }

    fn is_available(&self) -> bool {
        if !cfg!(target_os = "linux") {
            return false;
        }
        match self.display_server {
            LinuxDisplayServer::WaylandPipeWire => command_exists("gst-launch-1.0"),
            LinuxDisplayServer::X11Grab => command_exists("ffmpeg"),
        }
    }
}

/// macOS CLI fallback backend using `ffmpeg avfoundation` (native ReelBrief.app uses ScreenCaptureKit).
#[derive(Debug, Default, Clone, Copy)]
pub struct MacOsDesktopBackend;

impl CaptureBackend for MacOsDesktopBackend {
    fn name(&self) -> &'static str {
        "macos-avfoundation"
    }

    fn build_plan(
        &self,
        source: &CaptureSource,
        options: &CaptureOptions,
    ) -> Result<CapturePlan, CaptureError> {
        let CaptureSource::Desktop { display_index } = source else {
            return Err(CaptureError::UnsupportedSource {
                backend: self.name(),
                source_kind: source.kind_name(),
            });
        };

        let input = if options.record_mic {
            format!("{display_index}:0")
        } else {
            format!("{display_index}:none")
        };

        let args = vec![
            "-y".to_string(),
            "-f".to_string(),
            "avfoundation".to_string(),
            "-framerate".to_string(),
            options.framerate.max(1).to_string(),
            "-i".to_string(),
            input,
            "-c:v".to_string(),
            "h264_videotoolbox".to_string(),
            "-pix_fmt".to_string(),
            "yuv420p".to_string(),
            options.output_video.to_string_lossy().into_owned(),
        ];

        Ok(CapturePlan {
            video: CommandSpec {
                program: "ffmpeg".to_string(),
                args,
                description: "Capture macOS screen via ffmpeg avfoundation + VideoToolbox"
                    .to_string(),
            },
            audio: None,
            logs: None,
            platform_notes:
                "CLI fallback on macOS; the native ReelBrief.app uses ScreenCaptureKit directly."
                    .to_string(),
        })
    }

    fn is_available(&self) -> bool {
        cfg!(target_os = "macos") && command_exists("ffmpeg")
    }
}

/// Cross-platform Android USB capture (`scrcpy` + `adb logcat -v epoch,usec`).
#[derive(Debug, Default, Clone, Copy)]
pub struct AndroidMobileBackend;

impl CaptureBackend for AndroidMobileBackend {
    fn name(&self) -> &'static str {
        "android-scrcpy-adb"
    }

    fn build_plan(
        &self,
        source: &CaptureSource,
        options: &CaptureOptions,
    ) -> Result<CapturePlan, CaptureError> {
        let CaptureSource::Android { serial, use_scrcpy } = source else {
            return Err(CaptureError::UnsupportedSource {
                backend: self.name(),
                source_kind: source.kind_name(),
            });
        };

        let out_video = options.output_video.to_string_lossy().into_owned();
        let video = if *use_scrcpy {
            let mut args = vec![
                "--no-window".to_string(),
                "--record".to_string(),
                out_video,
            ];
            if let Some(serial_id) = serial {
                args.push("--serial".to_string());
                args.push(serial_id.clone());
            }
            CommandSpec {
                program: "scrcpy".to_string(),
                args,
                description: "Record Android device screen over USB via scrcpy".to_string(),
            }
        } else {
            let mut args = Vec::new();
            if let Some(serial_id) = serial {
                args.push("-s".to_string());
                args.push(serial_id.clone());
            }
            args.extend([
                "shell".to_string(),
                "screenrecord".to_string(),
                "/sdcard/reelbrief_capture.mp4".to_string(),
            ]);
            CommandSpec {
                program: "adb".to_string(),
                args,
                description: "Record Android screen via adb shell screenrecord fallback"
                    .to_string(),
            }
        };

        let logs = options.output_logs.as_ref().map(|_| {
            let mut log_args = Vec::new();
            if let Some(serial_id) = serial {
                log_args.push("-s".to_string());
                log_args.push(serial_id.clone());
            }
            log_args.extend([
                "logcat".to_string(),
                "-v".to_string(),
                "epoch,usec".to_string(),
            ]);
            CommandSpec {
                program: "adb".to_string(),
                args: log_args,
                description: "Stream synchronized Android logs with epoch microsecond timestamps"
                    .to_string(),
            }
        });

        Ok(CapturePlan {
            video,
            audio: None,
            logs,
            platform_notes:
                "Works on Windows, Linux, and macOS. Send SIGINT to finalize the scrcpy MP4 cleanly."
                    .to_string(),
        })
    }

    fn is_available(&self) -> bool {
        command_exists("adb")
    }
}

/// iOS Simulator capture (`xcrun simctl io recordVideo` + `simctl spawn log stream --style ndjson`).
#[derive(Debug, Default, Clone, Copy)]
pub struct IosSimulatorBackend;

impl CaptureBackend for IosSimulatorBackend {
    fn name(&self) -> &'static str {
        "ios-simctl"
    }

    fn build_plan(
        &self,
        source: &CaptureSource,
        options: &CaptureOptions,
    ) -> Result<CapturePlan, CaptureError> {
        let CaptureSource::IosSimulator { udid } = source else {
            return Err(CaptureError::UnsupportedSource {
                backend: self.name(),
                source_kind: source.kind_name(),
            });
        };

        let video = CommandSpec {
            program: "xcrun".to_string(),
            args: vec![
                "simctl".to_string(),
                "io".to_string(),
                udid.clone(),
                "recordVideo".to_string(),
                "--codec=h264".to_string(),
                options.output_video.to_string_lossy().into_owned(),
            ],
            description: "Record booted iOS Simulator screen via simctl".to_string(),
        };

        let logs = options.output_logs.as_ref().map(|_| CommandSpec {
            program: "xcrun".to_string(),
            args: vec![
                "simctl".to_string(),
                "spawn".to_string(),
                udid.clone(),
                "log".to_string(),
                "stream".to_string(),
                "--style".to_string(),
                "ndjson".to_string(),
            ],
            description: "Stream iOS Simulator unified logs as NDJSON".to_string(),
        });

        Ok(CapturePlan {
            video,
            audio: None,
            logs,
            platform_notes:
                "Available on macOS with Xcode Command Line Tools. Send SIGINT to finalize MP4."
                    .to_string(),
        })
    }

    fn is_available(&self) -> bool {
        cfg!(target_os = "macos") && command_exists("xcrun")
    }
}

/// Return the default desktop capture backend for the host OS.
pub fn default_desktop_backend() -> Box<dyn CaptureBackend> {
    #[cfg(target_os = "windows")]
    {
        Box::new(WindowsDesktopBackend)
    }

    #[cfg(target_os = "linux")]
    {
        Box::new(LinuxDesktopBackend::default())
    }

    #[cfg(target_os = "macos")]
    {
        Box::new(MacOsDesktopBackend)
    }

    #[cfg(not(any(target_os = "windows", target_os = "linux", target_os = "macos")))]
    {
        Box::new(LinuxDesktopBackend {
            display_server: LinuxDisplayServer::X11Grab,
        })
    }
}

/// Dispatch the right `CaptureBackend` for any desktop or mobile `CaptureSource`.
pub fn backend_for_source(source: &CaptureSource) -> Box<dyn CaptureBackend> {
    match source {
        CaptureSource::Desktop { .. } => default_desktop_backend(),
        CaptureSource::Android { .. } => Box::new(AndroidMobileBackend),
        CaptureSource::IosSimulator { .. } => Box::new(IosSimulatorBackend),
    }
}

fn command_exists(binary: &str) -> bool {
    let candidates: Vec<String> = if cfg!(windows) && !binary.ends_with(".exe") {
        vec![format!("{binary}.exe"), binary.to_string()]
    } else {
        vec![binary.to_string()]
    };

    if let Some(path_var) = env::var_os("PATH") {
        for dir in env::split_paths(&path_var) {
            for name in &candidates {
                if dir.join(name).is_file() {
                    return true;
                }
            }
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_options() -> CaptureOptions {
        CaptureOptions {
            output_video: PathBuf::from("recording.mp4"),
            output_audio: Some(PathBuf::from("mic.wav")),
            output_logs: Some(PathBuf::from("device.log")),
            framerate: 30,
            record_mic: true,
            record_system_audio: true,
        }
    }

    #[test]
    fn windows_backend_uses_ddagrab_and_wasapi() {
        let plan = WindowsDesktopBackend
            .build_plan(&CaptureSource::Desktop { display_index: 0 }, &sample_options())
            .unwrap();
        assert_eq!(plan.video.program, "ffmpeg");
        assert!(plan.video.args.iter().any(|a| a.contains("ddagrab")));
        assert!(plan.video.args.iter().any(|a| a == "wasapi"));
        assert!(plan.audio.is_some());
    }

    #[test]
    fn linux_backends_generate_pipewire_and_x11grab_commands() {
        let wayland = LinuxDesktopBackend {
            display_server: LinuxDisplayServer::WaylandPipeWire,
        };
        let wp_plan = wayland
            .build_plan(&CaptureSource::Desktop { display_index: 0 }, &sample_options())
            .unwrap();
        assert_eq!(wp_plan.video.program, "gst-launch-1.0");
        assert!(wp_plan.video.args.contains(&"pipewiresrc".to_string()));
        assert_eq!(wp_plan.audio.unwrap().program, "pw-record");

        let x11 = LinuxDesktopBackend {
            display_server: LinuxDisplayServer::X11Grab,
        };
        let x11_plan = x11
            .build_plan(&CaptureSource::Desktop { display_index: 0 }, &sample_options())
            .unwrap();
        assert_eq!(x11_plan.video.program, "ffmpeg");
        assert!(x11_plan.video.args.contains(&"x11grab".to_string()));
    }

    #[test]
    fn android_and_ios_backends_include_synchronized_log_streams() {
        let android_plan = AndroidMobileBackend
            .build_plan(
                &CaptureSource::Android {
                    serial: Some("emulator-5554".to_string()),
                    use_scrcpy: true,
                },
                &sample_options(),
            )
            .unwrap();
        assert_eq!(android_plan.video.program, "scrcpy");
        let logs = android_plan.logs.unwrap();
        assert_eq!(logs.program, "adb");
        assert!(logs.args.contains(&"epoch,usec".to_string()));

        let ios_plan = IosSimulatorBackend
            .build_plan(
                &CaptureSource::IosSimulator {
                    udid: "booted".to_string(),
                },
                &sample_options(),
            )
            .unwrap();
        assert_eq!(ios_plan.video.program, "xcrun");
        assert!(ios_plan.video.args.contains(&"recordVideo".to_string()));
        assert!(ios_plan.logs.unwrap().args.contains(&"ndjson".to_string()));
    }
}
