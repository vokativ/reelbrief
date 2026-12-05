use image::{imageops, GrayImage, Rgba, RgbaImage};
use serde::{Deserialize, Serialize};
use std::fmt;
use std::path::{Path, PathBuf};
use std::str::FromStr;
use thiserror::Error;

const DOWNSAMPLE_WIDTH: u32 = 320;
const DOWNSAMPLE_HEIGHT: u32 = 180;
const GRID_COLS: u32 = 8;
const GRID_ROWS: u32 = 6;
const TOP_MASK_RATIO: f32 = 0.06;
const BOTTOM_MASK_RATIO: f32 = 0.06;

#[derive(Debug, Error)]
pub enum DiffError {
    #[error("failed to load image {path}: {source}")]
    ImageLoad {
        path: PathBuf,
        #[source]
        source: image::ImageError,
    },
    #[error("failed to save stitched image {path}: {source}")]
    ImageSave {
        path: PathBuf,
        #[source]
        source: image::ImageError,
    },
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

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DiffThresholds {
    pub mean_threshold: f32,
    pub max_tile_threshold: f32,
    pub min_changed_tiles: usize,
}

impl Sensitivity {
    pub fn thresholds(self) -> DiffThresholds {
        match self {
            Self::Low => DiffThresholds {
                mean_threshold: 0.045,
                max_tile_threshold: 0.14,
                min_changed_tiles: 3,
            },
            Self::Medium => DiffThresholds {
                mean_threshold: 0.025,
                max_tile_threshold: 0.085,
                min_changed_tiles: 2,
            },
            Self::High => DiffThresholds {
                mean_threshold: 0.012,
                max_tile_threshold: 0.05,
                min_changed_tiles: 1,
            },
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct DiffMetrics {
    pub mean_diff: f32,
    pub max_tile_diff: f32,
    pub changed_tiles: usize,
    pub is_significant: bool,
}

/// Compare two image files using 8x6 tiled luma diffing with top/bottom OS bar masking.
pub fn compare_image_files(
    before_path: &Path,
    after_path: &Path,
    sensitivity: Sensitivity,
) -> Result<DiffMetrics, DiffError> {
    let before = image::open(before_path).map_err(|source| DiffError::ImageLoad {
        path: before_path.to_path_buf(),
        source,
    })?;
    let after = image::open(after_path).map_err(|source| DiffError::ImageLoad {
        path: after_path.to_path_buf(),
        source,
    })?;

    Ok(compare_luma_images(&before.to_luma8(), &after.to_luma8(), sensitivity))
}

/// Compare two grayscale images using 8x6 tiled luma diffing.
pub fn compare_luma_images(
    before: &GrayImage,
    after: &GrayImage,
    sensitivity: Sensitivity,
) -> DiffMetrics {
    let b_small = imageops::resize(
        before,
        DOWNSAMPLE_WIDTH,
        DOWNSAMPLE_HEIGHT,
        imageops::FilterType::Triangle,
    );
    let a_small = imageops::resize(
        after,
        DOWNSAMPLE_WIDTH,
        DOWNSAMPLE_HEIGHT,
        imageops::FilterType::Triangle,
    );

    let y_min = (DOWNSAMPLE_HEIGHT as f32 * TOP_MASK_RATIO).round() as u32;
    let y_max = (DOWNSAMPLE_HEIGHT as f32 * (1.0 - BOTTOM_MASK_RATIO)).round() as u32;
    let tile_w = DOWNSAMPLE_WIDTH / GRID_COLS;
    let tile_h = (y_max.saturating_sub(y_min)) / GRID_ROWS;

    let thresholds = sensitivity.thresholds();
    let mut total_diff = 0.0_f64;
    let mut total_pixels = 0_u64;
    let mut max_tile_diff = 0.0_f32;
    let mut changed_tiles = 0_usize;

    for row in 0..GRID_ROWS {
        let ty0 = y_min + row * tile_h;
        let ty1 = if row + 1 == GRID_ROWS {
            y_max
        } else {
            (ty0 + tile_h).min(y_max)
        };

        for col in 0..GRID_COLS {
            let tx0 = col * tile_w;
            let tx1 = if col + 1 == GRID_COLS {
                DOWNSAMPLE_WIDTH
            } else {
                (tx0 + tile_w).min(DOWNSAMPLE_WIDTH)
            };

            let mut tile_sum = 0.0_f64;
            let mut tile_count = 0_u64;

            for y in ty0..ty1 {
                for x in tx0..tx1 {
                    let bp = b_small.get_pixel(x, y)[0] as f64;
                    let ap = a_small.get_pixel(x, y)[0] as f64;
                    let diff = (ap - bp).abs() / 255.0;
                    tile_sum += diff;
                    tile_count += 1;
                }
            }

            if tile_count > 0 {
                let tile_mean = (tile_sum / tile_count as f64) as f32;
                if tile_mean > max_tile_diff {
                    max_tile_diff = tile_mean;
                }
                if tile_mean >= thresholds.max_tile_threshold {
                    changed_tiles += 1;
                }
                total_diff += tile_sum;
                total_pixels += tile_count;
            }
        }
    }

    let mean_diff = if total_pixels > 0 {
        (total_diff / total_pixels as f64) as f32
    } else {
        0.0
    };

    let is_significant = mean_diff >= thresholds.mean_threshold
        || (max_tile_diff >= thresholds.max_tile_threshold
            && changed_tiles >= thresholds.min_changed_tiles);

    DiffMetrics {
        mean_diff,
        max_tile_diff,
        changed_tiles,
        is_significant,
    }
}

/// Evaluate candidate "before" frames against the final "after" frame and return the clearest
/// significant change, if any.
pub fn select_best_before_candidate(
    candidates: &[(f64, PathBuf)],
    after_path: &Path,
    sensitivity: Sensitivity,
) -> Result<Option<(f64, PathBuf, DiffMetrics)>, DiffError> {
    let mut best: Option<(f64, PathBuf, DiffMetrics)> = None;

    for (ts, path) in candidates {
        let metrics = compare_image_files(path, after_path, sensitivity)?;
        if metrics.is_significant {
            let replace = match &best {
                None => true,
                Some((_, _, prev)) => {
                    metrics.max_tile_diff > prev.max_tile_diff
                        || (metrics.max_tile_diff == prev.max_tile_diff
                            && metrics.mean_diff > prev.mean_diff)
                }
            };
            if replace {
                best = Some((*ts, path.clone(), metrics));
            }
        }
    }

    Ok(best)
}

/// Stitch two PNG/JPEG frames side-by-side with a crisp BEFORE | AFTER header bar.
pub fn stitch_before_after(
    before_path: &Path,
    after_path: &Path,
    before_label: &str,
    after_label: &str,
    output_path: &Path,
) -> Result<(), DiffError> {
    let before = image::open(before_path)
        .map_err(|source| DiffError::ImageLoad {
            path: before_path.to_path_buf(),
            source,
        })?
        .to_rgba8();
    let after = image::open(after_path)
        .map_err(|source| DiffError::ImageLoad {
            path: after_path.to_path_buf(),
            source,
        })?
        .to_rgba8();

    let stitched = stitch_before_after_images(&before, &after, before_label, after_label);
    stitched
        .save(output_path)
        .map_err(|source| DiffError::ImageSave {
            path: output_path.to_path_buf(),
            source,
        })
}

/// Pure in-memory side-by-side BEFORE | AFTER image stitcher.
pub fn stitch_before_after_images(
    before: &RgbaImage,
    after: &RgbaImage,
    before_label: &str,
    after_label: &str,
) -> RgbaImage {
    let target_h = before.height().max(after.height()).max(1);
    let before_resized = resize_to_height(before, target_h);
    let after_resized = resize_to_height(after, target_h);

    let header_h: u32 = 42;
    let divider_w: u32 = 4;
    let total_w = before_resized.width() + divider_w + after_resized.width();
    let total_h = header_h + target_h;

    let bg = Rgba([24, 24, 27, 255]); // #18181B
    let divider_color = Rgba([63, 63, 70, 255]); // #3F3F46
    let before_accent = Rgba([245, 158, 11, 255]); // #F59E0B
    let after_accent = Rgba([16, 185, 129, 255]); // #10B981
    let text_color = Rgba([244, 244, 245, 255]); // #F4F4F5

    let mut canvas = RgbaImage::from_pixel(total_w, total_h, bg);

    // Top accent strips (3px) for quick visual scanning.
    fill_rect(&mut canvas, 0, 0, before_resized.width(), 3, before_accent);
    fill_rect(
        &mut canvas,
        before_resized.width() + divider_w,
        0,
        after_resized.width(),
        3,
        after_accent,
    );

    // Center divider across header and frames.
    fill_rect(
        &mut canvas,
        before_resized.width(),
        0,
        divider_w,
        total_h,
        divider_color,
    );

    // Header labels rendered with a crisp built-in 5x7 bitmap font (2x scale).
    draw_text(&mut canvas, 14, 15, before_label, 2, text_color);
    draw_text(
        &mut canvas,
        before_resized.width() + divider_w + 14,
        15,
        after_label,
        2,
        text_color,
    );

    // Blit frames below the header bar.
    imageops::overlay(&mut canvas, &before_resized, 0, header_h as i64);
    imageops::overlay(
        &mut canvas,
        &after_resized,
        (before_resized.width() + divider_w) as i64,
        header_h as i64,
    );

    canvas
}

fn resize_to_height(img: &RgbaImage, target_h: u32) -> RgbaImage {
    if img.height() == target_h || img.height() == 0 {
        return img.clone();
    }
    let scale = target_h as f64 / img.height() as f64;
    let target_w = ((img.width() as f64 * scale).round() as u32).max(1);
    imageops::resize(img, target_w, target_h, imageops::FilterType::CatmullRom)
}

fn fill_rect(img: &mut RgbaImage, x0: u32, y0: u32, w: u32, h: u32, color: Rgba<u8>) {
    let x1 = x0.saturating_add(w).min(img.width());
    let y1 = y0.saturating_add(h).min(img.height());
    for y in y0..y1 {
        for x in x0..x1 {
            img.put_pixel(x, y, color);
        }
    }
}

fn draw_text(img: &mut RgbaImage, mut x: u32, y: u32, text: &str, scale: u32, color: Rgba<u8>) {
    let step = 6 * scale;
    for ch in text.chars() {
        let glyph = bitmap_glyph(ch.to_ascii_uppercase());
        for (row_idx, row_bits) in glyph.iter().enumerate() {
            for col_idx in 0..5_u32 {
                if (row_bits >> (4 - col_idx)) & 1 == 1 {
                    let px = x + col_idx * scale;
                    let py = y + row_idx as u32 * scale;
                    fill_rect(img, px, py, scale, scale, color);
                }
            }
        }
        x = x.saturating_add(step);
    }
}

fn bitmap_glyph(ch: char) -> [u8; 7] {
    match ch {
        'A' => [0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        'B' => [0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E],
        'C' => [0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E],
        'D' => [0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E],
        'E' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F],
        'F' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10],
        'G' => [0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0E],
        'H' => [0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        'I' => [0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E],
        'L' => [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F],
        'M' => [0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11],
        'N' => [0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11],
        'O' => [0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'P' => [0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10],
        'R' => [0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11],
        'S' => [0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E],
        'T' => [0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        'U' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'V' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04],
        'W' => [0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11],
        '0' => [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
        '1' => [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
        '2' => [0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F],
        '3' => [0x1E, 0x01, 0x01, 0x0E, 0x01, 0x01, 0x1E],
        '4' => [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
        '5' => [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
        '6' => [0x0E, 0x10, 0x1E, 0x11, 0x11, 0x11, 0x0E],
        '7' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        '8' => [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
        '9' => [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x01, 0x0E],
        ':' => [0x00, 0x04, 0x04, 0x00, 0x04, 0x04, 0x00],
        '-' => [0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00],
        '|' => [0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        '.' | '·' => [0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00],
        _ => [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::Luma;

    #[test]
    fn identical_frames_have_zero_diff() {
        let a = GrayImage::from_pixel(320, 180, Luma([120]));
        let b = GrayImage::from_pixel(320, 180, Luma([120]));
        let metrics = compare_luma_images(&a, &b, Sensitivity::High);
        assert_eq!(metrics.mean_diff, 0.0);
        assert_eq!(metrics.max_tile_diff, 0.0);
        assert_eq!(metrics.changed_tiles, 0);
        assert!(!metrics.is_significant);
    }

    #[test]
    fn top_and_bottom_os_bars_are_masked() {
        let a = GrayImage::from_pixel(320, 180, Luma([40]));
        let mut b = a.clone();
        // Flip top 5% (menu bar) and bottom 5% (taskbar) to pure white.
        for y in 0..9 {
            for x in 0..320 {
                b.put_pixel(x, y, Luma([255]));
            }
        }
        for y in 171..180 {
            for x in 0..320 {
                b.put_pixel(x, y, Luma([255]));
            }
        }
        let metrics = compare_luma_images(&a, &b, Sensitivity::High);
        assert_eq!(metrics.mean_diff, 0.0);
        assert!(!metrics.is_significant);
    }

    #[test]
    fn localized_modal_triggers_medium_and_high_but_not_low() {
        let a = GrayImage::from_pixel(320, 180, Luma([30]));
        let mut b = a.clone();
        // Paint a 2-tile modal dialog in the center.
        for y in 60..88 {
            for x in 120..200 {
                b.put_pixel(x, y, Luma([220]));
            }
        }
        let high = compare_luma_images(&a, &b, Sensitivity::High);
        let med = compare_luma_images(&a, &b, Sensitivity::Medium);
        let low = compare_luma_images(&a, &b, Sensitivity::Low);

        assert!(high.is_significant);
        assert!(med.is_significant);
        assert!(!low.is_significant);
    }

    #[test]
    fn stitch_creates_side_by_side_with_header() {
        let before = RgbaImage::from_pixel(160, 90, Rgba([20, 30, 40, 255]));
        let after = RgbaImage::from_pixel(160, 90, Rgba([80, 90, 100, 255]));
        let stitched = stitch_before_after_images(&before, &after, "BEFORE 00:08", "AFTER 00:14");
        assert_eq!(stitched.width(), 160 + 4 + 160);
        assert_eq!(stitched.height(), 42 + 90);
        // Amber accent bar on left, emerald accent bar on right.
        assert_eq!(*stitched.get_pixel(5, 1), Rgba([245, 158, 11, 255]));
        assert_eq!(*stitched.get_pixel(170, 1), Rgba([16, 185, 129, 255]));
    }
}
