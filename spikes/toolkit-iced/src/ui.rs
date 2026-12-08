//! Views for the recording pill and the panel. Plain iced widgets, custom styles;
//! this file is toolkit-neutral in layout terms and shared by every windowing backend.

use std::f32::consts::TAU;

use iced::font::{Family, Stretch, Style, Weight};
use iced::widget::{button, column, container, row, space, stack, text};
use iced::{Alignment, Background, Border, Color, Element, Font, Length, Padding, Shadow};

use crate::{App, Message, Mode};

pub const RED: Color = Color::from_rgb(1.0, 0.231, 0.188); // #FF3B30 recording
pub const ORANGE: Color = Color::from_rgb(1.0, 0.584, 0.0); // #FF9500 flag
pub const GREEN: Color = Color::from_rgb(0.204, 0.78, 0.349); // #34C759 ready

pub const BARLOW: Font = Font {
    family: Family::Name("Barlow Condensed"),
    weight: Weight::ExtraBold,
    stretch: Stretch::Normal,
    style: Style::Normal,
};
pub const MONO: Font = Font {
    family: Family::Name("JetBrains Mono"),
    weight: Weight::Medium,
    stretch: Stretch::Normal,
    style: Style::Normal,
};
pub const MONO_BOLD: Font = Font { weight: Weight::Bold, ..MONO };

pub const PILL_SIZE: (u32, u32) = (220, 64);
pub const PANEL_SIZE: (u32, u32) = (340, 420);

fn rgb(hex: u32) -> Color {
    Color::from_rgb8((hex >> 16) as u8, (hex >> 8) as u8, hex as u8)
}
fn alpha(c: Color, a: f32) -> Color {
    Color { a, ..c }
}

struct Pal {
    bg: Color,
    card: Color,
    border: Color,
    text: Color,
    dim: Color,
    /// RECORD key colours (monochrome, inverted against the panel)
    key_bg: Color,
    key_fg: Color,
}

impl Pal {
    fn new(dark: bool) -> Self {
        if dark {
            Pal { bg: rgb(0x1C1C1E), card: rgb(0x2C2C2E), border: rgb(0x48484A), text: rgb(0xF5F5F7), dim: rgb(0x98989D), key_bg: rgb(0xF5F5F7), key_fg: rgb(0x1C1C1E) }
        } else {
            Pal { bg: rgb(0xF5F5F7), card: rgb(0xFFFFFF), border: rgb(0xD2D2D7), text: rgb(0x1D1D1F), dim: rgb(0x6E6E73), key_bg: rgb(0x1D1D1F), key_fg: rgb(0xF5F5F7) }
        }
    }
}

fn dot<'a>(size: f32, color: Color) -> Element<'a, Message> {
    container(space())
        .width(size)
        .height(size)
        .style(move |_| container::Style {
            background: Some(Background::Color(color)),
            border: Border { radius: (size / 2.0).into(), ..Default::default() },
            ..Default::default()
        })
        .into()
}

// ───────────────────────── pill (always dark) ─────────────────────────

pub fn pill(app: &App) -> Element<'_, Message> {
    let graphite = rgb(0x1C1C1E);
    let ink = rgb(0xF5F5F7);
    let elapsed = app.elapsed();

    // pulsing dot: 1.4 s cycle, steady when the desktop asks for reduced motion
    let a = if app.reduce_motion {
        1.0
    } else {
        let phase = (elapsed.as_millis() % 1400) as f32 / 1400.0;
        0.35 + 0.65 * (0.5 + 0.5 * (phase * TAU).sin())
    };

    let secs = elapsed.as_secs();
    let timer = text(format!("{:02}:{:02}", secs / 60, secs % 60))
        .font(BARLOW)
        .size(32)
        .line_height(1.0)
        .color(ink);
    let label = text("REC · DESKTOP").font(MONO).size(8.5).line_height(1.0).color(alpha(ink, 0.6));

    let flag_key = button(
        container(text("FLAG").font(MONO_BOLD).size(11).color(graphite)).center_y(Length::Fill),
    )
        .padding(Padding { top: 0.0, bottom: 0.0, left: 8.0, right: 8.0 })
        .height(34)
        .on_press(Message::Flag)
        .style(|_, status| button::Style {
            background: Some(Background::Color(match status {
                button::Status::Hovered => Color::from_rgb(1.0, 0.65, 0.12),
                button::Status::Pressed => Color::from_rgb(0.9, 0.5, 0.0),
                _ => ORANGE,
            })),
            border: Border { radius: 10.0.into(), ..Default::default() },
            ..Default::default()
        });
    let badge = container(text(app.flags.to_string()).font(MONO_BOLD).size(9).line_height(1.0).color(graphite))
        .center_x(Length::Fill)
        .center_y(Length::Fill)
        .width(17)
        .height(17)
        .style(move |_| container::Style {
            background: Some(Background::Color(ink)),
            border: Border { radius: 9.0.into(), color: graphite, width: 1.5 },
            ..Default::default()
        });
    let flag = stack![
        container(flag_key).align_bottom(Length::Fill).align_left(Length::Fill),
        container(badge).align_top(Length::Fill).align_right(Length::Fill),
    ]
    .width(58)
    .height(46);

    let stop = button(container(space()).width(12).height(12).style(move |_| container::Style {
        background: Some(Background::Color(graphite)),
        border: Border { radius: 3.0.into(), ..Default::default() },
        ..Default::default()
    }))
    .padding(11)
    .on_press(Message::Stop)
    .style(move |_, status| button::Style {
        background: Some(Background::Color(match status {
            button::Status::Hovered => Color::WHITE,
            button::Status::Pressed => rgb(0xD0D0D4),
            _ => ink,
        })),
        border: Border { radius: 17.0.into(), ..Default::default() },
        ..Default::default()
    });

    let content = row![
        dot(10.0, alpha(RED, a)),
        column![label, timer].spacing(3),
        space().width(Length::Fill),
        flag,
        stop,
    ]
    .spacing(7)
    .align_y(Alignment::Center)
    .padding(Padding { top: 0.0, bottom: 0.0, left: 16.0, right: 12.0 });

    container(content)
        .width(Length::Fill)
        .height(Length::Fill)
        .center_y(Length::Fill)
        .style(move |_| container::Style {
            background: Some(Background::Color(graphite)),
            border: Border { radius: 32.0.into(), color: alpha(Color::WHITE, 0.14), width: 1.0 },
            ..Default::default()
        })
        .into()
}

// ───────────────────────── panel (follows light/dark) ─────────────────────────

pub fn panel(app: &App) -> Element<'_, Message> {
    let p = Pal::new(app.dark);
    let recording = app.recording.is_some();

    let status: Element<Message> = if recording {
        let secs = app.elapsed().as_secs();
        row![dot(8.0, RED), text(format!("REC {:02}:{:02}", secs / 60, secs % 60)).font(MONO).size(11).color(p.dim)]
            .spacing(6)
            .align_y(Alignment::Center)
            .into()
    } else {
        row![dot(8.0, GREEN), text("READY").font(MONO).size(11).color(p.dim)]
            .spacing(6)
            .align_y(Alignment::Center)
            .into()
    };
    let header = row![
        text("ReelBrief").size(22).font(Font { weight: Weight::Bold, ..app.ui_font }).color(p.text),
        space().width(Length::Fill),
        status
    ]
    .align_y(Alignment::Center);

    let cards = column(Mode::ALL.iter().map(|&m| mode_card(app, &p, m, recording))).spacing(8);

    let note: Element<Message> = if recording {
        text("Stop recording to change the mode.").size(12).color(RED).into()
    } else {
        space().height(15).into()
    };

    let (key_label, key_msg) = if recording { ("STOP", Message::Stop) } else { ("RECORD", Message::Start) };
    let key_bg = if recording { RED } else { p.key_bg };
    let key_fg = if recording { Color::WHITE } else { p.key_fg };
    let glyph: Element<Message> = if recording {
        container(space())
            .width(14)
            .height(14)
            .style(move |_| container::Style {
                background: Some(Background::Color(key_fg)),
                border: Border { radius: 3.0.into(), ..Default::default() },
                ..Default::default()
            })
            .into()
    } else {
        dot(14.0, RED)
    };
    let keycap = container(text("Ctrl ⇧ 9").font(MONO).size(11).color(key_fg))
        .padding(Padding { top: 4.0, bottom: 4.0, left: 8.0, right: 8.0 })
        .style(move |_| container::Style {
            background: Some(Background::Color(alpha(key_fg, 0.14))),
            border: Border { radius: 6.0.into(), color: alpha(key_fg, 0.35), width: 1.0 },
            ..Default::default()
        });
    let record_key = button(
        row![glyph, text(key_label).size(17).font(Font { weight: Weight::Bold, ..app.ui_font }).color(key_fg), space().width(Length::Fill), keycap]
            .spacing(10)
            .align_y(Alignment::Center),
    )
    .width(Length::Fill)
    .height(56)
    .padding(Padding { top: 0.0, bottom: 0.0, left: 18.0, right: 14.0 })
    .on_press(key_msg)
    .style(move |_, status| button::Style {
        background: Some(Background::Color(match status {
            button::Status::Hovered => alpha(key_bg, 0.9),
            button::Status::Pressed => alpha(key_bg, 0.8),
            _ => key_bg,
        })),
        border: Border { radius: 14.0.into(), ..Default::default() },
        ..Default::default()
    });

    let footer = text("RECORDED & PROCESSED ON THIS COMPUTER · NOTHING IS UPLOADED")
        .font(MONO)
        .size(8)
        .color(p.dim)
        .align_x(iced::alignment::Horizontal::Center)
        .width(Length::Fill);

    container(column![header, cards, note, space().height(Length::Fill), record_key, footer].spacing(12).padding(18))
        .width(Length::Fill)
        .height(Length::Fill)
        .style(move |_| container::Style {
            background: Some(Background::Color(p.bg)),
            border: Border { radius: 16.0.into(), color: p.border, width: 1.0 },
            text_color: Some(p.text),
            shadow: Shadow::default(),
            ..Default::default()
        })
        .into()
}

fn mode_card<'a>(app: &'a App, p: &Pal, mode: Mode, recording: bool) -> Element<'a, Message> {
    let selected = app.mode == mode;
    let (text_c, dim_c) = if recording { (alpha(p.text, 0.4), alpha(p.dim, 0.5)) } else { (p.text, p.dim) };
    let radio = container(if selected {
        Element::from(container(space()).width(8).height(8).style(move |_| container::Style {
            background: Some(Background::Color(text_c)),
            border: Border { radius: 4.0.into(), ..Default::default() },
            ..Default::default()
        }))
    } else {
        space().into()
    })
    .center_x(Length::Fill)
    .center_y(Length::Fill)
    .width(18)
    .height(18)
    .style(move |_| container::Style {
        border: Border { radius: 9.0.into(), color: if selected { text_c } else { dim_c }, width: 1.5 },
        ..Default::default()
    });

    let body = row![
        radio,
        column![
            text(mode.title()).size(14).font(Font { weight: Weight::Semibold, ..app.ui_font }).color(text_c),
            text(mode.blurb()).size(12).color(dim_c)
        ]
        .spacing(2)
    ]
    .spacing(12)
    .align_y(Alignment::Center);

    let (card, border, text_for_sel) = (p.card, p.border, p.text);
    let mut b = button(body)
        .width(Length::Fill)
        .padding(Padding { top: 10.0, bottom: 10.0, left: 14.0, right: 14.0 })
        .style(move |_, status| button::Style {
            background: Some(Background::Color(match status {
                button::Status::Hovered => alpha(card, 0.8),
                _ => card,
            })),
            border: Border {
                radius: 12.0.into(),
                color: if selected && !recording { text_for_sel } else if selected { alpha(text_for_sel, 0.35) } else { border },
                width: if selected { 2.0 } else { 1.0 },
            },
            ..Default::default()
        });
    if !recording {
        b = b.on_press(Message::SetMode(mode));
    }
    b.into()
}
