//! StatusNotifierItem tray via `ksni` (pure D-Bus, no GTK).

use futures::channel::mpsc::{UnboundedSender, unbounded};
use futures::{SinkExt, StreamExt};
use ksni::menu::{MenuItem, StandardItem};
use ksni::{Icon, TrayMethods};

use crate::{Cmd, Message};

pub struct ReelTray {
    pub recording: bool,
    tx: UnboundedSender<Cmd>,
}

pub type Handle = ksni::Handle<ReelTray>;

impl ksni::Tray for ReelTray {
    fn id(&self) -> String {
        "reelbrief-spike-iced".into()
    }
    fn title(&self) -> String {
        "ReelBrief".into()
    }
    fn icon_pixmap(&self) -> Vec<Icon> {
        vec![icon(22, self.recording), icon(32, self.recording), icon(48, self.recording), icon(64, self.recording)]
    }
    fn tool_tip(&self) -> ksni::ToolTip {
        ksni::ToolTip {
            title: if self.recording { "ReelBrief — recording".into() } else { "ReelBrief".into() },
            ..Default::default()
        }
    }
    fn activate(&mut self, _x: i32, _y: i32) {
        let _ = self.tx.unbounded_send(Cmd::Panel);
    }
    fn menu(&self) -> Vec<MenuItem<Self>> {
        fn item(label: &str, enabled: bool, cmd: Cmd) -> MenuItem<ReelTray> {
            StandardItem {
                label: label.into(),
                enabled,
                activate: Box::new(move |t: &mut ReelTray| {
                    let _ = t.tx.unbounded_send(cmd);
                }),
                ..Default::default()
            }
            .into()
        }
        vec![
            item(if self.recording { "Stop Recording" } else { "Start Recording" }, true, Cmd::Toggle),
            item("Flag", self.recording, Cmd::Flag),
            MenuItem::Separator,
            item("Copy AI Prompt", true, Cmd::CopyPrompt),
            MenuItem::Separator,
            item("Quit", true, Cmd::Quit),
        ]
    }
}

/// Idle: neutral grey ring. Recording: solid red dot (#FF3B30).
/// ARGB32, network byte order, anti-aliased by 4x4 supersampling.
fn icon(size: i32, recording: bool) -> Icon {
    let n = size as usize;
    let c = size as f32 / 2.0;
    let (r_out, r_in) = if recording { (size as f32 * 0.38, 0.0) } else { (size as f32 * 0.40, size as f32 * 0.27) };
    let (cr, cg, cb) = if recording { (0xFF, 0x3B, 0x30) } else { (0x9A, 0x9A, 0xA0) };
    let mut data = Vec::with_capacity(n * n * 4);
    for y in 0..n {
        for x in 0..n {
            let mut cover = 0;
            for sy in 0..4 {
                for sx in 0..4 {
                    let px = x as f32 + (sx as f32 + 0.5) / 4.0 - c;
                    let py = y as f32 + (sy as f32 + 0.5) / 4.0 - c;
                    let d = (px * px + py * py).sqrt();
                    if d <= r_out && d >= r_in {
                        cover += 1;
                    }
                }
            }
            let a = (cover * 255 / 16) as u8;
            data.extend_from_slice(&[a, cr, cg, cb]);
        }
    }
    Icon { width: size, height: size, data }
}

pub fn stream() -> impl futures::Stream<Item = Message> {
    iced::stream::channel(16, async |mut out: futures::channel::mpsc::Sender<Message>| {
        let (tx, mut rx) = unbounded();
        match (ReelTray { recording: false, tx }).spawn().await {
            Ok(handle) => {
                let _ = out.send(Message::TrayReady(crate::TrayHandle(handle))).await;
            }
            Err(e) => {
                eprintln!("[tray] cannot register StatusNotifierItem: {e}");
                return;
            }
        }
        while let Some(cmd) = rx.next().await {
            let _ = out.send(Message::Cmd(cmd)).await;
        }
    })
}
