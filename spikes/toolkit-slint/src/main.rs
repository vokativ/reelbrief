//! ReelBrief toolkit spike — Rust + Slint (winit backend, frameless windows).
use reelbrief_slint::{hypr, icons, ipc, portal};
use slint::{ComponentHandle, Timer, TimerMode};
use std::cell::RefCell;
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};

slint::include_modules!();

const SAMPLE_PROMPT: &str = "You are reviewing a ReelBrief capture. Summarise what I did and said, \
list the flagged moments with timestamps, and propose next steps.";

#[derive(Default)]
struct State {
    started: Option<Instant>,
    flags: i32,
    mode: i32,
}

struct App {
    tray: Tray,
    pill: Pill,
    panel: Panel,
    state: RefCell<State>,
    clipboard: RefCell<Option<arboard::Clipboard>>,
    tick: Timer,
    me: Weak<App>,
}

thread_local! {
    static APP: RefCell<Option<Rc<App>>> = const { RefCell::new(None) };
}

impl App {
    fn recording(&self) -> bool {
        self.state.borrow().started.is_some()
    }

    fn sync(&self) {
        let s = self.state.borrow();
        let rec = s.started.is_some();
        self.tray.set_recording(rec);
        self.pill.set_flag_count(s.flags);
        self.panel.set_recording(rec);
        self.panel.set_mode(s.mode);
        if let Some(t) = s.started {
            self.pill.set_timer_text(fmt_elapsed(t.elapsed()).into());
        }
    }

    fn toggle(&self) {
        if self.recording() {
            self.state.borrow_mut().started = None;
            self.tick.stop();
            let _ = self.pill.hide();
        } else {
            {
                let mut s = self.state.borrow_mut();
                s.started = Some(Instant::now());
                s.flags = 0;
            }
            self.pill.set_timer_text("00:00".into());
            let w = self.me.clone();
            self.tick.start(TimerMode::Repeated, Duration::from_millis(250), move || {
                if let Some(a) = w.upgrade() {
                    a.update_timer();
                }
            });
            let _ = self.pill.show();
        }
        self.sync();
    }

    fn update_timer(&self) {
        if let Some(t) = self.state.borrow().started {
            let txt = fmt_elapsed(t.elapsed());
            if self.pill.get_timer_text() != txt.as_str() {
                self.pill.set_timer_text(txt.into());
            }
        }
    }

    fn flag(&self) {
        if self.recording() {
            self.state.borrow_mut().flags += 1;
            self.sync();
        }
    }

    fn show_panel(&self) {
        self.sync();
        let _ = self.panel.show();
    }

    fn copy_prompt(&self) {
        let mut cb = self.clipboard.borrow_mut();
        if cb.is_none() {
            *cb = arboard::Clipboard::new().ok();
        }
        // The Clipboard object must stay alive: on Wayland the app serves the
        // selection itself.
        match cb.as_mut().map(|c| c.set_text(SAMPLE_PROMPT)) {
            Some(Ok(())) => eprintln!("clipboard: prompt copied"),
            other => eprintln!("clipboard: failed {other:?}"),
        }
    }

    fn quit(&self) {
        hypr::remove_rules();
        ipc::cleanup();
        let _ = slint::quit_event_loop();
    }

    fn command(&self, cmd: &str) {
        match cmd {
            "toggle" => self.toggle(),
            "flag" => self.flag(),
            "panel" => self.show_panel(),
            "quit" => self.quit(),
            other => eprintln!("unknown command {other:?}"),
        }
    }
}

fn to_image(rgba: Vec<u8>) -> slint::Image {
    slint::Image::from_rgba8(slint::SharedPixelBuffer::<slint::Rgba8Pixel>::clone_from_slice(&rgba, icons::N, icons::N))
}

fn fmt_elapsed(d: Duration) -> String {
    let s = d.as_secs();
    format!("{:02}:{:02}", s / 60, s % 60)
}

/// Run `f` on the UI thread with the app.
fn with_app(f: impl FnOnce(&Rc<App>) + Send + 'static) {
    let _ = slint::invoke_from_event_loop(move || {
        APP.with(|a| {
            if let Some(app) = a.borrow().as_ref() {
                f(app);
            }
        });
    });
}

fn main() -> Result<(), slint::PlatformError> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let cmd = args.iter().find_map(|a| match a.as_str() {
        "--toggle" => Some("toggle"),
        "--flag" => Some("flag"),
        "--panel" => Some("panel"),
        "--quit" => Some("quit"),
        _ => None,
    });

    // Second launch: hand over to the running instance. A bare launch while
    // an instance runs opens its panel (what a launcher click should do).
    if ipc::send(cmd.unwrap_or("panel")) {
        return Ok(());
    }
    if cmd == Some("quit") {
        return Ok(());
    }
    let scheme_override = args.windows(2).find(|w| w[0] == "--scheme").map(|w| w[1].clone());

    let rule_replies = hypr::install_rules();

    let tray = Tray::new()?;
    tray.set_idle_icon(to_image(icons::idle_rgba()));
    tray.set_rec_icon(to_image(icons::recording_rgba()));
    // needs the backend, which the first component creation initialises
    slint::set_xdg_app_id("reelbrief-slint")?;
    let pill = Pill::new()?;
    let panel = Panel::new()?;
    if let Some(s) = scheme_override {
        let scheme = if s == "light" { slint::language::ColorScheme::Light } else { slint::language::ColorScheme::Dark };
        panel.global::<Palette>().set_color_scheme(scheme);
    }

    let app = Rc::new_cyclic(|me| App {
        tray,
        pill,
        panel,
        state: RefCell::default(),
        clipboard: RefCell::new(None),
        tick: Timer::default(),
        me: me.clone(),
    });

    macro_rules! wire {
        ($comp:expr, $setter:ident, $method:ident) => {{
            let w = Rc::downgrade(&app);
            $comp.$setter(move || {
                if let Some(a) = w.upgrade() {
                    a.$method();
                }
            });
        }};
    }
    wire!(app.tray, on_toggle, toggle);
    wire!(app.tray, on_flag, flag);
    wire!(app.tray, on_copy_prompt, copy_prompt);
    wire!(app.tray, on_quit, quit);
    wire!(app.tray, on_open_panel, show_panel);
    wire!(app.pill, on_flag, flag);
    wire!(app.pill, on_stop, toggle);
    wire!(app.panel, on_toggle, toggle);
    {
        let w = Rc::downgrade(&app);
        app.panel.on_dismissed(move || {
            if let Some(a) = w.upgrade() {
                let _ = a.panel.hide();
            }
        });
        let w = Rc::downgrade(&app);
        app.panel.on_mode_picked(move |m| {
            if let Some(a) = w.upgrade() {
                a.state.borrow_mut().mode = m;
            }
        });
    }
    app.tray.show()?;

    APP.with(|a| *a.borrow_mut() = Some(app.clone()));
    eprintln!("hypr rules: {rule_replies:?}");
    eprintln!("color-scheme (Slint Palette): {:?}", app.panel.global::<Palette>().get_color_scheme());

    portal::watch(|setting| {
        if let portal::Setting::ReducedMotion(reduced) = setting {
            with_app(move |a| a.pill.set_reduced_motion(reduced));
        }
    });
    ipc::serve(|line| with_app(move |a| a.command(&line)))
        .map_err(|e| slint::PlatformError::Other(format!("socket: {e}")))?;

    if let Some(c) = cmd {
        with_app(move |a| a.command(c));
    }
    slint::run_event_loop_until_quit()?;
    hypr::remove_rules();
    ipc::cleanup();
    Ok(())
}
