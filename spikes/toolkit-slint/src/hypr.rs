//! Hyprland glue. Slint cannot create layer-shell surfaces, so on Hyprland the
//! frameless windows only behave like an overlay pill / popup panel when
//! window rules say so. They are applied at runtime (`hyprctl eval`) and
//! removed on exit; nothing is written to ~/.config.
use std::process::Command;

pub const PILL_TITLE: &str = "ReelBrief pill";
pub const PANEL_TITLE: &str = "ReelBrief";

// Re-defining a *disabled* rule under the same name does not replace it in
// Hyprland 0.57 (the old definition, incl. no_screen_share, stayed in force),
// so every process uses its own rule names.
static PILL_RULE: std::sync::LazyLock<String> = std::sync::LazyLock::new(|| format!("reelbrief-slint-pill-{}", std::process::id()));
static PANEL_RULE: std::sync::LazyLock<String> = std::sync::LazyLock::new(|| format!("reelbrief-slint-panel-{}", std::process::id()));

pub fn active() -> bool {
    std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some()
}

fn eval(lua: &str) -> String {
    Command::new("hyprctl")
        .args(["eval", lua])
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned())
        .unwrap_or_else(|e| format!("hyprctl failed: {e}"))
}

pub fn install_rules() -> Vec<String> {
    if !active() {
        return vec![];
    }
    // RB_SHOT=1 keeps the pill capturable (grim/screencopy honours no_screen_share too).
    let hide = if std::env::var_os("RB_SHOT").is_some() { "" } else { " no_screen_share = true," };
    // Omarchy ships the hyprbars plugin: floating windows would get a title bar.
    let bars = Command::new("hyprctl").args(["plugin", "list"]).output().map(|o| String::from_utf8_lossy(&o.stdout).contains("hyprbars")).unwrap_or(false);
    let common = format!(
        "float = true, pin = true, no_shadow = true, no_blur = true, no_anim = true, border_size = 0, rounding = 0{}",
        if bars { r#", ["hyprbars:no_bar"] = true"# } else { "" }
    );
    vec![
        eval(&format!(
            r#"hl.window_rule({{ name = "{}", match = {{ title = "^{PILL_TITLE}$" }}, {common}, no_focus = true,{hide} size = "220 64", move = "(monitor_w-window_w)/2 monitor_h-window_h-16" }})"#,
            *PILL_RULE
        )),
        eval(&format!(
            r#"hl.window_rule({{ name = "{}", match = {{ title = "^{PANEL_TITLE}$" }}, {common}, size = "340 420", move = "monitor_w-window_w-48 16" }})"#,
            *PANEL_RULE
        )),
    ]
}

pub fn remove_rules() {
    if !active() {
        return;
    }
    for n in [&*PILL_RULE, &*PANEL_RULE] {
        eval(&format!(r#"hl.window_rule({{ name = "{n}", enabled = false }})"#));
    }
}
