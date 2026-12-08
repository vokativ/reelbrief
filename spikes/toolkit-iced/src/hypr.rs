//! Hyprland: hide the pill from screen capture (runtime-only layer rule).

use std::process::Command;

fn eval(lua: &str) -> String {
    match Command::new("hyprctl").args(["eval", lua]).output() {
        Ok(o) => String::from_utf8_lossy(&o.stdout).trim().to_owned(),
        Err(e) => format!("hyprctl unavailable: {e}"),
    }
}

pub fn available() -> bool {
    std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some()
}

pub fn hide_pill_from_capture() {
    if !available() {
        return;
    }
    let reply = eval(
        r#"hl.layer_rule({ name = "reelbrief-pill", match = { namespace = "reelbrief-pill" }, no_screen_share = true })"#,
    );
    eprintln!("[hypr] no_screen_share rule reply: {reply}");
}

pub fn restore() {
    if !available() {
        return;
    }
    let reply = eval(r#"hl.layer_rule({ name = "reelbrief-pill", enabled = false })"#);
    eprintln!("[hypr] rule removed, reply: {reply}");
}
