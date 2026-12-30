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

/// One audio stream of a file, in audio-stream order (`0:a:<index_in_audio>` for ffmpeg).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioStream {
    pub index_in_audio: usize,
    /// The stream's `title` tag, or its `handler_name` when it has no title (MP4/MOV keep the name
    /// there).
    pub title: Option<String>,
}

/// Lists the file's audio streams. Fails when ffprobe is missing or cannot read the file, so a broken
/// setup or a wrong path is never mistaken for "this recording has no audio"; a readable file with no
/// audio gives an empty list.
pub fn audio_streams(path: &Path) -> Result<Vec<AudioStream>, MediaError> {
    let output = run(
        "ffprobe",
        Command::new(tool_path("ffprobe"))
            .args(["-v", "error", "-select_streams", "a"])
            .args([
                "-show_entries",
                "stream=index:stream_tags=title,handler_name",
            ])
            .args(["-of", "json"])
            .arg(path),
    )?;
    parse_audio_streams(&output.stdout)
}

fn parse_audio_streams(json: &[u8]) -> Result<Vec<AudioStream>, MediaError> {
    let unreadable = || MediaError::Failed {
        tool: "ffprobe",
        message: "could not read the audio tracks of the recording".to_string(),
    };
    let value = serde_json::from_slice::<serde_json::Value>(json).map_err(|_| unreadable())?;
    let streams = value
        .get("streams")
        .and_then(|s| s.as_array())
        .ok_or_else(unreadable)?;
    Ok(streams
        .iter()
        .enumerate()
        .map(|(index_in_audio, stream)| {
            let tag = |name: &str| {
                stream
                    .get("tags")
                    .and_then(|t| t.as_object())
                    .and_then(|tags| tags.iter().find(|(key, _)| key.eq_ignore_ascii_case(name)))
                    .and_then(|(_, v)| v.as_str())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(str::to_string)
            };
            AudioStream {
                index_in_audio,
                title: tag("title").or_else(|| tag("handler_name")),
            }
        })
        .collect())
}

fn title_words(title: &str) -> Vec<String> {
    title
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_string)
        .collect()
}

/// `Microphone`, or what gpu-screen-recorder calls the default input device.
fn is_microphone(title: &str) -> bool {
    let lower = title.to_lowercase();
    lower.contains("microphone")
        || lower.contains("default input")
        || title_words(title).iter().any(|w| w == "mic")
}

/// Sound that is not the person's voice alone: `Computer sound`, `Mixed sound` (a recovered recording's
/// single track, where voice and computer sound cannot be separated), or what gpu-screen-recorder calls
/// the default output device. Never transcribed and never labelled `Microphone`.
fn is_computer_sound(title: &str) -> bool {
    let lower = title.to_lowercase();
    lower.contains("computer sound")
        || lower.contains("mixed sound")
        || lower.contains("system audio")
        || title_words(title)
            .iter()
            .any(|w| w == "output" || w == "monitor")
}

/// Which audio stream holds the person's voice: the one titled `Microphone`; otherwise the first stream
/// that is not titled as computer or mixed sound (so a single untitled stream, e.g. a phone recording,
/// is used). `None` when there is no audio, or all of it is computer or mixed sound (never transcribed).
pub fn transcription_stream(streams: &[AudioStream]) -> Option<usize> {
    let title_matches =
        |s: &&AudioStream, test: fn(&str) -> bool| s.title.as_deref().is_some_and(test);
    streams
        .iter()
        .find(|s| title_matches(s, is_microphone))
        .or_else(|| {
            streams
                .iter()
                .find(|s| !title_matches(s, is_computer_sound))
        })
        .map(|s| s.index_in_audio)
}

/// For a recovered recording (see `RECOVERED_MARKER` in lib.rs), whose tracks were never labelled by this
/// app: only a track titled exactly `Microphone` is the person's voice. Anything else, untitled or
/// otherwise titled, is not transcribed.
pub fn strict_microphone_stream(streams: &[AudioStream]) -> Option<usize> {
    streams
        .iter()
        .find(|s| s.title.as_deref() == Some("Microphone"))
        .map(|s| s.index_in_audio)
}

/// Extracts audio stream `audio_stream` (see [`transcription_stream`]) as 16 kHz mono PCM WAV (what
/// whisper.cpp expects).
pub fn extract_audio_wav(
    input: &Path,
    output_wav: &Path,
    audio_stream: usize,
) -> Result<(), MediaError> {
    run(
        "ffmpeg",
        Command::new(tool_path("ffmpeg"))
            .args(["-y", "-v", "error", "-i"])
            .arg(input)
            .args(["-map", &format!("0:a:{audio_stream}")])
            // Preserve leading silence when an audio track starts after pts=0 so transcript/subtitle
            // timestamps stay aligned with the video.
            .args(["-af", "aresample=async=1:first_pts=0"])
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

/// Audio codec of each audio stream, in the same order as [`audio_streams`].
fn audio_codecs(path: &Path) -> Result<Vec<String>, MediaError> {
    let output = run(
        "ffprobe",
        Command::new(tool_path("ffprobe"))
            .args(["-v", "error", "-select_streams", "a"])
            .args(["-show_entries", "stream=codec_name", "-of", "csv=p=0"])
            .arg(path),
    )?;
    Ok(String::from_utf8_lossy(&output.stdout)
        .lines()
        .map(|l| l.trim().to_string())
        .filter(|l| !l.is_empty())
        .collect())
}

/// Codecs a QuickTime/MOV file always accepts as they are; anything else (e.g. Opus, Vorbis, FLAC from
/// a `.mkv`) is converted to AAC when the recording is combined.
fn fits_mov(codec: &str) -> bool {
    matches!(codec, "aac" | "mp3" | "alac" | "ac3" | "eac3") || codec.starts_with("pcm_")
}

/// One audio track of the combined file.
struct Track {
    /// `<input>:a:<n>` for ffmpeg's `-map`.
    source: String,
    title: Option<String>,
    codec: String,
}

/// Combines a screen video with a separately recorded audio file without re-encoding the video:
/// the audio file's stream `microphone_stream` (the one chosen for transcription, see
/// [`transcription_stream`]) comes first, titled `Microphone`; then every audio track the video already
/// had (e.g. `Computer sound`) and any other track of the audio file, each with its own name kept. The
/// video is never cut short. Audio the MOV container cannot hold as it is (e.g. Opus from a `.mkv`) is
/// converted to AAC, on every track that needs it. The result is probed before this returns `Ok`.
///
/// A stream titled as computer sound is never labelled `Microphone`: with no certain microphone there is
/// nothing to combine and the caller must not offer a combined file. On `Err`, `output` may be left
/// partly written; it is the caller's file to remove.
pub fn mux(
    video: &Path,
    audio: &Path,
    microphone_stream: usize,
    output: &Path,
) -> Result<(), MediaError> {
    let fail = |message: String| MediaError::Failed {
        tool: "ffprobe",
        message,
    };
    let embedded = audio_streams(video)?;
    let embedded_codecs = audio_codecs(video)?;
    let separate = audio_streams(audio)?;
    let separate_codecs = audio_codecs(audio)?;
    if embedded.len() != embedded_codecs.len() || separate.len() != separate_codecs.len() {
        return Err(fail("could not read the audio tracks".to_string()));
    }
    let microphone = separate
        .iter()
        .find(|s| s.index_in_audio == microphone_stream)
        .ok_or_else(|| fail("the microphone track is not in the audio file".to_string()))?;
    if microphone.title.as_deref().is_some_and(is_computer_sound) {
        return Err(fail(
            "the chosen track is computer sound or a mix, not the microphone".to_string(),
        ));
    }
    let source_duration = duration(video)?;
    let source_subtitles = carried_subtitles(video)?;

    let mut tracks = vec![Track {
        source: format!("1:a:{microphone_stream}"),
        title: Some("Microphone".to_string()),
        codec: separate_codecs[microphone_stream].clone(),
    }];
    for (stream, codec) in embedded.iter().zip(&embedded_codecs) {
        tracks.push(Track {
            source: format!("0:a:{}", stream.index_in_audio),
            title: stream.title.clone(),
            codec: codec.clone(),
        });
    }
    for (stream, codec) in separate.iter().zip(&separate_codecs) {
        if stream.index_in_audio != microphone_stream {
            tracks.push(Track {
                source: format!("1:a:{}", stream.index_in_audio),
                title: stream.title.clone(),
                codec: codec.clone(),
            });
        }
    }

    let attempt = |to_aac: &[bool]| {
        let mut cmd = Command::new(tool_path("ffmpeg"));
        cmd.args(["-y", "-v", "error", "-i"])
            .arg(video)
            .arg("-i")
            .arg(audio);
        for track in &tracks {
            cmd.args(["-map", &track.source]);
        }
        cmd.args(["-map", "0:v", "-map", "0:s?", "-c", "copy"]);
        if source_subtitles > 0 {
            // The MOV keeps text subtitles as `mov_text` (what QuickTime and ffmpeg read back)
            cmd.args(["-c:s", "mov_text"]);
        }
        for (i, track) in tracks.iter().enumerate() {
            if to_aac[i] {
                cmd.arg(format!("-c:a:{i}")).arg("aac");
            }
            if let Some(title) = &track.title {
                cmd.arg(format!("-metadata:s:a:{i}"))
                    .arg(format!("handler_name={title}"));
                if i == 0 {
                    cmd.arg(format!("-metadata:s:a:{i}"))
                        .arg(format!("title={title}"));
                }
            }
        }
        cmd.args(["-f", "mov"]).arg(output);
        run("ffmpeg", &mut cmd)
    };
    // Copy everything; if the container refuses, convert what cannot fit; last resort convert all audio
    let plans = [
        vec![false; tracks.len()],
        tracks.iter().map(|t| !fits_mov(&t.codec)).collect(),
        vec![true; tracks.len()],
    ];
    let mut last_error = None;
    for (i, plan) in plans.iter().enumerate() {
        if plans[..i].contains(plan) {
            continue;
        }
        match attempt(plan) {
            Ok(_) => {
                last_error = None;
                break;
            }
            Err(e) => last_error = Some(e),
        }
    }
    if let Some(e) = last_error {
        return Err(e);
    }

    let expected_titles: Vec<Option<&str>> = tracks.iter().map(|t| t.title.as_deref()).collect();
    verify_combined(
        video,
        output,
        &expected_titles,
        source_subtitles,
        source_duration,
    )
}

/// One stream of a file as ffprobe lists it.
#[derive(Debug, Clone, PartialEq, Eq)]
struct StreamInfo {
    kind: String,
    codec: String,
}

fn probe_streams(path: &Path) -> Result<Vec<StreamInfo>, MediaError> {
    let unreadable = || MediaError::Failed {
        tool: "ffprobe",
        message: "could not read the streams of the recording".to_string(),
    };
    let output = run(
        "ffprobe",
        Command::new(tool_path("ffprobe"))
            .args(["-v", "error", "-show_entries"])
            .args(["stream=codec_type,codec_name", "-of", "json"])
            .arg(path),
    )?;
    let value =
        serde_json::from_slice::<serde_json::Value>(&output.stdout).map_err(|_| unreadable())?;
    let streams = value
        .get("streams")
        .and_then(|s| s.as_array())
        .ok_or_else(unreadable)?;
    Ok(streams
        .iter()
        .map(|s| {
            let text = |key: &str| {
                s.get(key)
                    .and_then(|v| v.as_str())
                    .unwrap_or("unknown")
                    .to_string()
            };
            StreamInfo {
                kind: text("codec_type"),
                codec: text("codec_name"),
            }
        })
        .collect())
}

/// Subtitle formats that are text, which a `.mov` keeps as `mov_text`.
fn is_text_subtitle(codec: &str) -> bool {
    matches!(
        codec,
        "subrip" | "srt" | "ass" | "ssa" | "webvtt" | "mov_text" | "text"
    )
}

/// How many subtitle streams the recording has, all of which the combined `.mov` must carry. Fails when
/// the recording has a stream the `.mov` cannot hold (picture subtitles, data tracks, attachments such
/// as fonts): combining would drop it, and the original is deleted afterwards, so the caller must keep
/// everything as it is instead. Video and audio are always carried.
fn carried_subtitles(video: &Path) -> Result<usize, MediaError> {
    let mut subtitles = 0;
    for stream in probe_streams(video)? {
        match stream.kind.as_str() {
            "video" | "audio" => {}
            "subtitle" if is_text_subtitle(&stream.codec) => subtitles += 1,
            kind => {
                return Err(MediaError::Failed {
                    tool: "ffmpeg",
                    message: format!(
                        "the recording has a {kind} stream ({}) that a .mov file cannot hold",
                        stream.codec
                    ),
                })
            }
        }
    }
    Ok(subtitles)
}

/// A video stream's packet count and how long its packets cover, read from the packets themselves
/// (not from the container's overall duration, which the audio can stretch).
#[derive(Debug, Clone, Copy, PartialEq)]
struct VideoStats {
    packets: usize,
    /// Seconds from the first packet's time to the end of the last; `None` when the file gives no times.
    span: Option<f64>,
}

fn video_stats(path: &Path, video_stream: usize) -> Result<VideoStats, MediaError> {
    let output = run(
        "ffprobe",
        Command::new(tool_path("ffprobe"))
            .args([
                "-v",
                "error",
                "-select_streams",
                &format!("v:{video_stream}"),
            ])
            .args(["-show_entries", "packet=pts_time,duration_time"])
            .args(["-of", "csv=p=0"])
            .arg(path),
    )?;
    Ok(parse_video_stats(&String::from_utf8_lossy(&output.stdout)))
}

fn parse_video_stats(csv: &str) -> VideoStats {
    let mut packets = 0;
    let (mut first, mut end) = (f64::INFINITY, f64::NEG_INFINITY);
    for line in csv.lines().filter(|l| !l.trim().is_empty()) {
        packets += 1;
        let mut fields = line.split(',').map(|f| f.trim().parse::<f64>().ok());
        if let Some(Some(pts)) = fields.next() {
            let length = fields.next().flatten().unwrap_or(0.0);
            first = first.min(pts);
            end = end.max(pts + length);
        }
    }
    VideoStats {
        packets,
        span: (end >= first).then_some(end - first),
    }
}

/// Checks the combined file against the recording it was made from, before the caller deletes anything:
/// the audio lanes are exactly `expected_titles` in that order (`None`: any name), every video stream
/// has the same packets over the same time as in the source (independent of how long the audio is), the
/// subtitle streams are all there, and the file is not shorter overall.
fn verify_combined(
    source: &Path,
    output: &Path,
    expected_titles: &[Option<&str>],
    source_subtitles: usize,
    source_duration: f64,
) -> Result<(), MediaError> {
    let fail = |message: String| MediaError::Failed {
        tool: "ffprobe",
        message,
    };
    let combined = audio_streams(output)?;
    let lanes_match = combined.len() == expected_titles.len()
        && combined.iter().zip(expected_titles).all(|(have, want)| {
            want.is_none_or(|want| have.title.as_deref().map(str::trim) == Some(want))
        });
    if !lanes_match {
        return Err(fail(
            "the combined recording does not have the microphone first and the other sound after it"
                .to_string(),
        ));
    }

    let source_streams = probe_streams(source)?;
    let combined_streams = probe_streams(output)?;
    let count =
        |streams: &[StreamInfo], kind: &str| streams.iter().filter(|s| s.kind == kind).count();
    let videos = count(&source_streams, "video");
    if videos == 0 || count(&combined_streams, "video") != videos {
        return Err(fail(
            "the combined recording does not have all of the video".to_string(),
        ));
    }
    for stream in 0..videos {
        let before = video_stats(source, stream)?;
        let after = video_stats(output, stream)?;
        let same_span = match (before.span, after.span) {
            (Some(a), Some(b)) => (a - b).abs() <= 0.5,
            _ => true,
        };
        if before.packets != after.packets || !same_span {
            return Err(fail(format!(
                "the video in the combined recording is shorter or incomplete ({} of {} frames)",
                after.packets, before.packets
            )));
        }
    }
    if count(&combined_streams, "subtitle") != source_subtitles {
        return Err(fail(
            "the combined recording is missing subtitles the video had".to_string(),
        ));
    }

    let combined_duration = duration(output)?;
    if combined_duration + 0.5 < source_duration {
        return Err(fail(format!(
            "the combined recording is shorter ({combined_duration:.1}s) than the video ({source_duration:.1}s)"
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn streams(titles: &[Option<&str>]) -> Vec<AudioStream> {
        titles
            .iter()
            .enumerate()
            .map(|(index_in_audio, t)| AudioStream {
                index_in_audio,
                title: t.map(str::to_string),
            })
            .collect()
    }

    #[test]
    fn recovered_recordings_only_trust_an_exact_microphone_title() {
        assert_eq!(strict_microphone_stream(&streams(&[None])), None);
        assert_eq!(
            strict_microphone_stream(&streams(&[Some("Audio"), Some("Mixed sound")])),
            None
        );
        assert_eq!(
            strict_microphone_stream(&streams(&[Some("Default Input")])),
            None
        );
        assert_eq!(
            strict_microphone_stream(&streams(&[Some("MICROPHONE")])),
            None
        );
        assert_eq!(
            strict_microphone_stream(&streams(&[Some("Microphone 2")])),
            None
        );
        assert_eq!(
            strict_microphone_stream(&streams(&[Some("Computer sound"), Some("Microphone")])),
            Some(1)
        );
    }

    #[test]
    fn microphone_is_picked_when_second() {
        let s = streams(&[Some("Computer sound"), Some("Microphone")]);
        assert_eq!(transcription_stream(&s), Some(1));
    }

    #[test]
    fn microphone_is_picked_when_first_and_case_insensitive() {
        let s = streams(&[Some("MICROPHONE"), Some("Computer sound")]);
        assert_eq!(transcription_stream(&s), Some(0));
    }

    #[test]
    fn single_untitled_stream_is_used() {
        assert_eq!(transcription_stream(&streams(&[None])), Some(0));
    }

    #[test]
    fn two_untitled_streams_use_the_first() {
        assert_eq!(transcription_stream(&streams(&[None, None])), Some(0));
    }

    #[test]
    fn no_audio_means_no_transcription() {
        assert_eq!(transcription_stream(&[]), None);
    }

    #[test]
    fn only_computer_sound_is_never_transcribed() {
        assert_eq!(
            transcription_stream(&streams(&[Some("Computer sound")])),
            None
        );
        assert_eq!(
            transcription_stream(&streams(&[
                Some("Computer sound"),
                Some("Devices: Default output")
            ])),
            None
        );
    }

    #[test]
    fn mixed_sound_is_never_transcribed_even_as_the_unlabelled_fallback() {
        assert_eq!(transcription_stream(&streams(&[Some("Mixed sound")])), None);
        // A real microphone track still wins; an untitled track is still the fallback after mixed sound
        assert_eq!(
            transcription_stream(&streams(&[Some("Mixed sound"), Some("Microphone")])),
            Some(1)
        );
        assert_eq!(
            transcription_stream(&streams(&[Some("Mixed sound"), None])),
            Some(1)
        );
    }

    #[test]
    fn mixed_sound_is_never_labelled_microphone() {
        let dir = std::env::temp_dir().join(format!("reelbrief-mixed-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let video = dir.join("screen.mp4");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=2",
            "-c:v",
            "mpeg4",
            video.to_str().unwrap(),
        ]);
        let mixed = dir.join("mixed.mka");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            "-metadata:s:a:0",
            "title=Mixed sound",
            mixed.to_str().unwrap(),
        ]);
        let out = dir.join("out.mov");
        let err = mux(&video, &mixed, 0, &out).unwrap_err().to_string();
        assert!(err.contains("not the microphone"), "{err}");
        assert!(!out.exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn gpu_screen_recorder_titles_are_recognised() {
        let s = streams(&[
            Some("Devices: Default output"),
            Some("Devices: Default input"),
        ]);
        assert_eq!(transcription_stream(&s), Some(1));
        let s = streams(&[
            Some("Devices: Default input"),
            Some("Devices: Default output"),
        ]);
        assert_eq!(transcription_stream(&s), Some(0));
    }

    #[test]
    fn mic_inside_a_longer_word_is_not_a_microphone() {
        let s = streams(&[Some("Dynamic range"), Some("Microphone")]);
        assert_eq!(transcription_stream(&s), Some(1));
    }

    #[test]
    fn ffprobe_json_gives_titles_with_handler_name_fallback() {
        let json = br#"{"streams":[
            {"index":1,"tags":{"TITLE":"Computer sound","handler_name":"SoundHandler"}},
            {"index":2,"tags":{"handler_name":"Microphone"}},
            {"index":3}]}"#;
        let parsed = parse_audio_streams(json).unwrap();
        assert_eq!(
            parsed,
            streams(&[Some("Computer sound"), Some("Microphone"), None])
        );
        assert!(parse_audio_streams(br#"{"streams":[]}"#)
            .unwrap()
            .is_empty());
        // Output that is not ffprobe's JSON is an error, never "no audio"
        assert!(parse_audio_streams(b"{}").is_err());
        assert!(parse_audio_streams(b"").is_err());
    }

    fn run_ffmpeg(args: &[&str]) {
        let output = Command::new(tool_path("ffmpeg"))
            .args(["-y", "-v", "error"])
            .args(args)
            .stdin(Stdio::null())
            .output()
            .unwrap_or_else(|e| {
                panic!(
                    "ffmpeg is required to run these tests but could not be run ({e}); install ffmpeg and put it on PATH"
                )
            });
        assert!(
            output.status.success(),
            "ffmpeg failed: {}",
            String::from_utf8_lossy(&output.stderr)
        );
    }

    /// Samples of a 16-bit PCM WAV, found via its `data` chunk.
    fn wav_samples(bytes: &[u8]) -> Vec<i16> {
        assert_eq!(&bytes[0..4], b"RIFF");
        let mut pos = 12;
        while pos + 8 <= bytes.len() {
            let size = u32::from_le_bytes(bytes[pos + 4..pos + 8].try_into().unwrap()) as usize;
            if &bytes[pos..pos + 4] == b"data" {
                let end = (pos + 8 + size).min(bytes.len());
                return bytes[pos + 8..end]
                    .as_chunks::<2>()
                    .0
                    .iter()
                    .map(|c| i16::from_le_bytes(*c))
                    .collect();
            }
            pos += 8 + size + (size & 1);
        }
        panic!("no data chunk in WAV");
    }

    /// Estimated frequency in Hz from the zero-crossing rate of 16 kHz samples.
    fn frequency_hz(samples: &[i16]) -> f64 {
        let crossings = samples
            .windows(2)
            .filter(|w| (w[0] < 0) != (w[1] < 0))
            .count();
        crossings as f64 / 2.0 / (samples.len() as f64 / 16_000.0)
    }

    #[test]
    fn extracts_the_microphone_track_from_a_two_track_video() {
        let dir = std::env::temp_dir().join(format!("reelbrief-media-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        // Computer sound (1 kHz) first, microphone (440 Hz) second; MKV keeps `title`, MP4 keeps the
        // handler name
        for (name, extra) in [
            ("two-tracks.mkv", &[][..]),
            (
                "two-tracks.mp4",
                &[
                    "-metadata:s:a:0",
                    "handler_name=Computer sound",
                    "-metadata:s:a:1",
                    "handler_name=Microphone",
                ][..],
            ),
        ] {
            let video = dir.join(name);
            let mut args = vec![
                "-f",
                "lavfi",
                "-i",
                "color=c=black:s=64x64:r=10:d=2",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=1000:duration=2",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=440:duration=2",
                "-map",
                "0:v",
                "-map",
                "1:a",
                "-map",
                "2:a",
                "-metadata:s:a:0",
                "title=Computer sound",
                "-metadata:s:a:1",
                "title=Microphone",
                "-c:v",
                "mpeg4",
                "-c:a",
                "aac",
            ];
            args.extend_from_slice(extra);
            args.push(video.to_str().unwrap());
            run_ffmpeg(&args);

            let found = audio_streams(&video).unwrap();
            assert_eq!(found.len(), 2, "{name}: {found:?}");
            let voice = transcription_stream(&found).unwrap_or_else(|| panic!("{name}: {found:?}"));
            assert_eq!(voice, 1, "{name}: {found:?}");

            let wav = dir.join(format!("{name}.wav"));
            extract_audio_wav(&video, &wav, voice).unwrap();
            let samples = wav_samples(&std::fs::read(&wav).unwrap());
            assert!(
                samples.len() > 16_000,
                "{name}: only {} samples",
                samples.len()
            );
            let hz = frequency_hz(&samples);
            assert!(
                (400.0..480.0).contains(&hz),
                "{name}: extracted audio is {hz:.0} Hz, expected the 440 Hz microphone track"
            );
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn unreadable_file_is_an_error_not_no_audio() {
        let missing = std::env::temp_dir().join("reelbrief-no-such-file-for-test.mp4");
        assert!(audio_streams(&missing).is_err());
    }

    #[test]
    fn mux_puts_microphone_first_keeps_computer_sound_and_never_cuts_the_video() {
        let dir = std::env::temp_dir().join(format!("reelbrief-mux-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mic_short = dir.join("mic-short.wav");
        let mic_long = dir.join("mic-long.wav");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            mic_short.to_str().unwrap(),
        ]);
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=6",
            mic_long.to_str().unwrap(),
        ]);

        for ext in ["mkv", "mp4"] {
            // 3 s of video with Computer sound (1 kHz) already inside it
            let video = dir.join(format!("screen.{ext}"));
            let mut args = vec![
                "-f",
                "lavfi",
                "-i",
                "color=c=black:s=64x64:r=10:d=3",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=1000:duration=3",
                "-map",
                "0:v",
                "-map",
                "1:a",
                "-metadata:s:a:0",
                "title=Computer sound",
                "-metadata:s:a:0",
                "handler_name=Computer sound",
                "-c:v",
                "mpeg4",
                "-c:a",
                "aac",
            ];
            args.push(video.to_str().unwrap());
            run_ffmpeg(&args);

            for (mic, label) in [(&mic_short, "short-mic"), (&mic_long, "long-mic")] {
                let out = dir.join(format!("{ext}-{label}.mov"));
                mux(&video, mic, 0, &out).unwrap_or_else(|e| panic!("{ext} {label}: {e}"));
                let found = audio_streams(&out).unwrap();
                assert_eq!(
                    found,
                    streams(&[Some("Microphone"), Some("Computer sound")]),
                    "{ext} {label}"
                );
                assert!(
                    duration(&out).unwrap() >= 2.8,
                    "{ext} {label}: video was cut short"
                );
                assert!(video_stats(&out, 0).unwrap().packets >= 1);

                let hz_of = |stream: usize| {
                    let wav = dir.join(format!("{ext}-{label}-{stream}.wav"));
                    extract_audio_wav(&out, &wav, stream).unwrap();
                    frequency_hz(&wav_samples(&std::fs::read(&wav).unwrap()))
                };
                assert!(
                    (400.0..480.0).contains(&hz_of(0)),
                    "{ext} {label}: first track is not the microphone"
                );
                assert!(
                    (900.0..1100.0).contains(&hz_of(1)),
                    "{ext} {label}: Computer sound was lost"
                );
            }
        }

        // A silent screen video just gains the microphone
        let silent = dir.join("silent.mp4");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=3",
            "-c:v",
            "mpeg4",
            silent.to_str().unwrap(),
        ]);
        let out = dir.join("silent.mov");
        mux(&silent, &mic_short, 0, &out).unwrap();
        assert_eq!(audio_streams(&out).unwrap(), streams(&[Some("Microphone")]));
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn tone_hz(video: &Path, stream: usize) -> f64 {
        let wav = video.with_extension(format!("{stream}.wav"));
        extract_audio_wav(video, &wav, stream).unwrap();
        frequency_hz(&wav_samples(&std::fs::read(&wav).unwrap()))
    }

    #[test]
    fn mux_uses_the_microphone_stream_that_was_selected_not_the_first() {
        let dir = std::env::temp_dir().join(format!("reelbrief-mux-m4a-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        // The separate file has Computer sound (1 kHz) first and the microphone (440 Hz) second
        let two_tracks = dir.join("two.m4a");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=2",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            "-map",
            "0:a",
            "-map",
            "1:a",
            "-metadata:s:a:0",
            "title=Computer sound",
            "-metadata:s:a:0",
            "handler_name=Computer sound",
            "-metadata:s:a:1",
            "title=Microphone",
            "-metadata:s:a:1",
            "handler_name=Microphone",
            "-c:a",
            "aac",
            "-f",
            "mp4",
            two_tracks.to_str().unwrap(),
        ]);
        let found = audio_streams(&two_tracks).unwrap();
        let voice = transcription_stream(&found).unwrap();
        assert_eq!(voice, 1, "{found:?}");

        let silent = dir.join("silent.mp4");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=3",
            "-c:v",
            "mpeg4",
            silent.to_str().unwrap(),
        ]);
        let out = dir.join("out.mov");
        mux(&silent, &two_tracks, voice, &out).unwrap();
        assert_eq!(
            audio_streams(&out).unwrap(),
            streams(&[Some("Microphone"), Some("Computer sound")])
        );
        assert!(
            (400.0..480.0).contains(&tone_hz(&out, 0)),
            "first track is not the real microphone"
        );
        assert!(
            (900.0..1100.0).contains(&tone_hz(&out, 1)),
            "Computer sound was lost"
        );

        // Computer sound is never relabelled as the microphone
        let err = mux(&silent, &two_tracks, 0, &dir.join("bad.mov")).unwrap_err();
        assert!(err.to_string().contains("computer sound"), "{err}");
        assert!(mux(&silent, &two_tracks, 5, &dir.join("bad2.mov")).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn mux_converts_audio_the_mov_container_cannot_hold() {
        let dir = std::env::temp_dir().join(format!("reelbrief-mux-opus-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let video = dir.join("screen.mkv");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=3",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=3",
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
        ]);
        assert_eq!(audio_codecs(&video).unwrap(), vec!["opus"]);
        let mic = dir.join("mic.wav");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=3",
            mic.to_str().unwrap(),
        ]);

        let out = dir.join("out.mov");
        mux(&video, &mic, 0, &out).unwrap();
        assert_eq!(
            audio_streams(&out).unwrap(),
            streams(&[Some("Microphone"), Some("Computer sound")])
        );
        assert!((400.0..480.0).contains(&tone_hz(&out, 0)));
        assert!(
            (900.0..1100.0).contains(&tone_hz(&out, 1)),
            "the Opus track was lost"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn video_stats_count_packets_and_cover_their_time() {
        let stats = parse_video_stats("0.000000,0.100000\n0.100000,0.100000\n0.200000,N/A\n");
        assert_eq!(stats.packets, 3);
        assert!((stats.span.unwrap() - 0.2).abs() < 1e-9);
        let none = parse_video_stats("N/A,N/A\n");
        assert_eq!((none.packets, none.span), (1, None));
        assert_eq!(parse_video_stats("").packets, 0);
    }

    #[test]
    fn a_shortened_video_with_long_audio_is_not_accepted() {
        let dir = std::env::temp_dir().join(format!("reelbrief-verify-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let source = dir.join("source.mp4");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=3",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=3",
            "-map",
            "0:v",
            "-map",
            "1:a",
            "-c:v",
            "mpeg4",
            "-c:a",
            "aac",
            source.to_str().unwrap(),
        ]);
        // The counterexample: only 1 s of the video, but 3 s of sound, so the file as a whole is as long
        // as the source
        let bad = dir.join("bad.mov");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=1",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=3",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=1000:duration=3",
            "-map",
            "0:v",
            "-map",
            "1:a",
            "-map",
            "2:a",
            "-metadata:s:a:0",
            "handler_name=Microphone",
            "-metadata:s:a:1",
            "handler_name=Computer sound",
            "-c:v",
            "mpeg4",
            "-c:a",
            "aac",
            "-f",
            "mov",
            bad.to_str().unwrap(),
        ]);
        let titles = [Some("Microphone"), Some("Computer sound")];
        assert!(
            duration(&bad).unwrap() + 0.5 >= duration(&source).unwrap(),
            "the container alone would not notice the shortened video"
        );
        let err = verify_combined(&source, &bad, &titles, 0, duration(&source).unwrap())
            .unwrap_err()
            .to_string();
        assert!(err.contains("video"), "{err}");

        // Wrong lane order or names are rejected as well
        let swapped = [Some("Computer sound"), Some("Microphone")];
        let err = verify_combined(&source, &bad, &swapped, 0, 1.0)
            .unwrap_err()
            .to_string();
        assert!(err.contains("microphone first"), "{err}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn text_subtitles_are_carried_and_streams_the_mov_cannot_hold_stop_the_combining() {
        let dir = std::env::temp_dir().join(format!("reelbrief-subs-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let srt = dir.join("subs.srt");
        std::fs::write(&srt, "1\n00:00:00,500 --> 00:00:01,500\nHello there\n").unwrap();
        let font = dir.join("font.ttf");
        std::fs::write(&font, b"not really a font").unwrap();
        let mic = dir.join("mic.wav");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            mic.to_str().unwrap(),
        ]);
        let with_subs = dir.join("subs.mkv");
        run_ffmpeg(&[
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
            with_subs.to_str().unwrap(),
        ]);
        assert_eq!(carried_subtitles(&with_subs).unwrap(), 1);
        let out = dir.join("subs.mov");
        mux(&with_subs, &mic, 0, &out).unwrap();
        let kinds: Vec<_> = probe_streams(&out)
            .unwrap()
            .into_iter()
            .map(|s| s.kind)
            .collect();
        assert_eq!(
            kinds.iter().filter(|k| *k == "subtitle").count(),
            1,
            "{kinds:?}"
        );
        assert_eq!(
            kinds.iter().filter(|k| *k == "audio").count(),
            2,
            "{kinds:?}"
        );

        // A font attached to the .mkv cannot go into the .mov: nothing is written
        let with_font = dir.join("font.mkv");
        run_ffmpeg(&[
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
            "-attach",
            font.to_str().unwrap(),
            "-metadata:s:t:0",
            "mimetype=application/x-truetype-font",
            "-c:v",
            "mpeg4",
            "-c:a",
            "libopus",
            with_font.to_str().unwrap(),
        ]);
        let refused = dir.join("font.mov");
        let err = mux(&with_font, &mic, 0, &refused).unwrap_err().to_string();
        assert!(err.contains("cannot hold"), "{err}");
        assert!(!refused.exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn extract_audio_wav_preserves_leading_silence_for_late_audio_track() {
        let dir = std::env::temp_dir().join(format!("reelbrief-late-audio-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let video = dir.join("late.mkv");
        run_ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "color=c=black:s=64x64:r=10:d=3",
            "-itsoffset",
            "1.0",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2",
            "-map",
            "0:v",
            "-map",
            "1:a",
            "-metadata:s:a:0",
            "title=Microphone",
            "-c:v",
            "mpeg4",
            "-c:a",
            "aac",
            video.to_str().unwrap(),
        ]);
        let wav = dir.join("out.wav");
        extract_audio_wav(&video, &wav, 0).unwrap();
        let samples = wav_samples(&std::fs::read(&wav).unwrap());
        let silent_prefix_end = (0.85 * 16_000.0) as usize;
        assert!(
            samples.len() > 24_000,
            "expected >= 1.5s of audio samples, got {}",
            samples.len()
        );
        let max_prefix = samples[..silent_prefix_end]
            .iter()
            .map(|s| s.unsigned_abs())
            .max()
            .unwrap_or(0);
        assert!(
            max_prefix < 200,
            "leading silence was lost: max amplitude in first 0.85s = {max_prefix}"
        );
        let onset = samples
            .iter()
            .position(|s| s.unsigned_abs() > 1000)
            .expect("tone should appear");
        let onset_sec = onset as f64 / 16_000.0;
        assert!(
            (0.95..=1.05).contains(&onset_sec),
            "tone onset expected ~1.0s (±50ms), got {onset_sec:.3}s"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }
}
