//! Tray pixmaps, drawn procedurally. Slint's tray (and ksni) take a pixel
//! buffer only: no themed icon names.

pub const N: u32 = 64;

fn disc(f: impl Fn(f32) -> f32, rgb: [u8; 3]) -> Vec<u8> {
    let c = (N as f32 - 1.0) / 2.0;
    let mut out = Vec::with_capacity((N * N * 4) as usize);
    for i in 0..N * N {
        let (x, y) = ((i % N) as f32 - c, (i / N) as f32 - c);
        let a = f((x * x + y * y).sqrt()).clamp(0.0, 1.0);
        out.extend_from_slice(&[rgb[0], rgb[1], rgb[2], (a * 255.0) as u8]);
    }
    out
}

/// 1px anti-aliased band between radii `a` and `b`.
fn band(d: f32, a: f32, b: f32) -> f32 {
    ((d - a + 0.5).clamp(0.0, 1.0)) * ((b - d + 0.5).clamp(0.0, 1.0))
}

/// Idle: monochrome ring with a centre dot (light grey, reads on dark bars). RGBA8.
pub fn idle_rgba() -> Vec<u8> {
    disc(|d| band(d, 0.0, 12.0).max(band(d, 21.0, 28.0)), [0xE6, 0xE6, 0xE6])
}

/// Recording: solid red dot (#FF3B30). RGBA8.
pub fn recording_rgba() -> Vec<u8> {
    disc(|d| band(d, 0.0, 28.0), [0xFF, 0x3B, 0x30])
}
