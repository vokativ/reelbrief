//! Reads recordings with `ffmpeg` / `ffprobe` (the Rust counterpart of `MediaReader.swift`, which uses
//! AVFoundation on macOS).

use crate::deps::find_tool;
use crate::diff::{LumaFrame, THUMB_HEIGHT, THUMB_WIDTH};
use image::RgbaImage;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum MediaError {
    #[error("could not run {tool}: {source}")]
    Spawn {
        tool: &'static str,
        #[source]
        source: std::io::Error,
    },
    #[error("{tool} failed: {message}")]
    Failed { tool: &'static str, message: String },
    #[error("could not decode frame: {0}")]
    Decode(#[from] image::ImageError),
}

/// Where to run `ffmpeg` / `ffprobe` from: the same lookup `doctor` uses (PATH plus common install
/// folders), done once. Falls back to the bare name so a missing tool still fails with "could not run".
fn tool_path(tool: &'static str) -> &'static Path {
    static FFMPEG: OnceLock<PathBuf> = OnceLock::new();
    static FFPROBE: OnceLock<PathBuf> = OnceLock::new();
    let cell = if tool == "ffprobe" { &FFPROBE } else { &FFMPEG };
    cell.get_or_init(|| find_tool(tool, &[tool]).unwrap_or_else(|| PathBuf::from(tool)))
        .as_path()
}

fn run(tool: &'static str, cmd: &mut Command) -> Result<std::process::Output, MediaError> {
    let output = cmd
        .stdin(Stdio::null())
        .output()
        .map_err(|source| MediaError::Spawn { tool, source })?;
    if !output.status.success() {
        return Err(MediaError::Failed {
            tool,
            message: String::from_utf8_lossy(&output.stderr).trim().to_string(),
        });
    }
    Ok(output)
}

/// Container duration in seconds.
pub fn duration(video: &Path) -> Result<f64, MediaError> {
    let output = run(
        "ffprobe",
        Command::new(tool_path("ffprobe"))
            .args(["-v", "error", "-show_entries", "format=duration"])
            .args(["-of", "default=noprint_wrappers=1:nokey=1"])
            .arg(video),
    )?;
    String::from_utf8_lossy(&output.stdout)
        .trim()
        .parse::<f64>()
        .map_err(|_| MediaError::Failed {
            tool: "ffprobe",
            message: "could not read the recording's duration".to_string(),
        })
}

/// True when the file has at least one audio stream.
pub fn has_audio_track(path: &Path) -> bool {
    Command::new(tool_path("ffprobe"))
        .args([
            "-v",
            "error",
            "-select_streams",
            "a",
            "-show_entries",
            "stream=index",
        ])
        .args(["-of", "csv=p=0"])
        .arg(path)
        .stdin(Stdio::null())
        .output()
        .map(|o| o.status.success() && !String::from_utf8_lossy(&o.stdout).trim().is_empty())
        .unwrap_or(false)
}

/// Extracts 16 kHz mono PCM WAV (what whisper.cpp expects).
pub fn extract_audio_wav(input: &Path, output_wav: &Path) -> Result<(), MediaError> {
    run(
        "ffmpeg",
        Command::new(tool_path("ffmpeg"))
            .args(["-y", "-v", "error", "-i"])
            .arg(input)
            .args(["-vn", "-acodec", "pcm_s16le", "-ar", "16000", "-ac", "1"])
            .arg(output_wav),
    )?;
    Ok(())
}

/// Decodes the video once and keeps a 160x90 thumbnail every `interval` seconds (ffmpeg's `fps` filter
/// repeats the last frame for variable-frame-rate screen recordings, like the Swift slot grid does).
/// Frames are decoded as RGB and converted to luma + chroma (see [`LumaFrame::from_rgb24`]).
pub fn scan_luma(video: &Path, interval: f64) -> Result<Vec<LumaFrame>, MediaError> {
    let fps = 1.0 / interval.max(0.01);
    let filter = format!("fps={fps},scale={THUMB_WIDTH}:{THUMB_HEIGHT}:flags=area,format=rgb24");
    let mut child = Command::new(tool_path("ffmpeg"))
        .args(["-v", "error", "-nostats", "-i"])
        .arg(video)
        .args([
            "-an", "-sn", "-vf", &filter, "-f", "rawvideo", "-pix_fmt", "rgb24", "-",
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|source| MediaError::Spawn {
            tool: "ffmpeg",
            source,
        })?;

    // Drain stderr on a thread so a chatty ffmpeg can never block on a full pipe.
    let mut stderr = child.stderr.take().expect("stderr is piped");
    let stderr_reader = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = stderr.read_to_string(&mut s);
        s
    });

    let mut stdout = child.stdout.take().expect("stdout is piped");
    let frame_bytes = THUMB_WIDTH * THUMB_HEIGHT * 3;
    let mut buffer = vec![0u8; frame_bytes];
    let mut frames = Vec::new();
    loop {
        match read_full(&mut stdout, &mut buffer) {
            Ok(true) => {
                let t = frames.len() as f64 * interval;
                frames.push(LumaFrame::from_rgb24(t, THUMB_WIDTH, THUMB_HEIGHT, &buffer));
            }
            Ok(false) => break,
            Err(source) => {
                let _ = child.kill();
                return Err(MediaError::Spawn {
                    tool: "ffmpeg",
                    source,
                });
            }
        }
    }
    let status = child.wait().map_err(|source| MediaError::Spawn {
        tool: "ffmpeg",
        source,
    })?;
    let err_text = stderr_reader.join().unwrap_or_default();
    if !status.success() && frames.is_empty() {
        return Err(MediaError::Failed {
            tool: "ffmpeg",
            message: err_text.trim().to_string(),
        });
    }
    Ok(frames)
}

/// Fills `buf` completely; returns `Ok(false)` on a clean end of stream.
fn read_full(reader: &mut impl Read, buf: &mut [u8]) -> std::io::Result<bool> {
    let mut filled = 0;
    while filled < buf.len() {
        match reader.read(&mut buf[filled..]) {
            Ok(0) => return Ok(false),
            Ok(n) => filled += n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(true)
}

/// One full-resolution frame at `time_sec`, decoded in memory.
pub fn frame(video: &Path, time_sec: f64) -> Result<RgbaImage, MediaError> {
    let output = run(
        "ffmpeg",
        Command::new(tool_path("ffmpeg"))
            .args([
                "-v",
                "error",
                "-ss",
                &format!("{:.3}", time_sec.max(0.0)),
                "-i",
            ])
            .arg(video)
            .args(["-frames:v", "1", "-f", "image2pipe", "-c:v", "png", "-"]),
    )?;
    if output.stdout.is_empty() {
        return Err(MediaError::Failed {
            tool: "ffmpeg",
            message: format!("no frame at {time_sec:.2}s"),
        });
    }
    Ok(image::load_from_memory(&output.stdout)?.to_rgba8())
}

/// Combines a silent screen video with a separately recorded microphone track without re-encoding.
pub fn mux(video: &Path, audio: &Path, output: &Path) -> Result<(), MediaError> {
    run(
        "ffmpeg",
        Command::new(tool_path("ffmpeg"))
            .args(["-y", "-v", "error", "-i"])
            .arg(video)
            .arg("-i")
            .arg(audio)
            .args(["-map", "0:v:0", "-map", "1:a:0", "-c", "copy", "-shortest"])
            .arg(output),
    )?;
    Ok(())
}
