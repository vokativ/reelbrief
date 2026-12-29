//! Compares small thumbnails of the screen. Port of `Sources/FeedbackCore/ImageDiff.swift`.
//!
//! Thumbnails are 160x90 and carry two channels decoded from ffmpeg RGB output:
//! - luma (BT.601: `0.299 R + 0.587 G + 0.114 B`), and
//! - chroma (`|Cb| + |Cr|`, how colorful a pixel is), which counts double when diffing so a gray button
//!   turning blue is noticed even when its brightness barely changes.

use crate::models::NormalizedRect;
use serde::{Deserialize, Serialize};
use std::fmt;
use std::str::FromStr;
use thiserror::Error;

pub const THUMB_WIDTH: usize = 160;
pub const THUMB_HEIGHT: usize = 90;
const GRID_COLS: usize = 8;
const GRID_ROWS: usize = 6;
/// Per-pixel change (out of 255) that counts as "changed" (~7%).
const PER_PIXEL_DELTA_THRESHOLD: i32 = 18;

#[derive(Debug, Error)]
pub enum DiffError {
    #[error("invalid sensitivity preset '{0}' (expected low, medium, or high)")]
    InvalidSensitivity(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Sensitivity {
    Low,
    #[default]
    Medium,
    High,
}

impl fmt::Display for Sensitivity {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Low => write!(f, "low"),
            Self::Medium => write!(f, "medium"),
            Self::High => write!(f, "high"),
        }
    }
}

impl FromStr for Sensitivity {
    type Err = DiffError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s.trim().to_ascii_lowercase().as_str() {
            "low" => Ok(Self::Low),
            "medium" | "med" => Ok(Self::Medium),
            "high" => Ok(Self::High),
            other => Err(DiffError::InvalidSensitivity(other.to_string())),
        }
    }
}

impl Sensitivity {
    /// Mean difference across the whole frame (0...1) that always counts as a visual change.
    pub fn mean_diff_threshold(self) -> f64 {
        match self {
            Self::Low => 0.040,
            Self::Medium => 0.020,
            Self::High => 0.008,
        }
    }

    /// Max single-tile difference (8x6 grid, 0...1) for a localized change (modal, toast, dropdown).
    pub fn max_tile_diff_threshold(self) -> f64 {
        match self {
            Self::Low => 0.140,
            Self::Medium => 0.080,
            Self::High => 0.045,
        }
    }

    /// Fraction of changed pixels inside the most-changed tile, so cursor jitter does not trip it.
    pub fn min_changed_tile_fraction(self) -> f64 {
        match self {
            Self::Low => 0.18,
            Self::Medium => 0.12,
            Self::High => 0.06,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiffScore {
    pub mean_diff: f64,
    pub max_tile_diff: f64,
    pub max_tile_changed_fraction: f64,
}

/// A small thumbnail of the screen at one moment (brightness + colorfulness).
#[derive(Debug, Clone, PartialEq)]
pub struct LumaFrame {
    pub time_sec: f64,
    pub width: usize,
    pub height: usize,
    /// Brightness, 0...255.
    pub pixels: Vec<u8>,
    /// How colorful each pixel is (0 = gray). Optional: luma-only frames still work.
    pub chroma: Option<Vec<u8>>,
}

impl LumaFrame {
    pub fn new(time_sec: f64, width: usize, height: usize, pixels: Vec<u8>) -> Self {
        Self {
            time_sec,
            width,
            height,
            pixels,
            chroma: None,
        }
    }

    /// Builds a thumbnail from packed RGB24 bytes (`width * height * 3`).
    pub fn from_rgb24(time_sec: f64, width: usize, height: usize, rgb: &[u8]) -> Self {
        let count = width * height;
        let mut luma = vec![0u8; count];
        let mut chroma = vec![0u8; count];
        for i in 0..count.min(rgb.len() / 3) {
            let r = rgb[i * 3] as f64;
            let g = rgb[i * 3 + 1] as f64;
            let b = rgb[i * 3 + 2] as f64;
            let y = 0.299 * r + 0.587 * g + 0.114 * b;
            let cb = -0.168_736 * r - 0.331_264 * g + 0.5 * b;
            let cr = 0.5 * r - 0.418_688 * g - 0.081_312 * b;
            luma[i] = y.round().clamp(0.0, 255.0) as u8;
            chroma[i] = (cb.abs() + cr.abs()).round().clamp(0.0, 255.0) as u8;
        }
        Self {
            time_sec,
            width,
            height,
            pixels: luma,
            chroma: Some(chroma),
        }
    }

    pub fn with_time(&self, time_sec: f64) -> Self {
        let mut f = self.clone();
        f.time_sec = time_sec;
        f
    }
}

/// Per-pixel change: the larger of the brightness change and (2x) the color change.
#[inline]
fn pixel_delta(la: &[u8], lb: &[u8], chroma: Option<(&[u8], &[u8])>, index: usize) -> i32 {
    let dl = (la[index] as i32 - lb[index] as i32).abs();
    if let Some((ca, cb)) = chroma {
        let dc = (2 * (ca[index] as i32 - cb[index] as i32).abs()).min(255);
        dl.max(dc)
    } else {
        dl
    }
}

pub fn compute_diff(a: &LumaFrame, b: &LumaFrame) -> DiffScore {
    assert!(
        a.width == b.width && a.height == b.height,
        "thumbnail sizes differ"
    );
    let (width, height) = (a.width, a.height);
    let count = width * height;
    if count == 0 {
        return DiffScore::default();
    }
    let chroma = match (&a.chroma, &b.chroma) {
        (Some(ca), Some(cb)) if ca.len() == count && cb.len() == count => {
            Some((ca.as_slice(), cb.as_slice()))
        }
        _ => None,
    };
    let la = a.pixels.as_slice();
    let lb = b.pixels.as_slice();

    let mut total: i64 = 0;
    for i in 0..count {
        total += pixel_delta(la, lb, chroma, i) as i64;
    }
    let mean_diff = total as f64 / (count as f64 * 255.0);

    let tile_w = (width / GRID_COLS).max(1);
    let tile_h = (height / GRID_ROWS).max(1);
    let tile_pixels = (tile_w * tile_h) as f64;
    let mut best_tile = 0.0;
    let mut best_fraction = 0.0;
    for row in 0..GRID_ROWS {
        let y_start = row * tile_h;
        let y_end = height.min(y_start + tile_h);
        for col in 0..GRID_COLS {
            let x_start = col * tile_w;
            let x_end = width.min(x_start + tile_w);
            let mut sum = 0i64;
            let mut changed = 0usize;
            for y in y_start..y_end {
                let row_offset = y * width;
                for x in x_start..x_end {
                    let v = pixel_delta(la, lb, chroma, row_offset + x);
                    sum += v as i64;
                    if v > PER_PIXEL_DELTA_THRESHOLD {
                        changed += 1;
                    }
                }
            }
            let tile_mean = sum as f64 / (tile_pixels * 255.0);
            if tile_mean > best_tile {
                best_tile = tile_mean;
                best_fraction = changed as f64 / tile_pixels;
            }
        }
    }
    DiffScore {
        mean_diff,
        max_tile_diff: best_tile,
        max_tile_changed_fraction: best_fraction,
    }
}

pub fn is_visual_change(score: &DiffScore, sensitivity: Sensitivity) -> bool {
    if score.mean_diff >= sensitivity.mean_diff_threshold() {
        return true;
    }
    score.max_tile_diff >= sensitivity.max_tile_diff_threshold()
        && score.max_tile_changed_fraction >= sensitivity.min_changed_tile_fraction()
}

/// The bounding box of the area that changed between two frames. Uses a 16x9 grid so a moving cursor
/// or a single changed pixel does not count, then tightens the box to the changed pixels inside those
/// tiles. `None` when nothing meaningful changed.
pub fn changed_region(a: &LumaFrame, b: &LumaFrame) -> Option<NormalizedRect> {
    changed_region_with(a, b, 16, 9, 0.06)
}

pub fn changed_region_with(
    a: &LumaFrame,
    b: &LumaFrame,
    cols: usize,
    rows: usize,
    min_changed_fraction: f64,
) -> Option<NormalizedRect> {
    let (width, height) = (a.width, a.height);
    let count = width * height;
    let chroma = match (&a.chroma, &b.chroma) {
        (Some(ca), Some(cb)) if ca.len() == count && cb.len() == count => {
            Some((ca.as_slice(), cb.as_slice()))
        }
        _ => None,
    };
    let la = a.pixels.as_slice();
    let lb = b.pixels.as_slice();
    let tile_w = (width / cols).max(1);
    let tile_h = (height / rows).max(1);
    let (mut min_x, mut min_y, mut max_x, mut max_y) = (usize::MAX, usize::MAX, None, None);

    for row in 0..rows {
        let ys = row * tile_h..if row == rows - 1 {
            height
        } else {
            height.min((row + 1) * tile_h)
        };
        for col in 0..cols {
            let xs = col * tile_w..if col == cols - 1 {
                width
            } else {
                width.min((col + 1) * tile_w)
            };
            let mut changed = 0usize;
            let (mut t_min_x, mut t_min_y, mut t_max_x, mut t_max_y) =
                (usize::MAX, usize::MAX, 0, 0);
            for y in ys.clone() {
                let row_offset = y * width;
                for x in xs.clone() {
                    if pixel_delta(la, lb, chroma, row_offset + x) > PER_PIXEL_DELTA_THRESHOLD {
                        changed += 1;
                        t_min_x = t_min_x.min(x);
                        t_max_x = t_max_x.max(x);
                        t_min_y = t_min_y.min(y);
                        t_max_y = t_max_y.max(y);
                    }
                }
            }
            let total = ys.len() * xs.len();
            if total > 0 && changed > 0 && changed as f64 / total as f64 >= min_changed_fraction {
                min_x = min_x.min(t_min_x);
                min_y = min_y.min(t_min_y);
                max_x = Some(max_x.map_or(t_max_x, |m: usize| m.max(t_max_x)));
                max_y = Some(max_y.map_or(t_max_y, |m: usize| m.max(t_max_y)));
            }
        }
    }
    let (max_x, max_y) = (max_x?, max_y?);
    // One thumbnail pixel of slack on each side
    let x0 = min_x.saturating_sub(1);
    let y0 = min_y.saturating_sub(1);
    let x1 = width.min(max_x + 2);
    let y1 = height.min(max_y + 2);
    Some(NormalizedRect::new(
        x0 as f64 / width as f64,
        y0 as f64 / height as f64,
        (x1 - x0) as f64 / width as f64,
        (y1 - y0) as f64 / height as f64,
    ))
}

/// The part of the frame that ever shows something (not pure black), across all frames.
/// When recording a single app, everything outside its windows is black: this finds the app's area.
pub fn content_bounds(frames: &[LumaFrame], black_threshold: u8) -> NormalizedRect {
    let Some(first) = frames.first() else {
        return NormalizedRect::FULL;
    };
    let (width, height) = (first.width, first.height);
    let (mut min_x, mut min_y, mut max_x, mut max_y) =
        (width, height, None::<usize>, None::<usize>);

    // Sample every few frames: plenty to find window bounds
    let step = (frames.len() / 60).max(1);
    for frame in frames.iter().step_by(step) {
        for y in 0..height {
            let row = y * width;
            for x in 0..width {
                if frame.pixels[row + x] > black_threshold {
                    min_x = min_x.min(x);
                    min_y = min_y.min(y);
                    max_x = Some(max_x.map_or(x, |m| m.max(x)));
                    max_y = Some(max_y.map_or(y, |m| m.max(y)));
                }
            }
        }
    }
    let (Some(max_x), Some(max_y)) = (max_x, max_y) else {
        return NormalizedRect::FULL;
    };

    // Pad by one thumbnail pixel on each side, then clamp
    let x0 = min_x.saturating_sub(1);
    let y0 = min_y.saturating_sub(1);
    let x1 = width.min(max_x + 2);
    let y1 = height.min(max_y + 2);
    let rect = NormalizedRect::new(
        x0 as f64 / width as f64,
        y0 as f64 / height as f64,
        (x1 - x0) as f64 / width as f64,
        (y1 - y0) as f64 / height as f64,
    );
    // Nearly the whole screen: just use the whole screen
    if rect.area() > 0.92 {
        NormalizedRect::FULL
    } else {
        rect
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn solid(time: f64, value: u8) -> LumaFrame {
        LumaFrame::new(
            time,
            THUMB_WIDTH,
            THUMB_HEIGHT,
            vec![value; THUMB_WIDTH * THUMB_HEIGHT],
        )
    }

    pub(crate) fn with_box(
        base: &LumaFrame,
        time: f64,
        x0: usize,
        y0: usize,
        x1: usize,
        y1: usize,
        value: u8,
    ) -> LumaFrame {
        let mut f = base.with_time(time);
        for y in y0..y1 {
            for x in x0..x1 {
                f.pixels[y * f.width + x] = value;
            }
        }
        f
    }

    #[test]
    fn identical_frames_have_zero_diff() {
        let a = solid(0.0, 120);
        let score = compute_diff(&a, &a.with_time(1.0));
        assert_eq!(score, DiffScore::default());
        assert!(!is_visual_change(&score, Sensitivity::High));
        assert!(changed_region(&a, &a).is_none());
    }

    #[test]
    fn localized_modal_triggers_medium_and_high_but_not_low() {
        let a = solid(0.0, 30);
        // A small dialog: 30x12 thumbnail pixels
        let b = with_box(&a, 1.0, 60, 40, 90, 52, 90);
        let s = compute_diff(&a, &b);
        assert!(is_visual_change(&s, Sensitivity::High));
        assert!(is_visual_change(&s, Sensitivity::Medium));
        assert!(!is_visual_change(&s, Sensitivity::Low));
    }

    #[test]
    fn single_pixel_noise_is_ignored() {
        let a = solid(0.0, 200);
        let b = with_box(&a, 1.0, 10, 10, 11, 11, 0);
        assert!(!is_visual_change(&compute_diff(&a, &b), Sensitivity::High));
        assert!(changed_region(&a, &b).is_none());
    }

    #[test]
    fn color_only_change_is_detected_via_chroma() {
        let gray = vec![128u8; THUMB_WIDTH * THUMB_HEIGHT * 3];
        let mut blue = gray.clone();
        // Same luma-ish area turned blue-gray in a block
        for y in 30..60 {
            for x in 40..100 {
                let i = (y * THUMB_WIDTH + x) * 3;
                blue[i] = 100;
                blue[i + 1] = 130;
                blue[i + 2] = 190;
            }
        }
        let a = LumaFrame::from_rgb24(0.0, THUMB_WIDTH, THUMB_HEIGHT, &gray);
        let b = LumaFrame::from_rgb24(1.0, THUMB_WIDTH, THUMB_HEIGHT, &blue);
        let luma_only = compute_diff(
            &LumaFrame::new(0.0, THUMB_WIDTH, THUMB_HEIGHT, a.pixels.clone()),
            &LumaFrame::new(1.0, THUMB_WIDTH, THUMB_HEIGHT, b.pixels.clone()),
        );
        assert!(!is_visual_change(&luma_only, Sensitivity::Medium));
        assert!(is_visual_change(&compute_diff(&a, &b), Sensitivity::Medium));
    }

    #[test]
    fn changed_region_is_tight_box() {
        let a = solid(0.0, 20);
        let b = with_box(&a, 1.0, 100, 20, 130, 40, 240);
        let r = changed_region(&a, &b).unwrap();
        assert!((r.x - 99.0 / 160.0).abs() < 1e-9);
        assert!((r.y - 19.0 / 90.0).abs() < 1e-9);
        assert!((r.width - 32.0 / 160.0).abs() < 1e-9);
        assert!((r.height - 22.0 / 90.0).abs() < 1e-9);
    }

    #[test]
    fn content_bounds_finds_app_window_on_black() {
        let black = solid(0.0, 0);
        let app = with_box(&black, 0.0, 40, 10, 120, 70, 200);
        let r = content_bounds(&[app], 6);
        assert!((r.x - 39.0 / 160.0).abs() < 1e-9);
        assert!((r.width - 82.0 / 160.0).abs() < 1e-9);
        assert_eq!(content_bounds(&[solid(0.0, 200)], 6), NormalizedRect::FULL);
        assert_eq!(content_bounds(&[black], 6), NormalizedRect::FULL);
    }
}
