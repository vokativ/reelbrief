//! xdg Settings portal, `org.freedesktop.appearance`:
//! * `reduced-motion` (portal >= 1.21; absent on many desktops, treated as "animations allowed")
//! * `color-scheme` (0 none, 1 dark, 2 light)
//!
//! The winit shell does not need `color-scheme` (Slint's winit backend feeds
//! `Palette.color-scheme` from the same key); the layer-shell shell does, because its
//! custom platform does not.
use zbus::blocking::{Connection, Proxy};
use zbus::zvariant::OwnedValue;

const NS: &str = "org.freedesktop.appearance";

#[derive(Clone, Copy, Debug)]
pub enum Setting {
    ReducedMotion(bool),
    /// 0 = no preference, 1 = dark, 2 = light
    ColorScheme(u32),
}

fn parse(key: &str, v: &OwnedValue) -> Option<Setting> {
    let n = u32::try_from(v).ok()?;
    match key {
        "reduced-motion" => Some(Setting::ReducedMotion(n == 1)),
        "color-scheme" => Some(Setting::ColorScheme(n)),
        _ => None,
    }
}

/// Read the current values and watch for changes; `on_change` runs on a background thread.
pub fn watch(on_change: impl Fn(Setting) + Send + 'static) {
    std::thread::spawn(move || {
        let Ok(conn) = Connection::session() else { return };
        let Ok(p) = Proxy::new(
            &conn,
            "org.freedesktop.portal.Desktop",
            "/org/freedesktop/portal/desktop",
            "org.freedesktop.portal.Settings",
        ) else {
            return;
        };
        for key in ["reduced-motion", "color-scheme"] {
            if let Ok(v) = p.call::<_, _, OwnedValue>("ReadOne", &(NS, key)) {
                if let Some(s) = parse(key, &v) {
                    on_change(s);
                }
            }
        }
        let Ok(signals) = p.receive_signal("SettingChanged") else { return };
        for msg in signals {
            if let Ok((ns, key, v)) = msg.body().deserialize::<(String, String, OwnedValue)>() {
                if ns == NS {
                    if let Some(s) = parse(&key, &v) {
                        on_change(s);
                    }
                }
            }
        }
    });
}
