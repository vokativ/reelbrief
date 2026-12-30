//! Port of `Sources/FeedbackCore/SubtitleWriter.swift`: what was said, as an `.srt` subtitle file
//! (YouTube, VLC, editors, AI tools). Same name as the video, next to it.

use crate::models::TranscriptWord;
use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

const MAX_LINE: usize = 42;
const MAX_CUE_CHARS: usize = 74;
const MAX_CUE_SEC: f64 = 6.0;
const NEW_CUE_PAUSE_SEC: f64 = 0.8;

/// Cue rules (same as macOS): ≤ 2 lines of ≤ 42 characters, ≤ 6 s on screen, a new cue after a
/// sentence ends or a pause longer than 0.8 s.
pub fn srt(words: &[TranscriptWord]) -> String {
    let mut cues: Vec<(f64, f64, String)> = Vec::new();
    let mut current: Vec<TranscriptWord> = Vec::new();

    fn joined(words: &[TranscriptWord]) -> String {
        words.iter().map(|w| w.text.as_str()).collect::<Vec<_>>().join(" ")
    }
    let flush = |current: &mut Vec<TranscriptWord>, cues: &mut Vec<(f64, f64, String)>| {
        if let (Some(first), Some(last)) = (current.first(), current.last()) {
            let text = joined(current)
                .replace(" ,", ",")
                .replace(" .", ".")
                .trim()
                .to_string();
            if !text.is_empty() {
                cues.push((first.start_sec, last.end_sec.max(first.start_sec + 0.5), text));
            }
        }
        current.clear();
    };

    for word in words {
        let trimmed = word.text.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let (Some(first), Some(last)) = (current.first(), current.last()) {
            let length = joined(&current).chars().count() + 1 + trimmed.chars().count();
            let pause = word.start_sec - last.end_sec;
            let ends_sentence = last.text.ends_with(['.', '?', '!']);
            if pause > NEW_CUE_PAUSE_SEC
                || ends_sentence
                || length > MAX_CUE_CHARS
                || word.end_sec - first.start_sec > MAX_CUE_SEC
            {
                flush(&mut current, &mut cues);
            }
        }
        current.push(TranscriptWord {
            start_sec: word.start_sec,
            end_sec: word.end_sec,
            text: trimmed.to_string(),
        });
    }
    flush(&mut current, &mut cues);

    let mut out = String::new();
    for (i, (start, end, text)) in cues.iter().enumerate() {
        // at least 100 ms on screen, but never overlap the next cue
        let mut end = end.max(start + 0.1);
        if let Some(next) = cues.get(i + 1).filter(|next| next.0 > *start) {
            end = end.min(next.0);
        }
        out.push_str(&format!(
            "{}\n{} --> {}\n{}\n\n",
            i + 1,
            timestamp(*start),
            timestamp(end),
            wrap(text)
        ));
    }
    out
}

/// Writes `text` to a temp file in `dest`'s folder, syncs it, and publishes it to `dest` without
/// ever replacing an existing file (returning `ErrorKind::AlreadyExists` if one is already there).
pub fn write_srt_no_replace(text: &str, dest: &Path) -> io::Result<()> {
    if fs::symlink_metadata(dest).is_ok() {
        return Err(io::Error::new(
            io::ErrorKind::AlreadyExists,
            format!("{} already exists", dest.display()),
        ));
    }
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let name = dest
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "subtitles.srt".to_string());
    let tmp = dest.with_file_name(format!(
        ".{name}.{}-{nanos}-{}.tmp",
        std::process::id(),
        COUNTER.fetch_add(1, Ordering::Relaxed)
    ));
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&tmp)?;
    let published = file
        .write_all(text.as_bytes())
        .and_then(|()| file.sync_all())
        .and_then(|()| {
            drop(file);
            match fs::hard_link(&tmp, dest) {
                Ok(()) => Ok(()),
                Err(err) if err.kind() == io::ErrorKind::AlreadyExists => Err(err),
                Err(link_err) => rename_no_replace(&tmp, dest, link_err),
            }
        });
    let _ = fs::remove_file(&tmp);
    published
}

#[cfg(target_os = "linux")]
fn rename_no_replace(tmp: &Path, dest: &Path, _fallback_err: io::Error) -> io::Result<()> {
    use std::ffi::{c_char, c_int, c_uint, CString};
    use std::os::unix::ffi::OsStrExt;
    extern "C" {
        fn renameat2(
            olddirfd: c_int,
            oldpath: *const c_char,
            newdirfd: c_int,
            newpath: *const c_char,
            flags: c_uint,
        ) -> c_int;
    }
    const AT_FDCWD: c_int = -100;
    const RENAME_NOREPLACE: c_uint = 1;
    let old = CString::new(tmp.as_os_str().as_bytes())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid temporary subtitle path"))?;
    let new = CString::new(dest.as_os_str().as_bytes())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "invalid subtitle destination path"))?;
    let rc = unsafe { renameat2(AT_FDCWD, old.as_ptr(), AT_FDCWD, new.as_ptr(), RENAME_NOREPLACE) };
    if rc == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[cfg(not(target_os = "linux"))]
fn rename_no_replace(_tmp: &Path, _dest: &Path, fallback_err: io::Error) -> io::Result<()> {
    Err(fallback_err)
}

/// Writes `<video name>.srt` next to the video without replacing an existing file.
/// `None` when nothing was said.
pub fn write_next_to(words: &[TranscriptWord], video: &Path) -> io::Result<Option<PathBuf>> {
    let text = srt(words);
    if text.is_empty() {
        return Ok(None);
    }
    let path = video.with_extension("srt");
    write_srt_no_replace(&text, &path)?;
    Ok(Some(path))
}

/// `HH:MM:SS,mmm`
pub fn timestamp(seconds: f64) -> String {
    let ms = (seconds.max(0.0) * 1000.0).round() as u64;
    format!(
        "{:02}:{:02}:{:02},{:03}",
        ms / 3_600_000,
        (ms / 60_000) % 60,
        (ms / 1000) % 60,
        ms % 1000
    )
}

/// Splits a long cue into two balanced lines.
fn wrap(text: &str) -> String {
    if text.chars().count() <= MAX_LINE {
        return text.to_string();
    }
    let words: Vec<&str> = text.split(' ').collect();
    if words.len() < 2 {
        return text.to_string();
    }
    let mut best = (1, usize::MAX);
    for i in 1..words.len() {
        let a = words[..i].join(" ").chars().count();
        let b = words[i..].join(" ").chars().count();
        if a.abs_diff(b) < best.1 {
            best = (i, a.abs_diff(b));
        }
    }
    format!("{}\n{}", words[..best.0].join(" "), words[best.0..].join(" "))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(text: &str, start: f64, step: f64) -> Vec<TranscriptWord> {
        text.split(' ')
            .enumerate()
            .map(|(i, w)| TranscriptWord {
                start_sec: start + i as f64 * step,
                end_sec: start + i as f64 * step + 0.25,
                text: w.to_string(),
            })
            .collect()
    }

    #[test]
    fn same_cues_as_macos() {
        let mut w = words("The settings page is slow.", 1.0, 0.3);
        w.extend(words("Why does export do nothing?", 4.0, 0.3));
        let srt = srt(&w);
        assert!(srt.starts_with("1\n00:00:01,000 --> "));
        assert!(srt.contains("\n2\n00:00:04,000 --> "));
        assert!(srt.contains("The settings page is slow.\n"));
        assert!(srt.contains("Why does export do nothing?\n"));
    }

    #[test]
    fn long_speech_becomes_short_two_line_cues() {
        let long = vec!["word"; 60].join(" ");
        let srt = srt(&words(&long, 0.0, 0.2));
        for block in srt.split("\n\n").filter(|b| !b.is_empty()) {
            let text_lines: Vec<&str> = block.lines().skip(2).collect();
            assert!(text_lines.len() <= 2, "{block}");
            assert!(text_lines.iter().all(|l| l.chars().count() <= MAX_LINE), "{block}");
        }
    }

    #[test]
    fn one_long_word_makes_no_blank_line() {
        let srt = srt(&words(&"a".repeat(50), 0.0, 0.2));
        assert!(!srt.contains("\n\n\n"), "{srt}");
    }

    #[test]
    fn cues_never_overlap_and_hours_format() {
        assert_eq!(timestamp(3725.5), "01:02:05,500");
        let w = vec![
            TranscriptWord { start_sec: 0.0, end_sec: 2.0, text: "Hello.".into() },
            TranscriptWord { start_sec: 1.5, end_sec: 3.0, text: "Again.".into() },
        ];
        assert!(srt(&w).contains("00:00:00,000 --> 00:00:01,500"));
    }

    #[test]
    fn cue_under_100ms_does_not_overlap_next_cue() {
        let w = vec![
            TranscriptWord { start_sec: 0.0, end_sec: 0.04, text: "Hi.".into() },
            TranscriptWord { start_sec: 0.05, end_sec: 0.20, text: "There".into() },
        ];
        let out = srt(&w);
        // "start --> end" lines of each cue (fixed-width timestamps compare as text)
        let ranges: Vec<Vec<&str>> =
            out.lines().filter(|l| l.contains(" --> ")).map(|l| l.split(" --> ").collect()).collect();
        assert_eq!(ranges.len(), 2);
        assert!(ranges[0][1] <= ranges[1][0], "{out}");
    }

    #[test]
    fn writes_next_to_the_video() {
        let dir = std::env::temp_dir().join(format!("reelbrief-srt-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let video = dir.join("ReelBrief_2026-12-07_16-12-05.mp4");
        let path = write_next_to(&words("Hi there.", 0.0, 0.3), &video)
            .unwrap()
            .unwrap();
        assert_eq!(path.file_name().unwrap(), "ReelBrief_2026-12-07_16-12-05.srt");
        // No staging temp file left behind
        let files: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(files, vec!["ReelBrief_2026-12-07_16-12-05.srt"]);

        // Existing .srt is never overwritten
        let err = write_next_to(&words("Replacement.", 0.0, 0.3), &video).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::AlreadyExists);
        assert!(fs::read_to_string(&path).unwrap().contains("Hi there."));

        assert!(write_next_to(&[], &video).unwrap().is_none());
        let _ = fs::remove_dir_all(&dir);
    }
}
