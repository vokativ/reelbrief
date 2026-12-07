//! ReelBrief toolkit spike: Rust + iced (+ iced_layershell + ksni).
//!
//! One process, one runtime: `iced_layershell`'s daemon hosts both the pill and the
//! panel as layer-shell surfaces that share a single `App` state. The tray (ksni),
//! control socket and portal watcher are iced subscriptions feeding the same
//! message queue.

mod hypr;
mod ipc;
mod portal;
mod tray;
mod ui;

use std::sync::OnceLock;
use std::time::{Duration, Instant};

use iced::keyboard::{self, key::Named};
use iced::window::Id;
use iced::{Element, Event, Font, Subscription, Task, Theme, event, time, window};
use iced_layershell::reexport::{Anchor, KeyboardInteractivity, Layer, NewLayerShellSettings, OutputOption};
use iced_layershell::settings::{LayerShellSettings, Settings, StartMode};
use iced_layershell::to_layer_message;

const PROMPT: &str = "You are reviewing a ReelBrief recording. Summarise what the user did, \
list the flagged moments in order, and propose the next three actions.";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cmd {
    Toggle,
    Flag,
    Panel,
    CopyPrompt,
    Quit,
}

impl Cmd {
    pub fn name(self) -> &'static str {
        match self {
            Cmd::Toggle => "toggle",
            Cmd::Flag => "flag",
            Cmd::Panel => "panel",
            Cmd::CopyPrompt => "copy-prompt",
            Cmd::Quit => "quit",
        }
    }
    pub fn parse(s: &str) -> Option<Cmd> {
        [Cmd::Toggle, Cmd::Flag, Cmd::Panel, Cmd::CopyPrompt, Cmd::Quit].into_iter().find(|c| c.name() == s)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Brief,
    BriefVideo,
    Video,
}

impl Mode {
    pub const ALL: [Mode; 3] = [Mode::Brief, Mode::BriefVideo, Mode::Video];
    pub fn title(self) -> &'static str {
        match self {
            Mode::Brief => "Brief",
            Mode::BriefVideo => "Brief + Video",
            Mode::Video => "Video",
        }
    }
    pub fn blurb(self) -> &'static str {
        match self {
            Mode::Brief => "Voice and screen, written up as text",
            Mode::BriefVideo => "The brief, plus the screen video",
            Mode::Video => "Just the screen video",
        }
    }
}

#[derive(Clone)]
pub struct TrayHandle(pub tray::Handle);
impl std::fmt::Debug for TrayHandle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("TrayHandle")
    }
}

#[to_layer_message(multi)]
#[derive(Debug, Clone)]
pub enum Message {
    Cmd(Cmd),
    Start,
    Stop,
    Flag,
    SetMode(Mode),
    Tick,
    TrayReady(TrayHandle),
    Setting(portal::Setting),
    /// Escape pressed / keyboard focus lost on a window
    Dismiss(Id),
    PanelKey(Id, PanelKey),
    Closed(Id),
    Noop,
}

#[derive(Debug, Clone, Copy)]
pub enum PanelKey {
    PreviousMode,
    NextMode,
    Toggle,
}

pub struct App {
    pub dark: bool,
    pub reduce_motion: bool,
    pub ui_font: Font,
    pub mode: Mode,
    pub recording: Option<Instant>,
    pub flags: u32,
    pill: Option<Id>,
    panel: Option<Id>,
    tray: Option<TrayHandle>,
}

struct Init {
    portal: portal::Initial,
    cmd: Option<Cmd>,
}
static INIT: OnceLock<Init> = OnceLock::new();

// Iced's font family names are &'static; INIT owns the portal string.
fn system_font() -> Font {
    INIT.get()
        .and_then(|init| init.portal.font.as_deref())
        .map_or(Font::DEFAULT, Font::with_name)
}

impl App {
    fn boot() -> (App, Task<Message>) {
        let init = INIT.get().expect("init set in main");
        let app = App {
            dark: init.portal.dark,
            reduce_motion: init.portal.reduce_motion,
            ui_font: system_font(),
            mode: Mode::Brief,
            recording: None,
            flags: 0,
            pill: None,
            panel: None,
            tray: None,
        };
        let first = init.cmd.map(|c| Task::done(Message::Cmd(c))).unwrap_or_else(Task::none);
        (app, first)
    }

    pub fn elapsed(&self) -> Duration {
        self.recording.map(|t| t.elapsed()).unwrap_or_default()
    }

    fn theme(&self, _id: Id) -> Theme {
        if self.dark { Theme::Dark } else { Theme::Light }
    }

    fn style(&self, _theme: &Theme) -> iced::theme::Style {
        // layer surfaces are transparent; the widgets draw their own rounded backgrounds
        iced::theme::Style { background_color: iced::Color::TRANSPARENT, text_color: iced::Color::WHITE }
    }

    fn view(&self, id: Id) -> Element<'_, Message> {
        if Some(id) == self.pill {
            ui::pill(self)
        } else {
            ui::panel(self)
        }
    }

    fn subscription(&self) -> Subscription<Message> {
        fn key_or_focus(ev: Event, _s: event::Status, id: Id) -> Option<Message> {
            match ev {
                Event::Keyboard(keyboard::Event::KeyPressed { key: keyboard::Key::Named(Named::Escape), .. }) => {
                    Some(Message::Dismiss(id))
                }
                Event::Keyboard(keyboard::Event::KeyPressed { key, modifiers, repeat: false, .. }) => {
                    let key = match key.as_ref() {
                        keyboard::Key::Named(Named::ArrowUp | Named::ArrowLeft) => PanelKey::PreviousMode,
                        keyboard::Key::Named(Named::ArrowDown | Named::ArrowRight) => PanelKey::NextMode,
                        keyboard::Key::Named(Named::Enter) => PanelKey::Toggle,
                        keyboard::Key::Character("9" | "(")
                            if modifiers.control() && modifiers.shift() => PanelKey::Toggle,
                        _ => return None,
                    };
                    Some(Message::PanelKey(id, key))
                }
                Event::Window(window::Event::Unfocused) => Some(Message::Dismiss(id)),
                _ => None,
            }
        }
        fn signals() -> impl futures::Stream<Item = Cmd> {
            use tokio::signal::unix::{SignalKind, signal};
            iced::stream::channel(1, async |mut out: futures::channel::mpsc::Sender<Cmd>| {
                use futures::SinkExt;
                let (Ok(mut term), Ok(mut int)) = (signal(SignalKind::terminate()), signal(SignalKind::interrupt())) else {
                    return;
                };
                tokio::select! { _ = term.recv() => {}, _ = int.recv() => {} }
                let _ = out.send(Cmd::Quit).await;
            })
        }

        let mut subs = vec![
            Subscription::run(ipc::commands).map(Message::Cmd),
            Subscription::run(tray::stream),
            Subscription::run(portal::changes).map(Message::Setting),
            Subscription::run(signals).map(Message::Cmd),
            event::listen_with(key_or_focus),
            window::close_events().map(Message::Closed),
        ];
        if self.recording.is_some() {
            let every = if self.reduce_motion { Duration::from_secs(1) } else { Duration::from_millis(33) };
            subs.push(time::every(every).map(|_| Message::Tick));
        }
        Subscription::batch(subs)
    }

    fn update(&mut self, message: Message) -> Task<Message> {
        match message {
            Message::Cmd(cmd) => match cmd {
                Cmd::Toggle => {
                    if self.recording.is_some() { self.stop() } else { self.start() }
                }
                Cmd::Flag => self.flag(),
                Cmd::Panel => self.toggle_panel(),
                Cmd::CopyPrompt => {
                    copy_prompt();
                    Task::none()
                }
                Cmd::Quit => self.quit(),
            },
            Message::Start => self.start(),
            Message::Stop => self.stop(),
            Message::Flag => self.flag(),
            Message::SetMode(m) => {
                if self.recording.is_none() {
                    self.mode = m;
                }
                Task::none()
            }
            Message::Tick => Task::none(),
            Message::TrayReady(h) => {
                self.tray = Some(h);
                self.sync_tray()
            }
            Message::Setting(portal::Setting::Dark(d)) => {
                self.dark = d;
                Task::none()
            }
            Message::Setting(portal::Setting::ReduceMotion(r)) => {
                self.reduce_motion = r;
                Task::none()
            }
            Message::Dismiss(id) => {
                if Some(id) == self.panel { self.close_panel() } else { Task::none() }
            }
            Message::PanelKey(id, key) if Some(id) == self.panel => {
                match key {
                    PanelKey::Toggle => self.update(Message::Cmd(Cmd::Toggle)),
                    _ if self.recording.is_some() => Task::none(),
                    _ => {
                        let modes = Mode::ALL;
                        let index = modes.iter().position(|&m| m == self.mode).unwrap();
                        let step = if matches!(key, PanelKey::NextMode) { 1 } else { modes.len() - 1 };
                        self.mode = modes[(index + step) % modes.len()];
                        Task::none()
                    }
                }
            }
            Message::Closed(id) => {
                if Some(id) == self.panel { self.panel = None }
                if Some(id) == self.pill { self.pill = None }
                Task::none()
            }
            Message::Noop => Task::none(),
            // layer-shell actions (NewLayerShell, ...) are consumed by the runtime
            _ => Task::none(),
        }
    }

    fn start(&mut self) -> Task<Message> {
        if self.recording.is_some() {
            return Task::none();
        }
        self.recording = Some(Instant::now());
        self.flags = 0;
        let id = Id::unique();
        self.pill = Some(id);
        let (w, h) = ui::PILL_SIZE;
        Task::batch([
            Task::done(Message::NewLayerShell {
                id,
                settings: NewLayerShellSettings {
                    size: Some((w, h)),
                    layer: Layer::Overlay,
                    anchor: Anchor::Bottom,
                    // -1: centre on the output itself, ignore other surfaces' exclusive zones
                    exclusive_zone: Some(-1),
                    margin: Some((0, 0, 16, 0)),
                    keyboard_interactivity: KeyboardInteractivity::None,
                    output_option: OutputOption::Active,
                    events_transparent: false,
                    namespace: Some("reelbrief-pill".into()),
                },
            }),
            self.sync_tray(),
        ])
    }

    fn stop(&mut self) -> Task<Message> {
        if self.recording.take().is_none() {
            return Task::none();
        }
        let close = self.pill.take().map(window::close).unwrap_or_else(Task::none);
        Task::batch([close, self.sync_tray()])
    }

    fn flag(&mut self) -> Task<Message> {
        if self.recording.is_some() {
            self.flags += 1;
        }
        Task::none()
    }

    fn toggle_panel(&mut self) -> Task<Message> {
        if self.panel.is_some() {
            return self.close_panel();
        }
        let id = Id::unique();
        self.panel = Some(id);
        let (w, h) = ui::PANEL_SIZE;
        Task::done(Message::NewLayerShell {
            id,
            settings: NewLayerShellSettings {
                size: Some((w, h)),
                layer: Layer::Top,
                anchor: Anchor::Top | Anchor::Right,
                // zone 0: sit below the bar's exclusive zone instead of over it
                exclusive_zone: Some(0),
                margin: Some((8, 8, 0, 0)),
                keyboard_interactivity: KeyboardInteractivity::OnDemand,
                output_option: OutputOption::Active,
                events_transparent: false,
                namespace: Some("reelbrief-panel".into()),
            },
        })
    }

    fn close_panel(&mut self) -> Task<Message> {
        self.panel.take().map(window::close).unwrap_or_else(Task::none)
    }

    fn sync_tray(&self) -> Task<Message> {
        let Some(h) = self.tray.clone() else { return Task::none() };
        let rec = self.recording.is_some();
        Task::future(async move {
            h.0.update(|t| t.recording = rec).await;
            Message::Noop
        })
    }

    fn quit(&mut self) -> Task<Message> {
        match self.tray.take() {
            Some(h) => Task::future(async move {
                h.0.shutdown().await;
                Message::Noop
            })
            .chain(iced::exit()),
            None => iced::exit(),
        }
    }
}

/// Puts a fixed sample prompt on the clipboard. Uses wlr-data-control (works with no
/// focused window, which is the tray-only case); the thread serves paste requests
/// until another client takes the selection.
fn copy_prompt() {
    use wl_clipboard_rs::copy::{MimeType, Options, Source};
    std::thread::spawn(|| {
        let mut o = Options::new();
        o.foreground(true);
        if let Err(e) = o.copy(Source::Bytes(PROMPT.as_bytes().into()), MimeType::Text) {
            eprintln!("[clipboard] {e}");
        }
    });
}

fn main() -> Result<(), iced_layershell::Error> {
    let arg = std::env::args().nth(1).unwrap_or_default();
    let cmd = match arg.as_str() {
        "" => None,
        "--toggle" => Some(Cmd::Toggle),
        "--flag" => Some(Cmd::Flag),
        "--panel" => Some(Cmd::Panel),
        "--quit" => Some(Cmd::Quit),
        other => {
            eprintln!("usage: reelbrief-iced [--toggle | --flag | --panel | --quit]\nunknown argument {other}");
            std::process::exit(2);
        }
    };

    // Already running? Forward the command (plain launch = open the panel) and exit.
    if ipc::send(cmd.unwrap_or(Cmd::Panel)).is_ok() {
        return Ok(());
    }
    if matches!(cmd, Some(Cmd::Quit | Cmd::Flag)) {
        eprintln!("reelbrief-iced is not running");
        std::process::exit(1);
    }
    ipc::bind().expect("control socket");

    let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("tokio");
    let portal = rt.block_on(portal::read_initial());
    drop(rt);
    INIT.set(Init { portal, cmd }).ok();
    let default_font = system_font();

    hypr::hide_pill_from_capture();
    iced_layershell::disable_clipboard();

    let result = iced_layershell::daemon(App::boot, "reelbrief", App::update, App::view)
        .subscription(App::subscription)
        .theme(App::theme)
        .style(App::style)
        .settings(Settings {
            id: Some("reelbrief-iced".into()),
            fonts: vec![
                include_bytes!("../../toolkit-assets/fonts/BarlowCondensed-Bold.ttf").as_slice().into(),
                include_bytes!("../../toolkit-assets/fonts/BarlowCondensed-ExtraBold.ttf").as_slice().into(),
                include_bytes!("../../toolkit-assets/fonts/JetBrainsMono[wght].ttf").as_slice().into(),
            ],
            default_font,
            // no surface at start: tray only until the pill/panel is requested
            layer_settings: LayerShellSettings { start_mode: StartMode::Background, ..Default::default() },
            ..Default::default()
        })
        .run();

    hypr::restore();
    ipc::cleanup();
    result
}
