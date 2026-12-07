//! Turns planned shots into readable images for people and AI assistants.
//! Port of `Sources/FeedbackCore/ShotRenderer.swift`:
//! - zooms into the area that changed when it is small (plus a whole-screen "context" image with it outlined),
//! - keeps BEFORE and AFTER as separate images (each stays sharp, instead of two half-size halves),
//! - draws a red ring where the reviewer clicked,
//! - downsizes full screens to at most 1920 px so text stays readable after AI image resizing.
//!
//! Label text is drawn with a small built-in 5x7 bitmap font (uppercase only, no font file needed),
//! where the macOS app uses Menlo Bold via CoreText.

use crate::models::{
    format_timestamp, FeedbackShot, NormalizedRect, SessionEvent, ShotKind, ShotReason,
};
use crate::planner::PlannedShot;
use image::{imageops, DynamicImage, Rgba, RgbaImage};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use thiserror::Error;

pub const MAX_FULL_LONG_EDGE: u32 = 1920;
pub const MAX_CROP_LONG_EDGE: u32 = 1600;
/// Changes smaller than this share of the visible area get a zoomed crop.
pub const ZOOM_AREA_THRESHOLD: f64 = 0.35;

const RED: Rgba<u8> = Rgba([237, 41, 51, 255]);
const HEADER_BACKGROUND: Rgba<u8> = Rgba([24, 26, 32, 255]);
const HEADER_TEXT: Rgba<u8> = Rgba([245, 247, 250, 255]);
const BEFORE_ACCENT: Rgba<u8> = Rgba([245, 158, 10, 255]);
const AFTER_ACCENT: Rgba<u8> = Rgba([15, 186, 130, 255]);
const NEUTRAL_ACCENT: Rgba<u8> = Rgba([102, 140, 242, 255]);

#[derive(Debug, Error)]
pub enum RenderError {
    #[error("missing video frame at {0:.2}s")]
    MissingFrame(f64),
    #[error("failed to save image {path}: {source}")]
    Save {
        path: PathBuf,
        #[source]
        source: image::ImageError,
    },
}

/// Full-resolution video frames, keyed by `frame_key(time_sec)`.
pub type FrameSet = HashMap<u64, RgbaImage>;

pub fn frame_key(time_sec: f64) -> u64 {
    time_sec.to_bits()
}

/// Pixel geometry for one recording.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Geometry {
    /// Visible content area (whole screen, or just the recorded app's windows).
    pub content: NormalizedRect,
    /// Size of the video frames the click coordinates refer to (`events.json` videoWidth/videoHeight).
    pub click_space_size: Option<(f64, f64)>,
}

/// A rectangle in source pixels (top-left origin).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PxRect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl PxRect {
    fn new(x: f64, y: f64, w: f64, h: f64) -> Self {
        Self { x, y, w, h }
    }
    fn max_x(&self) -> f64 {
        self.x + self.w
    }
    fn max_y(&self) -> f64 {
        self.y + self.h
    }
    fn mid_x(&self) -> f64 {
        self.x + self.w / 2.0
    }
    fn mid_y(&self) -> f64 {
        self.y + self.h / 2.0
    }
    fn area(&self) -> f64 {
        self.w * self.h
    }
    fn integral(&self) -> Self {
        let x0 = self.x.floor();
        let y0 = self.y.floor();
        Self::new(x0, y0, self.max_x().ceil() - x0, self.max_y().ceil() - y0)
    }
    fn intersection(&self, other: &Self) -> Option<Self> {
        let x0 = self.x.max(other.x);
        let y0 = self.y.max(other.y);
        let x1 = self.max_x().min(other.max_x());
        let y1 = self.max_y().min(other.max_y());
        (x1 > x0 && y1 > y0).then(|| Self::new(x0, y0, x1 - x0, y1 - y0))
    }
    fn contains(&self, p: (f64, f64)) -> bool {
        p.0 >= self.x && p.0 < self.max_x() && p.1 >= self.y && p.1 < self.max_y()
    }
    fn inset(&self, d: f64) -> Self {
        Self::new(self.x + d, self.y + d, self.w - 2.0 * d, self.h - 2.0 * d)
    }
}

pub fn render(
    plan: &PlannedShot,
    file_stem: &str,
    frames: &FrameSet,
    geometry: &Geometry,
    output_dir: &Path,
    relative_dir: &str,
) -> Result<FeedbackShot, RenderError> {
    let after_image = frames
        .get(&frame_key(plan.time_sec))
        .ok_or(RenderError::MissingFrame(plan.time_sec))?;
    let (w, h) = (after_image.width() as f64, after_image.height() as f64);
    let full = PxRect::new(0.0, 0.0, w, h);
    let content = pixel_rect(&geometry.content, w, h).unwrap_or(full);
    let click_point = plan
        .click
        .as_ref()
        .and_then(|c| click_pixel(c, geometry, w, h));

    let path = |name: String| (output_dir.join(&name), format!("{relative_dir}/{name}"));

    let before_image = plan
        .before_time_sec
        .and_then(|t| frames.get(&frame_key(t)).map(|img| (t, img)));

    let (kind, before_time, before_image) = match (plan.kind, before_image) {
        (ShotKind::Change | ShotKind::Transient, Some((t, img))) => (plan.kind, t, img),
        // A still, or the BEFORE frame could not be decoded: one picture of the screen
        _ => {
            let (url, rel) = path(format!("{file_stem}.png"));
            draw(
                after_image,
                content,
                MAX_FULL_LONG_EDGE,
                &label(plan, Part::Still, false),
                if plan.reason == ShotReason::Flag {
                    RED
                } else {
                    NEUTRAL_ACCENT
                },
                None,
                click_point,
                &url,
            )?;
            let mut shot = FeedbackShot::new(ShotKind::Still, plan.reason, plan.time_sec, rel);
            shot.click = plan.click.clone();
            return Ok(shot);
        }
    };

    let region = pixel_rect(&plan.region.unwrap_or(NormalizedRect::FULL), w, h)
        .and_then(|r| r.intersection(&content));
    let region_share = match region {
        Some(r) if content.area() > 0.0 => r.area() / content.area(),
        _ => 1.0,
    };
    let zoom = region.is_some() && region_share < ZOOM_AREA_THRESHOLD;

    let (before_url, before_rel) = path(format!("{file_stem}-before.png"));
    let (after_url, after_rel) = path(format!("{file_stem}-after.png"));
    let mut context_rel = None;

    if let (true, Some(region)) = (zoom, region) {
        let crop = zoom_crop(&region, &content);
        let ring_in_crop = click_point.filter(|p| crop.contains(*p));
        draw(
            before_image,
            crop,
            MAX_CROP_LONG_EDGE,
            &label(plan, Part::Before, true),
            BEFORE_ACCENT,
            None,
            ring_in_crop,
            &before_url,
        )?;
        draw(
            after_image,
            crop,
            MAX_CROP_LONG_EDGE,
            &label(plan, Part::After, true),
            AFTER_ACCENT,
            Some(region),
            None,
            &after_url,
        )?;
        let (context_url, rel) = path(format!("{file_stem}-context.png"));
        draw(
            after_image,
            content,
            MAX_FULL_LONG_EDGE,
            &label(plan, Part::Context, false),
            NEUTRAL_ACCENT,
            Some(region),
            click_point,
            &context_url,
        )?;
        context_rel = Some(rel);
    } else {
        let outline = region.filter(|_| region_share < 0.8);
        draw(
            before_image,
            content,
            MAX_FULL_LONG_EDGE,
            &label(plan, Part::Before, false),
            BEFORE_ACCENT,
            None,
            click_point,
            &before_url,
        )?;
        draw(
            after_image,
            content,
            MAX_FULL_LONG_EDGE,
            &label(plan, Part::After, false),
            AFTER_ACCENT,
            outline,
            None,
            &after_url,
        )?;
    }

    let mut shot = FeedbackShot::new(kind, plan.reason, plan.time_sec, after_rel);
    shot.before_time_sec = Some(before_time);
    shot.before_image_path = Some(before_rel);
    shot.context_image_path = context_rel;
    shot.is_zoomed_crop = zoom;
    shot.changed_region = plan.region;
    shot.click = plan.click.clone();
    shot.diff_score = plan.score.map(|s| s.mean_diff);
    Ok(shot)
}

// MARK: - Geometry helpers (top-left origin, pixels)

pub fn pixel_rect(r: &NormalizedRect, w: f64, h: f64) -> Option<PxRect> {
    PxRect::new(r.x * w, r.y * h, r.width * w, r.height * h)
        .integral()
        .intersection(&PxRect::new(0.0, 0.0, w, h))
}

fn click_pixel(
    click: &SessionEvent,
    geometry: &Geometry,
    frame_w: f64,
    frame_h: f64,
) -> Option<(f64, f64)> {
    let (x, y) = (click.x?, click.y?);
    let (mut sx, mut sy) = (1.0, 1.0);
    if let Some((cw, ch)) = geometry.click_space_size {
        if cw > 0.0 && ch > 0.0 {
            sx = frame_w / cw;
            sy = frame_h / ch;
        }
    }
    Some((x * sx, y * sy))
}

/// A crop around `region`, padded, at least 40% x 35% of the content, kept inside the content.
pub fn zoom_crop(region: &PxRect, content: &PxRect) -> PxRect {
    let pad_x = content.w * 0.06;
    let pad_y = content.h * 0.06;
    let w = (region.w + pad_x * 2.0)
        .max(content.w * 0.40)
        .min(content.w);
    let h = (region.h + pad_y * 2.0)
        .max(content.h * 0.35)
        .min(content.h);
    let x = (region.mid_x() - w / 2.0)
        .max(content.x)
        .min(content.max_x() - w);
    let y = (region.mid_y() - h / 2.0)
        .max(content.y)
        .min(content.max_y() - h);
    PxRect::new(x, y, w, h).integral()
}

// MARK: - Labels

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Part {
    Still,
    Before,
    After,
    Context,
}

fn label(plan: &PlannedShot, part: Part, zoomed: bool) -> String {
    let after = format_timestamp(plan.time_sec);
    let before = format_timestamp(plan.before_time_sec.unwrap_or(plan.time_sec));
    let zoom_suffix = if zoomed { " (zoomed)" } else { "" };
    match part {
        Part::Still => {
            if plan.reason == ShotReason::Flag {
                format!("FLAGGED · {after}")
            } else {
                format!("SCREEN · {after}")
            }
        }
        Part::Before => format!("BEFORE · {before}{zoom_suffix}"),
        Part::After => {
            if plan.kind == ShotKind::Transient {
                format!("BRIEFLY SHOWN · {after}{zoom_suffix}")
            } else {
                format!("AFTER · {after}{zoom_suffix}")
            }
        }
        Part::Context => format!("WHOLE SCREEN · {after} (changed area outlined)"),
    }
}

// MARK: - Drawing

/// Crops `image` (pixel rect), scales it to fit `max_long_edge`, adds a label bar on top, an optional
/// red box (around `outline`, in source pixels) and an optional click ring (at `ring`, in source pixels),
/// and saves a PNG.
#[allow(clippy::too_many_arguments)]
fn draw(
    image: &RgbaImage,
    crop: PxRect,
    max_long_edge: u32,
    label: &str,
    accent: Rgba<u8>,
    outline: Option<PxRect>,
    ring: Option<(f64, f64)>,
    path: &Path,
) -> Result<(), RenderError> {
    let canvas = compose(image, crop, max_long_edge, label, accent, outline, ring);
    DynamicImage::ImageRgba8(canvas)
        .to_rgb8()
        .save(path)
        .map_err(|source| RenderError::Save {
            path: path.to_path_buf(),
            source,
        })
}

/// In-memory version of [`draw`] (used by tests).
#[allow(clippy::too_many_arguments)]
pub(crate) fn compose(
    image: &RgbaImage,
    crop: PxRect,
    max_long_edge: u32,
    label: &str,
    accent: Rgba<u8>,
    outline: Option<PxRect>,
    ring: Option<(f64, f64)>,
) -> RgbaImage {
    let full = PxRect::new(0.0, 0.0, image.width() as f64, image.height() as f64);
    let crop_rect = crop.integral().intersection(&full).unwrap_or(full);
    let cropped = imageops::crop_imm(
        image,
        crop_rect.x as u32,
        crop_rect.y as u32,
        (crop_rect.w as u32).max(1),
        (crop_rect.h as u32).max(1),
    )
    .to_image();

    let long_edge = cropped.width().max(cropped.height()) as f64;
    let scale = if long_edge > max_long_edge as f64 {
        max_long_edge as f64 / long_edge
    } else {
        1.0
    };
    let out_w = ((cropped.width() as f64 * scale).round() as u32).max(1);
    let img_h = ((cropped.height() as f64 * scale).round() as u32).max(1);
    let header_h = ((out_w.max(img_h) as f64 * 0.022) as u32).clamp(34, 52);
    let out_h = img_h + header_h;

    let scaled = if out_w != cropped.width() || img_h != cropped.height() {
        imageops::resize(&cropped, out_w, img_h, imageops::FilterType::CatmullRom)
    } else {
        cropped
    };

    let mut canvas = RgbaImage::from_pixel(out_w, out_h, HEADER_BACKGROUND);
    // Accent line along the top of the label bar
    fill_rect(&mut canvas, 0.0, 0.0, out_w as f64, 3.0, accent);
    let text_scale = ((header_h as f64 * 0.46 / 7.0).round() as u32).max(2);
    let text_y = (header_h + 3).saturating_sub(7 * text_scale) / 2;
    draw_text(&mut canvas, 14, text_y, label, text_scale, HEADER_TEXT);
    imageops::overlay(&mut canvas, &scaled, 0, header_h as i64);

    let to_canvas = |p: (f64, f64)| {
        (
            (p.0 - crop_rect.x) * scale,
            header_h as f64 + (p.1 - crop_rect.y) * scale,
        )
    };
    let line_width = (out_w.max(img_h) as f64 / 480.0).max(3.0);
    let image_area = PxRect::new(0.0, header_h as f64, out_w as f64, img_h as f64);

    if let Some(b) = outline {
        let pad = line_width * 2.0;
        let p0 = to_canvas((b.x, b.y));
        let p1 = to_canvas((b.max_x(), b.max_y()));
        let rect = PxRect::new(
            p0.0.min(p1.0) - pad,
            p0.1.min(p1.1) - pad,
            (p1.0 - p0.0).abs() + pad * 2.0,
            (p1.1 - p0.1).abs() + pad * 2.0,
        )
        .intersection(&image_area.inset(line_width / 2.0));
        if let Some(r) = rect {
            stroke_rect(&mut canvas, r, line_width, RED);
        }
    }
    if let Some(p) = ring {
        let c = to_canvas(p);
        let radius = (out_w.max(img_h) as f64 / 45.0).max(20.0);
        stroke_circle(&mut canvas, c, radius, line_width, line_width * 1.3, RED);
    }
    canvas
}

fn fill_rect(img: &mut RgbaImage, x: f64, y: f64, w: f64, h: f64, color: Rgba<u8>) {
    let x0 = x.round().max(0.0) as u32;
    let y0 = y.round().max(0.0) as u32;
    let x1 = ((x + w).round().max(0.0) as u32).min(img.width());
    let y1 = ((y + h).round().max(0.0) as u32).min(img.height());
    for yy in y0..y1 {
        for xx in x0..x1 {
            img.put_pixel(xx, yy, color);
        }
    }
}

/// Strokes the outline of `r` with a line of width `lw` centered on its edges.
fn stroke_rect(img: &mut RgbaImage, r: PxRect, lw: f64, color: Rgba<u8>) {
    let half = lw / 2.0;
    fill_rect(img, r.x - half, r.y - half, r.w + lw, lw, color);
    fill_rect(img, r.x - half, r.max_y() - half, r.w + lw, lw, color);
    fill_rect(img, r.x - half, r.y - half, lw, r.h + lw, color);
    fill_rect(img, r.max_x() - half, r.y - half, lw, r.h + lw, color);
}

/// A ring of `radius` (line width `lw`) plus a filled center dot of radius `dot`.
fn stroke_circle(
    img: &mut RgbaImage,
    c: (f64, f64),
    radius: f64,
    lw: f64,
    dot: f64,
    color: Rgba<u8>,
) {
    let reach = radius + lw;
    let x0 = (c.0 - reach).floor().max(0.0) as u32;
    let y0 = (c.1 - reach).floor().max(0.0) as u32;
    let x1 = ((c.0 + reach).ceil().max(0.0) as u32).min(img.width());
    let y1 = ((c.1 + reach).ceil().max(0.0) as u32).min(img.height());
    for y in y0..y1 {
        for x in x0..x1 {
            let dx = x as f64 + 0.5 - c.0;
            let dy = y as f64 + 0.5 - c.1;
            let d = (dx * dx + dy * dy).sqrt();
            if (d - radius).abs() <= lw / 2.0 || d <= dot {
                img.put_pixel(x, y, color);
            }
        }
    }
}

fn draw_text(img: &mut RgbaImage, x: u32, y: u32, text: &str, scale: u32, color: Rgba<u8>) {
    let step = 6 * scale;
    let mut cx = x;
    for ch in text.chars() {
        let glyph = bitmap_glyph(ch.to_ascii_uppercase());
        for (row, bits) in glyph.iter().enumerate() {
            for col in 0..5u32 {
                if (bits >> (4 - col)) & 1 == 1 {
                    fill_rect(
                        img,
                        (cx + col * scale) as f64,
                        (y + row as u32 * scale) as f64,
                        scale as f64,
                        scale as f64,
                        color,
                    );
                }
            }
        }
        cx = cx.saturating_add(step);
    }
}

/// 5x7 bitmap glyphs for the label bar (uppercase letters, digits and the few symbols labels use).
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
        'J' => [0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C],
        'K' => [0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11],
        'L' => [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F],
        'M' => [0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11],
        'N' => [0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11],
        'O' => [0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'P' => [0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10],
        'Q' => [0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D],
        'R' => [0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11],
        'S' => [0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E],
        'T' => [0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        'U' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'V' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04],
        'W' => [0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11],
        'X' => [0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11],
        'Y' => [0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04],
        'Z' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F],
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
        ':' => [0x00, 0x0C, 0x0C, 0x00, 0x0C, 0x0C, 0x00],
        '-' => [0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00],
        '.' => [0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C],
        ',' => [0x00, 0x00, 0x00, 0x00, 0x0C, 0x04, 0x08],
        '·' => [0x00, 0x00, 0x0C, 0x0C, 0x00, 0x00, 0x00],
        '(' => [0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02],
        ')' => [0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08],
        '/' => [0x01, 0x01, 0x02, 0x04, 0x08, 0x10, 0x10],
        _ => [0x00; 7],
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::diff::DiffScore;

    fn planned(kind: ShotKind, reason: ShotReason, region: Option<NormalizedRect>) -> PlannedShot {
        PlannedShot {
            kind,
            reason,
            time_sec: 4.0,
            before_time_sec: if kind == ShotKind::Still {
                None
            } else {
                Some(3.0)
            },
            region,
            click: Some(SessionEvent::click(3.5, 1000.0, 500.0)),
            score: Some(DiffScore {
                mean_diff: 0.03,
                max_tile_diff: 0.2,
                max_tile_changed_fraction: 0.4,
            }),
            priority: 10.0,
        }
    }

    fn frames(w: u32, h: u32) -> FrameSet {
        let mut f = FrameSet::new();
        f.insert(
            frame_key(3.0),
            RgbaImage::from_pixel(w, h, Rgba([200, 200, 200, 255])),
        );
        f.insert(
            frame_key(4.0),
            RgbaImage::from_pixel(w, h, Rgba([180, 190, 200, 255])),
        );
        f
    }

    fn temp_dir(name: &str) -> PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("reelbrief-render-{name}-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn small_change_gets_zoomed_before_after_and_context() {
        let dir = temp_dir("zoom");
        let geometry = Geometry {
            content: NormalizedRect::FULL,
            click_space_size: Some((2000.0, 1000.0)),
        };
        let plan = planned(
            ShotKind::Change,
            ShotReason::Click,
            Some(NormalizedRect::new(0.4, 0.4, 0.1, 0.1)),
        );
        let shot = render(
            &plan,
            "01a",
            &frames(2000, 1000),
            &geometry,
            &dir,
            "screenshots",
        )
        .unwrap();
        assert!(shot.is_zoomed_crop);
        assert_eq!(shot.image_path, "screenshots/01a-after.png");
        assert_eq!(
            shot.before_image_path.as_deref(),
            Some("screenshots/01a-before.png")
        );
        assert_eq!(
            shot.context_image_path.as_deref(),
            Some("screenshots/01a-context.png")
        );
        let after = image::open(dir.join("01a-after.png")).unwrap();
        // Crop is at least 40% of the width (800 px) and below the 1600 px crop limit
        assert_eq!(after.width(), 800);
        let context = image::open(dir.join("01a-context.png")).unwrap();
        assert_eq!(context.width(), 1920, "whole screen downscaled to 1920 px");
        assert!(dir.join("01a-before.png").is_file());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn large_change_is_full_screen_without_context() {
        let dir = temp_dir("full");
        let geometry = Geometry {
            content: NormalizedRect::FULL,
            click_space_size: None,
        };
        let plan = planned(
            ShotKind::Transient,
            ShotReason::ScreenChange,
            Some(NormalizedRect::new(0.0, 0.0, 0.9, 0.9)),
        );
        let shot = render(
            &plan,
            "02b",
            &frames(640, 400),
            &geometry,
            &dir,
            "screenshots",
        )
        .unwrap();
        assert!(!shot.is_zoomed_crop);
        assert_eq!(shot.kind, ShotKind::Transient);
        assert!(shot.context_image_path.is_none());
        let after = image::open(dir.join("02b-after.png")).unwrap();
        assert_eq!(after.width(), 640);
        assert_eq!(after.height(), 400 + 34, "image plus label bar");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn still_with_click_ring_and_content_crop() {
        let dir = temp_dir("still");
        let geometry = Geometry {
            content: NormalizedRect::new(0.25, 0.0, 0.5, 1.0),
            click_space_size: None,
        };
        let mut plan = planned(ShotKind::Still, ShotReason::Flag, None);
        plan.click = Some(SessionEvent::click(3.9, 400.0, 200.0));
        let shot = render(
            &plan,
            "03a",
            &frames(800, 400),
            &geometry,
            &dir,
            "screenshots",
        )
        .unwrap();
        assert_eq!(shot.kind, ShotKind::Still);
        assert_eq!(shot.image_path, "screenshots/03a.png");
        let img = image::open(dir.join("03a.png")).unwrap().to_rgb8();
        assert_eq!(img.width(), 400, "cropped to the app's content area");
        // The ring's center dot is red: click (400,200) -> crop-relative (200,200) + header 34
        assert_eq!(img.get_pixel(200, 234).0, [237, 41, 51]);
        // Accent line is red for flags
        assert_eq!(img.get_pixel(5, 1).0, [237, 41, 51]);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn labels_match_swift_wording() {
        let p = planned(ShotKind::Transient, ShotReason::Flag, None);
        assert_eq!(label(&p, Part::Before, true), "BEFORE · 00:03 (zoomed)");
        assert_eq!(label(&p, Part::After, false), "BRIEFLY SHOWN · 00:04");
        assert_eq!(label(&p, Part::Still, false), "FLAGGED · 00:04");
        let c = planned(ShotKind::Change, ShotReason::Context, None);
        assert_eq!(label(&c, Part::After, true), "AFTER · 00:04 (zoomed)");
        assert_eq!(label(&c, Part::Still, false), "SCREEN · 00:04");
    }

    #[test]
    fn zoom_crop_stays_inside_content() {
        let content = PxRect::new(0.0, 0.0, 1000.0, 800.0);
        let crop = zoom_crop(&PxRect::new(950.0, 10.0, 40.0, 20.0), &content);
        assert!(crop.x >= 0.0 && crop.max_x() <= 1000.0);
        assert!(crop.y >= 0.0 && crop.max_y() <= 800.0);
        assert_eq!(crop.w, 400.0);
        assert_eq!(crop.h, 280.0);
    }

    #[test]
    fn compose_draws_outline_box() {
        let img = RgbaImage::from_pixel(400, 300, Rgba([255, 255, 255, 255]));
        let out = compose(
            &img,
            PxRect::new(0.0, 0.0, 400.0, 300.0),
            1920,
            "AFTER · 00:01",
            AFTER_ACCENT,
            Some(PxRect::new(100.0, 100.0, 50.0, 50.0)),
            None,
        );
        // Left edge of the box (pad 6px): x = 94, y inside box range
        assert_eq!(*out.get_pixel(94, 34 + 120), RED);
        assert_eq!(*out.get_pixel(120, 34 + 120), Rgba([255, 255, 255, 255]));
        assert_eq!(*out.get_pixel(5, 1), AFTER_ACCENT);
    }
}
