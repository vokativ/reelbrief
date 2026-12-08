//! xdg Settings portal: colour scheme, UI font, reduced-motion preference.
//! Read once synchronously at boot (needed for the default font) and then
//! followed live via the `SettingChanged` signal.

use futures::StreamExt;
use zbus::zvariant::{OwnedValue, Value};
use zbus::{Connection, Proxy};

const DEST: &str = "org.freedesktop.portal.Desktop";
const PATH: &str = "/org/freedesktop/portal/desktop";
const IFACE: &str = "org.freedesktop.portal.Settings";

const APPEARANCE: &str = "org.freedesktop.appearance";
const GNOME_IFACE: &str = "org.gnome.desktop.interface";
const GNOME_A11Y: &str = "org.gnome.desktop.a11y.interface";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Setting {
    Dark(bool),
    ReduceMotion(bool),
}

#[derive(Debug, Clone)]
pub struct Initial {
    pub dark: bool,
    pub reduce_motion: bool,
    /// Family name of the desktop UI font (e.g. "Adwaita Sans"), if the portal told us.
    pub font: Option<String>,
}

/// The portal wraps some values in an extra variant.
fn peel<'a>(v: &'a Value<'a>) -> &'a Value<'a> {
    match v {
        Value::Value(inner) => peel(inner),
        other => other,
    }
}

fn as_dark(v: &Value<'_>) -> Option<bool> {
    match peel(v) {
        Value::U32(1) => Some(true),
        Value::U32(_) => Some(false), // 0 = no preference, 2 = light
        _ => None,
    }
}

fn as_reduce(ns: &str, key: &str, v: &Value<'_>) -> Option<bool> {
    match (ns, key, peel(v)) {
        (GNOME_A11Y, "reduced-motion", Value::Str(s)) => Some(s.as_str() == "reduce"),
        (GNOME_IFACE, "enable-animations", Value::Bool(b)) => Some(!*b),
        _ => None,
    }
}

/// "Adwaita Sans 11" -> "Adwaita Sans"
fn font_family(desc: &str) -> String {
    let mut words: Vec<&str> = desc.split_whitespace().collect();
    while let Some(last) = words.last() {
        let l = last.to_ascii_lowercase();
        let is_size = l.parse::<f32>().is_ok();
        let is_style = matches!(
            l.as_str(),
            "bold" | "italic" | "oblique" | "light" | "medium" | "semibold" | "regular" | "heavy" | "thin"
        );
        if (is_size || is_style) && words.len() > 1 {
            words.pop();
        } else {
            break;
        }
    }
    words.join(" ")
}

async fn read(proxy: &Proxy<'_>, ns: &str, key: &str) -> Option<OwnedValue> {
    proxy.call("Read", &(ns, key)).await.ok()
}

async fn proxy(conn: &Connection) -> zbus::Result<Proxy<'static>> {
    Proxy::new(conn, DEST, PATH, IFACE).await
}

fn forced_reduce_motion() -> bool {
    std::env::var_os("REELBRIEF_REDUCE_MOTION").is_some_and(|v| v != "0")
}

async fn reduce_motion(p: &Proxy<'_>) -> bool {
    for (ns, key) in [(GNOME_A11Y, "reduced-motion"), (GNOME_IFACE, "enable-animations")] {
        if let Some(v) = read(p, ns, key).await {
            if as_reduce(ns, key, &v) == Some(true) {
                return true;
            }
        }
    }
    forced_reduce_motion()
}

pub async fn read_initial() -> Initial {
    let mut out = Initial { dark: true, reduce_motion: forced_reduce_motion(), font: None };
    let Ok(conn) = Connection::session().await else { return out };
    let Ok(p) = proxy(&conn).await else { return out };
    if let Some(v) = read(&p, APPEARANCE, "color-scheme").await {
        out.dark = as_dark(&v).unwrap_or(out.dark);
    }
    out.reduce_motion = reduce_motion(&p).await;
    if let Some(v) = read(&p, GNOME_IFACE, "font-name").await {
        if let Value::Str(s) = peel(&v) {
            out.font = Some(font_family(s.as_str()));
        }
    }
    out
}

/// Live changes (colour scheme, reduced motion).
pub fn changes() -> impl futures::Stream<Item = Setting> {
    iced::stream::channel(8, async |mut out: futures::channel::mpsc::Sender<Setting>| {
        use futures::SinkExt;
        let Ok(conn) = Connection::session().await else { return };
        let Ok(p) = proxy(&conn).await else { return };
        let Ok(mut sig) = p.receive_signal("SettingChanged").await else { return };
        while let Some(msg) = sig.next().await {
            let Ok((ns, key, val)) = msg.body().deserialize::<(String, String, OwnedValue)>() else { continue };
            let s = if ns == APPEARANCE && key == "color-scheme" {
                as_dark(&val).map(Setting::Dark)
            } else if as_reduce(&ns, &key, &val).is_some() {
                Some(Setting::ReduceMotion(reduce_motion(&p).await))
            } else {
                None
            };
            if let Some(s) = s {
                let _ = out.send(s).await;
            }
        }
    })
}
