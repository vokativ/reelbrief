use serde::{Deserialize, Serialize};
use std::fmt;
use std::fs;
use std::path::Path;
use std::str::FromStr;
use thiserror::Error;

pub const LOG_WINDOW_BEFORE_SEC: f64 = 8.0;
pub const LOG_WINDOW_AFTER_SEC: f64 = 2.0;
pub const DEFAULT_MAX_LOG_LINES: usize = 25;

#[derive(Debug, Error)]
pub enum LogError {
    #[error("failed to read log file: {0}")]
    Io(#[from] std::io::Error),
    #[error("invalid log format '{0}' (expected android or ios)")]
    InvalidFormat(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DeviceLogPlatform {
    AndroidLogcat,
    IosNdjson,
}

impl fmt::Display for DeviceLogPlatform {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::AndroidLogcat => write!(f, "android"),
            Self::IosNdjson => write!(f, "ios"),
        }
    }
}

impl FromStr for DeviceLogPlatform {
    type Err = LogError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s.trim().to_ascii_lowercase().as_str() {
            "android" | "logcat" | "androidlogcat" => Ok(Self::AndroidLogcat),
            "ios" | "ndjson" | "iosndjson" => Ok(Self::IosNdjson),
            other => Err(LogError::InvalidFormat(other.to_string())),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceLogEntry {
    pub timestamp_epoch: f64,
    pub relative_sec: f64,
    pub level: String,
    pub tag: String,
    pub message: String,
    pub is_error: bool,
}

/// Detect whether a log file is Android `logcat` or iOS `ndjson`.
pub fn detect_log_platform(content: &str) -> DeviceLogPlatform {
    for line in content.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if trimmed.starts_with('{') && trimmed.ends_with('}') {
            return DeviceLogPlatform::IosNdjson;
        }
        return DeviceLogPlatform::AndroidLogcat;
    }
    DeviceLogPlatform::AndroidLogcat
}

/// Read and parse a device log file from disk.
pub fn parse_log_file(
    path: &Path,
    platform: Option<DeviceLogPlatform>,
    recording_start_epoch: Option<f64>,
) -> Result<(DeviceLogPlatform, Vec<DeviceLogEntry>), LogError> {
    let content = fs::read_to_string(path)?;
    let resolved_platform = platform.unwrap_or_else(|| detect_log_platform(&content));

    let mut entries = match resolved_platform {
        DeviceLogPlatform::AndroidLogcat => {
            parse_android_logcat(&content, recording_start_epoch.unwrap_or(0.0))
        }
        DeviceLogPlatform::IosNdjson => {
            parse_ios_ndjson(&content, recording_start_epoch.unwrap_or(0.0))
        }
    };

    // If no recording_start_epoch was provided, anchor relative_sec to the first log line.
    if recording_start_epoch.is_none() {
        if let Some(first_epoch) = entries.first().map(|e| e.timestamp_epoch) {
            for entry in &mut entries {
                entry.relative_sec = entry.timestamp_epoch - first_epoch;
            }
        }
    }

    Ok((resolved_platform, entries))
}

/// Parse Android `adb logcat -v epoch,usec` lines.
///
/// Expected line format:
/// `1700000012.345678  1234  5678 E AndroidRuntime: FATAL EXCEPTION: main`
pub fn parse_android_logcat(content: &str, recording_start_epoch: f64) -> Vec<DeviceLogEntry> {
    let mut entries = Vec::new();

    for raw_line in content.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with("--------- beginning of") {
            continue;
        }

        let mut parts = line.split_whitespace();
        let Some(epoch_str) = parts.next() else {
            continue;
        };
        let Ok(timestamp_epoch) = epoch_str.parse::<f64>() else {
            continue;
        };

        // Skip PID and TID tokens.
        let Some(_pid) = parts.next() else { continue };
        let Some(_tid) = parts.next() else { continue };
        let Some(level_token) = parts.next() else {
            continue;
        };

        let level = normalize_android_level(level_token);

        // Find the remainder of the line after the level token.
        let rest = match find_after_nth_token(line, 4) {
            Some(r) => r.trim(),
            None => continue,
        };

        let (tag, message) = match rest.split_once(':') {
            Some((t, m)) => (t.trim().to_string(), m.trim().to_string()),
            None => ("Android".to_string(), rest.to_string()),
        };

        let is_error = is_error_entry(&level, &tag, &message);
        entries.push(DeviceLogEntry {
            timestamp_epoch,
            relative_sec: timestamp_epoch - recording_start_epoch,
            level,
            tag,
            message,
            is_error,
        });
    }

    entries
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct IosNdjsonLine {
    timestamp: Option<String>,
    timestamp_epoch: Option<f64>,
    message_type: Option<String>,
    subsystem: Option<String>,
    process_image_path: Option<String>,
    event_message: Option<String>,
}

/// Parse iOS `xcrun simctl spawn booted log stream --style ndjson` lines.
pub fn parse_ios_ndjson(content: &str, recording_start_epoch: f64) -> Vec<DeviceLogEntry> {
    let mut entries = Vec::new();

    for raw_line in content.lines() {
        let line = raw_line.trim();
        if !line.starts_with('{') {
            continue;
        }

        let Ok(parsed) = serde_json::from_str::<IosNdjsonLine>(line) else {
            continue;
        };

        let Some(message) = parsed.event_message.map(|m| m.trim().to_string()) else {
            continue;
        };
        if message.is_empty() {
            continue;
        }

        let timestamp_epoch = parsed
            .timestamp_epoch
            .or_else(|| parsed.timestamp.as_deref().and_then(parse_iso8601_to_epoch));
        let Some(timestamp_epoch) = timestamp_epoch else {
            continue;
        };

        let level = normalize_ios_level(parsed.message_type.as_deref().unwrap_or("Default"));
        let tag = parsed
            .subsystem
            .filter(|s| !s.trim().is_empty())
            .or_else(|| {
                parsed.process_image_path.as_deref().and_then(|p| {
                    p.rsplit('/').next().map(|name| name.to_string())
                })
            })
            .unwrap_or_else(|| "iOS".to_string());

        let is_error = is_error_entry(&level, &tag, &message);
        entries.push(DeviceLogEntry {
            timestamp_epoch,
            relative_sec: timestamp_epoch - recording_start_epoch,
            level,
            tag,
            message,
            is_error,
        });
    }

    entries
}

/// Slice logs within `[moment_sec - 8s, moment_sec + 2s]`, filter OS noise,
/// prioritize errors and entries closest to `moment_sec`, and return sorted chronologically.
pub fn slice_logs_for_moment(
    entries: &[DeviceLogEntry],
    moment_sec: f64,
    max_lines: usize,
) -> Vec<DeviceLogEntry> {
    let start_sec = moment_sec - LOG_WINDOW_BEFORE_SEC;
    let end_sec = moment_sec + LOG_WINDOW_AFTER_SEC;

    let mut candidates: Vec<&DeviceLogEntry> = entries
        .iter()
        .filter(|e| e.relative_sec >= start_sec && e.relative_sec <= end_sec)
        .filter(|e| e.is_error || !is_noisy_entry(e))
        .collect();

    if candidates.len() > max_lines {
        candidates.sort_by(|a, b| {
            b.is_error.cmp(&a.is_error).then_with(|| {
                let da = (a.relative_sec - moment_sec).abs();
                let db = (b.relative_sec - moment_sec).abs();
                da.total_cmp(&db)
            })
        });
        candidates.truncate(max_lines);
    }

    candidates.sort_by(|a, b| a.relative_sec.total_cmp(&b.relative_sec));
    candidates.into_iter().cloned().collect()
}

fn normalize_android_level(token: &str) -> String {
    match token.trim() {
        "V" => "VERBOSE".to_string(),
        "D" => "DEBUG".to_string(),
        "I" => "INFO".to_string(),
        "W" => "WARN".to_string(),
        "E" => "ERROR".to_string(),
        "F" | "A" => "FATAL".to_string(),
        other => other.to_ascii_uppercase(),
    }
}

fn normalize_ios_level(token: &str) -> String {
    match token.trim().to_ascii_lowercase().as_str() {
        "fault" => "FATAL".to_string(),
        "error" => "ERROR".to_string(),
        "info" => "INFO".to_string(),
        "debug" => "DEBUG".to_string(),
        _ => "INFO".to_string(),
    }
}

fn is_error_entry(level: &str, tag: &str, message: &str) -> bool {
    if matches!(level, "ERROR" | "FATAL") {
        return true;
    }

    let combined = format!("{tag} {message}").to_ascii_lowercase();
    const ERROR_KEYWORDS: &[&str] = &[
        "fatal",
        "exception",
        "anr ",
        "sigsegv",
        "sigabrt",
        "crash",
        "outofmemory",
        "unhandled",
        "http 500",
        "status 500",
        "status=500",
        "http 404",
        "status 404",
        "status=404",
        " 500 ",
        " 404 ",
        "timed out",
        "timeout",
    ];

    ERROR_KEYWORDS.iter().any(|kw| combined.contains(kw))
}

fn is_noisy_entry(entry: &DeviceLogEntry) -> bool {
    const NOISY_TAGS: &[&str] = &[
        "SurfaceFlinger",
        "BufferQueueProducer",
        "Choreographer",
        "AudioFlinger",
        "OpenGLRenderer",
        "libEGL",
        "ViewRootImpl",
        "InputMethodManager",
        "InsetsController",
        "com.apple.runningboard",
        "com.apple.frontboard",
        "com.apple.UIKit",
        "boringssl",
    ];

    if NOISY_TAGS
        .iter()
        .any(|noisy| entry.tag.eq_ignore_ascii_case(noisy) || entry.tag.contains(noisy))
    {
        return true;
    }

    let msg_lower = entry.message.to_ascii_lowercase();
    msg_lower.contains("vsync") || msg_lower.contains("skipped 0 frames")
}

fn find_after_nth_token(line: &str, n: usize) -> Option<&str> {
    let mut in_token = false;
    let mut count = 0_usize;

    for (idx, ch) in line.char_indices() {
        if ch.is_whitespace() {
            if in_token {
                in_token = false;
                if count == n {
                    return Some(&line[idx..]);
                }
            }
        } else if !in_token {
            in_token = true;
            count += 1;
        }
    }
    None
}

/// Pure-Rust ISO-8601 parser for iOS unified log timestamps:
/// e.g. `2026-12-05 14:00:12.345678+0000`, `2026-12-05T14:00:12.345Z`, `2026-12-05 14:00:12-05:00`.
pub fn parse_iso8601_to_epoch(input: &str) -> Option<f64> {
    let s = input.trim();
    if s.len() < 19 {
        return None;
    }

    let year: i64 = s.get(0..4)?.parse().ok()?;
    let month: i64 = s.get(5..7)?.parse().ok()?;
    let day: i64 = s.get(8..10)?.parse().ok()?;
    let hour: i64 = s.get(11..13)?.parse().ok()?;
    let minute: i64 = s.get(14..16)?.parse().ok()?;
    let second: i64 = s.get(17..19)?.parse().ok()?;

    let mut rest = &s[19..];
    let mut frac_sec = 0.0_f64;

    if let Some(after_dot) = rest.strip_prefix('.') {
        let digits_len = after_dot
            .bytes()
            .take_while(|b| b.is_ascii_digit())
            .count();
        if digits_len > 0 {
            let frac_str = format!("0.{}", &after_dot[..digits_len]);
            frac_sec = frac_str.parse::<f64>().unwrap_or(0.0);
        }
        rest = &after_dot[digits_len..];
    }

    let tz_offset_sec: i64 = if rest.is_empty() || rest == "Z" || rest == "z" {
        0
    } else if rest.starts_with('+') || rest.starts_with('-') {
        let sign: i64 = if rest.starts_with('-') { -1 } else { 1 };
        let tz = rest[1..].replace(':', "");
        if tz.len() >= 4 {
            let tz_h: i64 = tz.get(0..2)?.parse().ok()?;
            let tz_m: i64 = tz.get(2..4)?.parse().ok()?;
            sign * (tz_h * 3600 + tz_m * 60)
        } else {
            0
        }
    } else {
        0
    };

    let days = days_from_civil(year, month, day);
    let whole_sec = days * 86_400 + hour * 3_600 + minute * 60 + second - tz_offset_sec;
    Some(whole_sec as f64 + frac_sec)
}

/// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let y = year - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let m = month + if month > 2 { -3 } else { 9 };
    let doy = (153 * m + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_android_logcat_and_slices_window() {
        let start = 1_700_000_000.0;
        let sample = "\
--------- beginning of main
1700000001.000000  1000  1001 I SurfaceFlinger: frame queued
1700000005.500000  1000  1001 I CheckoutVM: Tapped pay button
1700000009.250000  1000  1001 E AndroidRuntime: FATAL EXCEPTION: main
1700000020.000000  1000  1001 I CheckoutVM: Outside window
";

        let entries = parse_android_logcat(sample, start);
        assert_eq!(entries.len(), 4);
        assert!(entries[2].is_error);
        assert_eq!(entries[2].level, "ERROR");

        // Moment at t = 10.0s => window [2.0s, 12.0s]
        let slice = slice_logs_for_moment(&entries, 10.0, 25);
        assert_eq!(slice.len(), 2);
        assert_eq!(slice[0].tag, "CheckoutVM");
        assert_eq!(slice[1].tag, "AndroidRuntime");
        assert!(slice[1].is_error);
    }

    #[test]
    fn parses_ios_ndjson_and_highlights_http_errors() {
        let start = parse_iso8601_to_epoch("2026-12-05 14:00:00.000000+0000").unwrap();
        let sample = r#"{"timestamp":"2026-12-05 14:00:04.250000+0000","messageType":"Info","subsystem":"com.apple.UIKit","eventMessage":"noisy layout"}
{"timestamp":"2026-12-05 14:00:06.500000+0000","messageType":"Error","subsystem":"com.app.network","eventMessage":"POST /checkout failed with HTTP 500"}
{"timestamp":"2026-12-05 14:00:08.000000+0000","messageType":"Default","processImagePath":"/App/ReelBriefDemo","eventMessage":"User saw retry banner"}
"#;

        let entries = parse_ios_ndjson(sample, start);
        assert_eq!(entries.len(), 3);
        assert!(entries[1].is_error);

        let slice = slice_logs_for_moment(&entries, 10.0, 25);
        assert_eq!(slice.len(), 2);
        assert_eq!(slice[0].tag, "com.app.network");
        assert!(slice[0].is_error);
        assert_eq!(slice[1].tag, "ReelBriefDemo");
    }

    #[test]
    fn prioritizes_errors_when_capped() {
        let entries = vec![
            DeviceLogEntry {
                timestamp_epoch: 103.0,
                relative_sec: 3.0,
                level: "ERROR".into(),
                tag: "API".into(),
                message: "HTTP 500 Internal Server Error".into(),
                is_error: true,
            },
            DeviceLogEntry {
                timestamp_epoch: 109.5,
                relative_sec: 9.5,
                level: "INFO".into(),
                tag: "UI".into(),
                message: "Button tapped".into(),
                is_error: false,
            },
            DeviceLogEntry {
                timestamp_epoch: 109.8,
                relative_sec: 9.8,
                level: "INFO".into(),
                tag: "UI".into(),
                message: "Spinner shown".into(),
                is_error: false,
            },
        ];

        let slice = slice_logs_for_moment(&entries, 10.0, 2);
        assert_eq!(slice.len(), 2);
        // Error at t=3.0 must survive the cap alongside the closest info line at t=9.8.
        assert!(slice[0].is_error);
        assert_eq!(slice[1].relative_sec, 9.8);
    }
}
