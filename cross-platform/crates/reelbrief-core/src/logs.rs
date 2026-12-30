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
        // Fast path: skip known noisy OS daemon lines early when they are not errors or crashes.
        if !matches!(level.as_str(), "ERROR" | "FATAL")
            && !is_error
            && is_exact_noisy_tag(&tag)
        {
            continue;
        }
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

/// Slice logs within `[moment_sec - 8s, moment_sec + 2s]`.
///
/// Pipeline: drop OS noise (unless it is a crash/FATAL/ANR/HTTP 4xx-5xx), collapse identical
/// entries (same level + tag + message) into one line marked `(repeated Nx)`, rank by severity
/// then closeness to `moment_sec` when over `max_lines`, and return sorted chronologically.
pub fn slice_logs_for_moment(
    entries: &[DeviceLogEntry],
    moment_sec: f64,
    max_lines: usize,
) -> Vec<DeviceLogEntry> {
    let start_sec = moment_sec - LOG_WINDOW_BEFORE_SEC;
    let end_sec = moment_sec + LOG_WINDOW_AFTER_SEC;

    let mut in_window: Vec<&DeviceLogEntry> = entries
        .iter()
        .filter(|e| e.relative_sec >= start_sec && e.relative_sec <= end_sec)
        .filter(|e| !is_noisy_entry(e))
        .collect();
    in_window.sort_by(|a, b| a.relative_sec.total_cmp(&b.relative_sec));

    let mut candidates = collapse_duplicates(&in_window);

    if candidates.len() > max_lines {
        candidates.sort_by(|a, b| {
            severity_rank(a).cmp(&severity_rank(b)).then_with(|| {
                let da = (a.relative_sec - moment_sec).abs();
                let db = (b.relative_sec - moment_sec).abs();
                da.total_cmp(&db)
            })
        });
        candidates.truncate(max_lines);
        candidates.sort_by(|a, b| a.relative_sec.total_cmp(&b.relative_sec));
    }

    candidates
}

/// Merge entries with identical level + tag + message (timestamps ignored) into the first
/// occurrence, appending `(repeated Nx)` to its message. Input must be chronological.
fn collapse_duplicates(entries: &[&DeviceLogEntry]) -> Vec<DeviceLogEntry> {
    let mut index: std::collections::HashMap<(&str, &str, &str), usize> =
        std::collections::HashMap::new();
    let mut out: Vec<(DeviceLogEntry, usize)> = Vec::new();

    for entry in entries {
        let key = (entry.level.as_str(), entry.tag.as_str(), entry.message.trim());
        match index.get(&key) {
            Some(&i) => {
                out[i].1 += 1;
                out[i].0.is_error |= entry.is_error;
            }
            None => {
                index.insert(key, out.len());
                out.push(((*entry).clone(), 1));
            }
        }
    }

    out.into_iter()
        .map(|(mut entry, count)| {
            if count > 1 {
                entry.message = format!("{} (repeated {count}x)", entry.message.trim());
            }
            entry
        })
        .collect()
}

/// Lower is more important: crashes first, then errors, warnings, everything else.
fn severity_rank(entry: &DeviceLogEntry) -> u8 {
    if is_critical_entry(entry) {
        0
    } else if entry.level == "ERROR" {
        1
    } else if entry.is_error {
        2
    } else if entry.level == "WARN" {
        3
    } else {
        4
    }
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

/// True if `keyword` appears in `text` bounded by non-word characters (ASCII alphanumeric or `_`).
fn contains_word(text: &str, keyword: &str) -> bool {
    let bytes = text.as_bytes();
    let is_word = |b: u8| b.is_ascii_alphanumeric() || b == b'_';
    text.match_indices(keyword).any(|(start, _)| {
        let end = start + keyword.len();
        let left_ok = start == 0 || !is_word(bytes[start - 1]);
        let right_ok = end == bytes.len() || !is_word(bytes[end]);
        left_ok && right_ok
    })
}

/// True if `exception` appears (including CamelCase `*Exception`) and is NOT immediately followed
/// by `:` / `=` / `(` + optional spaces + `none`.
fn has_non_benign_exception(lower: &str) -> bool {
    let bytes = lower.as_bytes();
    let is_word = |b: u8| b.is_ascii_alphanumeric() || b == b'_';
    lower.match_indices("exception").any(|(start, _)| {
        let end = start + "exception".len();
        let right_ok = end == bytes.len() || !is_word(bytes[end]);
        if !right_ok {
            return false;
        }
        let after = lower[end..].trim_start();
        if let Some(rest) = after.strip_prefix([':', '=', '(']) {
            let val = rest.trim_start();
            if let Some(tail) = val.strip_prefix("none") {
                if tail.is_empty() || !is_word(tail.as_bytes()[0]) {
                    return false;
                }
            }
        }
        true
    })
}

/// True if `error:` appears as a standalone label (not part of a word/namespace) and is NOT followed by `(null)`, `none`, or `0`.
fn has_non_benign_error_label(lower: &str) -> bool {
    let bytes = lower.as_bytes();
    let is_prev_word = |b: u8| b.is_ascii_alphanumeric() || b == b'_' || b == b':';
    let is_word = |b: u8| b.is_ascii_alphanumeric() || b == b'_';
    lower.match_indices("error").any(|(start, _)| {
        let left_ok = start == 0 || !is_prev_word(bytes[start - 1]);
        if !left_ok {
            return false;
        }
        let after = lower[start + "error".len()..].trim_start();
        let Some(rest) = after.strip_prefix(':') else {
            return false;
        };
        let val = rest.trim_start();
        if val.starts_with("(null)") {
            return false;
        }
        for benign in ["none", "0"] {
            if let Some(tail) = val.strip_prefix(benign) {
                if tail.is_empty() || !is_word(tail.as_bytes()[0]) {
                    return false;
                }
            }
        }
        true
    })
}

/// Keywords that mean something is really broken, at any log level.
fn has_strong_error_text(lower: &str) -> bool {
    const STRONG_KEYWORDS: &[&str] = &[
        "fatal",
        "crash",
        "crashed",
        "anr",
        "sigsegv",
        "sigabrt",
        "segmentation fault",
        "outofmemory",
        "uncaught",
        "unhandled",
    ];

    // "Crashlytics" is an SDK name, not a crash.
    STRONG_KEYWORDS.iter().any(|kw| contains_word(lower, kw)) || has_http_error_status(lower)
}

/// True for HTTP 4xx/5xx status codes like `HTTP 500`, `status=404`, `HTTP/1.1 503`, ` 500 `.
fn has_http_error_status(lower: &str) -> bool {
    const MARKERS: &[&str] = &[
        "http/1.1 ",
        "http/2 ",
        "http ",
        "status code ",
        "status=",
        "status: ",
        "status ",
    ];

    fn starts_with_error_code(s: &str) -> bool {
        let s = s.trim_start_matches([' ', ':', '=']);
        let digits: Vec<char> = s.chars().take(4).collect();
        digits.len() >= 3
            && matches!(digits[0], '4' | '5')
            && digits[1].is_ascii_digit()
            && digits[2].is_ascii_digit()
            && !digits.get(3).is_some_and(|c| c.is_ascii_digit())
    }

    if lower.contains(" 500 ") || lower.contains(" 404 ") {
        return true;
    }
    MARKERS.iter().any(|marker| {
        lower
            .match_indices(marker)
            .any(|(i, _)| starts_with_error_code(&lower[i + marker.len()..]))
    })
}

/// Keywords that only matter when the line is at least a warning: an INFO/DEBUG line that merely
/// mentions an exception or timeout (e.g. a handled `SettingNotFoundException`) is not an error.
/// Benign `exception=none` / `error: (null)` / `error: 0` are ignored even on warnings.
fn has_weak_error_text(lower: &str) -> bool {
    has_non_benign_exception(lower)
        || has_non_benign_error_label(lower)
        || lower.contains("timed out")
        || lower.contains("timeout")
}

fn is_error_entry(level: &str, tag: &str, message: &str) -> bool {
    if matches!(level, "ERROR" | "FATAL") {
        return true;
    }

    let combined = format!("{tag} {message}").to_ascii_lowercase();
    if has_strong_error_text(&combined) {
        return true;
    }
    level == "WARN" && has_weak_error_text(&combined)
}

/// Crash-class entries that must survive noise filtering and win the line cap.
fn is_critical_entry(entry: &DeviceLogEntry) -> bool {
    entry.level == "FATAL"
        || has_strong_error_text(&format!("{} {}", entry.tag, entry.message).to_ascii_lowercase())
}

/// Parse `N` from a Choreographer "Skipped N frames!" message.
fn skipped_frames(message_lower: &str) -> Option<u32> {
    let rest = message_lower.split("skipped ").nth(1)?;
    let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
    digits.parse().ok()
}

/// Frame-skip counts at or above this are a real jank problem, not spam.
const SEVERE_SKIPPED_FRAMES: u32 = 30;

/// Exact case-insensitive OS/framework daemon tags (Android/Pixel & iOS) so short names like
/// `surface` never drop real app tags like `MySurfaceController`.
const EXACT_NOISY_TAGS: &[&str] = &[
    "surface",
    "adbd",
    "kernel",
    "iokit",
    "hwc-display",
    "batterydefender",
    "ecosession",
    "ecoservice",
    "ecoservicestatsprovider",
    "exynosc2h264enccomponent",
    "modechangeobserver",
    "featureflagsimplexport",
    "imelatencylogger",
    "iwlannetworkstatustracker",
    "nullbinder",
    "pixel-thermal",
    "wifihal",
    "bthal.activity",
    "mlconnectedscorer",
    "fingerprintperf",
    "displaycontroller",
    "mdnsreplysender",
    "activitymanager",
    "audioflinger",
    "inetdiagmessage",
    "temperaturestatesource",
    "impulsestatesource",
    "gralloc4",
    "bufferqueueproducer",
    "openglrenderer",
    "mediasafetynet",
    "wifipolicy",
    "biomefoundation",
    "biomestorage",
    "locationd",
    "thermalmonitord",
    "bluetoothd",
    "backboardd",
    "duetactivityscheduler",
    "apppredictioninternal",
    "remotetextinput",
    "quartzcore",
    "widgetrenderer_default",
];

fn is_exact_noisy_tag(tag: &str) -> bool {
    let lower = tag.to_ascii_lowercase();
    EXACT_NOISY_TAGS.contains(&lower.as_str())
}

fn is_noisy_entry(entry: &DeviceLogEntry) -> bool {
    // Lower-case substrings of OS/framework tags that flood logs.
    const NOISY_TAGS: &[&str] = &[
        "chatty",
        "surfaceflinger",
        "bufferqueue",
        "choreographer",
        "audiotrack",
        "audioflinger",
        "gralloc",
        "hwcomposer",
        "opengl",
        "libegl",
        "viewrootimpl",
        "inputtransport",
        "inputmethodmanager",
        "insetscontroller",
        "boringssl",
        "springboard",
        "com.apple.runningboard",
        "com.apple.frontboard",
        "com.apple.backboard",
        "com.apple.skylight",
        "com.apple.coreanalytics",
        "com.apple.assertiond",
        "com.apple.uikit",
    ];
    // Lower-case message fragments that are noise whatever the tag.
    const NOISY_MESSAGES: &[&str] = &[
        "gralloc",
        "vsync",
        "skipped 0 frames",
        "reading a null string not supported here",
    ];

    if is_critical_entry(entry) {
        return false;
    }

    let tag = entry.tag.to_ascii_lowercase();
    let msg = entry.message.to_ascii_lowercase();

    if tag.contains("choreographer") {
        if let Some(n) = skipped_frames(&msg) {
            return n < SEVERE_SKIPPED_FRAMES;
        }
    }

    EXACT_NOISY_TAGS.contains(&tag.as_str())
        || NOISY_TAGS.iter().any(|noisy| tag.contains(noisy))
        || NOISY_MESSAGES.iter().any(|noisy| msg.contains(noisy))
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

    fn entry(rel: f64, level: &str, tag: &str, message: &str) -> DeviceLogEntry {
        DeviceLogEntry {
            timestamp_epoch: 1_700_000_000.0 + rel,
            relative_sec: rel,
            level: level.into(),
            tag: tag.into(),
            message: message.into(),
            is_error: is_error_entry(level, tag, message),
        }
    }

    #[test]
    fn real_android_noise_is_dropped_and_duplicates_collapse() {
        let mut sample = String::new();
        for i in 0..20 {
            sample.push_str(&format!(
                "1700000008.{i:03}000  1000  1001 E GRALLOC: [GrallocExtra-ERROR]: gralloc_extra_query:92 gralloc_extra_query with NULL handle: 0x0\n"
            ));
        }
        for i in 0..3 {
            sample.push_str(&format!(
                "1700000008.{i:03}500  1000  1001 E Parcel: Reading a NULL string not supported here.\n"
            ));
        }
        for i in 0..2 {
            sample.push_str(&format!(
                "1700000009.{i:03}000  1000  1002 I Finsky: SettingNotFoundException: finsky.flag_x\n"
            ));
        }
        sample.push_str("1700000009.500000  1000  1003 W OkHttp: Retrying request\n");
        sample.push_str("1700000009.600000  1000  1003 E OkHttp: HTTP 503 Service Unavailable\n");
        sample.push_str("1700000009.700000  1000  1003 E OkHttp: HTTP 503 Service Unavailable\n");

        let entries = parse_android_logcat(&sample, 1_700_000_000.0);
        let slice = slice_logs_for_moment(&entries, 10.0, 25);

        // No gralloc / Parcel spam survives.
        assert!(slice.iter().all(|e| !e.message.to_lowercase().contains("gralloc")));
        assert!(slice.iter().all(|e| e.tag != "Parcel"));

        // Finsky INFO lines collapse to one line and are not flagged as errors.
        let finsky: Vec<_> = slice.iter().filter(|e| e.tag == "Finsky").collect();
        assert_eq!(finsky.len(), 1);
        assert!(!finsky[0].is_error);
        assert!(finsky[0].message.ends_with("(repeated 2x)"));

        // HTTP errors are kept, collapsed, and flagged.
        let http: Vec<_> = slice.iter().filter(|e| e.tag == "OkHttp" && e.is_error).collect();
        assert_eq!(http.len(), 1);
        assert_eq!(http[0].message, "HTTP 503 Service Unavailable (repeated 2x)");

        assert_eq!(slice.len(), 3);
    }

    #[test]
    fn info_exception_is_not_an_error_but_warn_exception_and_crashes_are() {
        assert!(!is_error_entry("INFO", "Finsky", "SettingNotFoundException: x"));
        assert!(is_error_entry("WARN", "Finsky", "SettingNotFoundException: x"));
        assert!(is_error_entry("INFO", "ActivityManager", "ANR in com.example.app"));
        assert!(is_error_entry("INFO", "App", "request failed: HTTP 404"));
        assert!(is_error_entry("INFO", "App", "status=500"));
        assert!(!is_error_entry("INFO", "App", "sent 5000 bytes, status=2000"));
        assert!(!is_error_entry("INFO", "Crashlytics", "initialized"));
        assert!(is_error_entry("ERROR", "Anything", "plain"));
    }

    #[test]
    fn noise_tags_never_hide_crashes() {
        let entries = vec![
            entry(9.0, "ERROR", "SurfaceFlinger", "buffer queue overflow"),
            entry(9.1, "FATAL", "AudioTrack", "died"),
            entry(9.2, "ERROR", "libEGL", "app crashed in driver"),
            entry(9.3, "WARN", "Choreographer", "Skipped 12 frames! The application may be doing too much work on its main thread."),
            entry(9.4, "WARN", "Choreographer", "Skipped 120 frames! The application may be doing too much work on its main thread."),
        ];
        let slice = slice_logs_for_moment(&entries, 10.0, 25);
        assert_eq!(slice.len(), 3);
        assert_eq!(slice[0].tag, "AudioTrack");
        assert_eq!(slice[1].tag, "libEGL");
        assert!(slice[2].message.starts_with("Skipped 120 frames"));
    }

    #[test]
    fn duplicates_collapse_before_the_line_cap() {
        let mut entries = Vec::new();
        for i in 0..30 {
            entries.push(entry(5.0 + i as f64 * 0.01, "INFO", "UI", "Spinner shown"));
        }
        entries.push(entry(9.0, "INFO", "UI", "Button tapped"));
        let slice = slice_logs_for_moment(&entries, 10.0, 2);
        assert_eq!(slice.len(), 2);
        assert_eq!(slice[0].message, "Spinner shown (repeated 30x)");
        assert_eq!(slice[1].message, "Button tapped");
    }

    #[test]
    fn pixel_noisy_tags_filtered_while_app_tags_and_crashes_kept() {
        let sample = "\
1700000009.000000  100  100 I adbd    : adbd service requested 'sync:'
1700000009.100000  100  100 I pixel-thermal: temp=35
1700000009.200000  100  100 I BatteryDefender: status ok
1700000009.300000  100  100 D hwc-display: refresh 60
1700000009.400000  100  100 I ActivityManager: Start proc com.example
1700000009.500000  100  100 D WifiHAL : scan done
1700000009.600000  100  100 I Surface : buffer stats
1700000009.700000  100  100 I MySurfaceController: rendered checkout
1700000009.800000  100  100 F ActivityManager: FATAL crash in daemon
";
        let entries = parse_android_logcat(sample, 1_700_000_000.0);
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].tag, "MySurfaceController");
        assert_eq!(entries[1].tag, "ActivityManager");
        assert_eq!(entries[1].level, "FATAL");
        let slice = slice_logs_for_moment(&entries, 10.0, 25);
        assert_eq!(slice.len(), 2);
    }

    #[test]
    fn benign_exception_and_error_labels_are_not_flagged() {
        assert!(!is_error_entry("INFO", "App", "exception=none"));
        assert!(!is_error_entry("WARN", "App", "exception: none"));
        assert!(!is_error_entry("WARN", "App", "exception(none)"));
        assert!(!is_error_entry("WARN", "App", "error: (null)"));
        assert!(!is_error_entry("WARN", "App", "error: none"));
        assert!(!is_error_entry("WARN", "App", "error: 0"));
        assert!(!is_error_entry("INFO", "App", "canread flag set"));
        assert!(is_error_entry("WARN", "App", "NullPointerException in adapter"));
        assert!(is_error_entry("WARN", "App", "error: connection refused"));
        assert!(is_error_entry("INFO", "App", "HTTP 500 Internal Server Error"));
        assert!(is_error_entry("ERROR", "App", "plain error"));
    }

    #[test]
    fn parses_ten_thousand_logcat_lines_cleanly() {
        let mut buf = String::with_capacity(10_000 * 64);
        for i in 0..9990 {
            buf.push_str(&format!(
                "1700000009.{i:06}  123  456 I adbd    : heartbeat {i}\n"
            ));
        }
        for i in 0..10 {
            buf.push_str(&format!(
                "1700000009.999{i:03}  123  456 I AppTag  : event {i}\n"
            ));
        }
        let entries = parse_android_logcat(&buf, 1_700_000_000.0);
        assert_eq!(entries.len(), 10);
        assert!(entries.iter().all(|e| e.tag == "AppTag"));
    }
}
