# Design Lessons from Not Boring Software → ReelBrief

*Research 2026-12-07. Sources: notbor.ing product pages and hero renders, App Store screenshots of all six apps
(Weather, Timer, Calculator, Camera, Habits, Vibes), ~250 recent App Store reviews, and their essay
["The Sound of Software"](https://notbor.ing/words/the-sound-of-software). Goal: a ReelBrief that feels
**good and native on macOS**, not "best in class", then carry what works to Windows (and less to Linux).*

---

## 1. What their apps actually look like (from the screenshots)

| Pattern | Where it shows | What it is |
|---|---|---|
| **Typography is the interface** | Timer "15", Calculator "25%", Weather "59", "65 LIGHT RAIN" | One huge, condensed, heavy numeral fills the screen. Everything else is small. |
| **Two type voices** | Weather detail ("RATE 0.09 IN", "NOW 12A 3A 6A"), Moon ("ILLUMINATION 13%") | Display: tall condensed caps. Data: tiny monospaced uppercase labels with leader rows, like an instrument panel. |
| **Monochrome + one meaningful accent** | Red sun, blue rain, yellow "! THUNDERSTORM !" pill, orange calculator operators | Black/white/grey base. Colour only where it *means* something (alert, active, data). |
| **Matte 3D objects with grain** | Clouds, moon, camera body, mountain, hero desk scenes | Clay-like rendered objects, soft shadows, film grain on flat backgrounds. Not glossy. |
| **Scrubbable timelines** | Weather hourly bar (NOW → 12P → 3 → 6), precipitation chart with a knob, Habits year grid | Time is a physical strip you drag. "NOW" is always marked. |
| **Skins** | Timer/Calculator in paper-cutout, chrome-holo, matte-black, orange | Same layout, different material. Personality is swappable; structure isn't. |
| **Reward moments** | "THE SUMMIT · COMPLETED" ribbon, "1000 HOURS" banner, laurels | Completion gets a ceremony: ribbon/stamp, big number, burst lines. |
| **Physical controls** | Camera dials, focus ring, colour swatches; Timer "scroll to set" | Controls look and feel like objects, with haptics and sound on every detent. |

### !Camera up close (2026 iPhone App of the Year)

(Not Boring) Camera won Apple's **2026 iPhone App of the Year** (announced Dec 3, 2026; launched June 2025).
From its product page, App Store screenshots and press coverage:
- **The UI is an object.** A fully 3D camera body with knurled dials, a sliding switch and a lens ring, with "dynamic lighting,
  sounds, & custom haptics". Their own copy: *"Click. Tick. Snap."* Every control has a sound and a detent.
- **Colourways:** the whole body is customisable (swatch grid by part: Body / Top / Lens / Buttons) and shareable.
- **Coloured geometric glyph + MONO CAPS label** for every setting (yellow EXPOSURE, blue SHUTTER SPEED, red WHITE BALANCE,
  teal MANUAL FOCUS, purple HISTOGRAM). Instantly scannable, works without reading.
- **Pro depth behind a simple surface:** Auto for easy captures, Manual for full control, histogram/zebra/peaking when you want it.
- **Speed is a feature:** "From lock screen to first snap in under 1 second."
- **Privacy said plainly:** "We collect nothing. We store nothing. We share nothing."
- **Reviews:** loved for the dials' haptics; criticised for paywall pop-ups, a missing basic (video), max zoom, and sound that
  wouldn't stay off.

## 2. What users say (App Store reviews)

**Loved** (repeated across apps): haptics ("I love the haptic feedback when scrolling"), sounds, *big bold numbers*,
"fun", "makes me check the weather more"; several ADHD users say the playfulness keeps them engaged.

**Hated** — and these are the real lessons:
1. **Paywall nagging** is the #1 complaint by far (pop-ups "every other tap", widgets that are upsell ads). → ReelBrief is free; never nag.
2. **Beauty over function**: missing basics (Timer: no seconds, max 90 min, no Live Activity; Camera: zoom limited, no video). "It prioritizes beauty over functionality." → Every delight must sit on top of complete, boring basics.
3. **Sound that won't turn off** ("Disabled sound entirely… Still paused my music!"). → One sound switch that truly works; never pause or duck the user's audio.
4. **"Way too many controls and moving parts"**, "seasick from the constant movement". → Few controls; respect *Reduce Motion*.
5. **No manual** ("can't find any literature on how to use this app"); layout overflow on small screens. → Inline help; test on a 13" MacBook.

## 3. What ReelBrief should take (macOS), in priority order

| # | Idea | Concretely in ReelBrief | Effort |
|---|---|---|---|
| 1 | **Big-number recording pill** | Timer in heavy condensed numerals (`.system(size:, weight: .heavy).width(.condensed)`, SF is native and free), tiny mono label `REC · DESKTOP`, orange **FLAG · 2**. Red dot is the only red. | S |
| 2 | **Accent = meaning** | Red = recording, orange = flag, green = brief ready. Everything else monochrome (system materials, dark-mode aware). Apply to pill, popover, review window, and the PNG label bars. | S |
| 3 | **Sound set ("similar opposites")** | Start = rising two-note, Stop = the same reversed, Flag = short "pin" with 4–6 pitch/timing variants, Brief Ready = soft chime. Bundled `.caf` files at low volume, one **Sounds** switch. Our own audio is already excluded from recordings (`excludesCurrentProcessAudio`); never pause music. | M (needs a sound designer or a good CC0 pack) |
| 4 | **Review window as a timeline** | Strip across the top like Weather's hourly bar: notes as segments, 🚩 as orange pins, screen changes as ticks, a knob to scrub; clicking jumps to the note. Mono uppercase time labels. | M |
| 5 | **"Brief ready" moment** | Popover/notification shows **3 NOTES · 1 FLAGGED** in big condensed type with a small stamp/ribbon, then the Copy AI Prompt button. One second of ceremony, not an animation show. | S |
| 6 | **Matte 3D, pre-rendered** | Render a small clay-style object set once (film-reel/clapper mascot, flag pin, empty-state scene) in Blender → PNG/HEIC @2x/@3x, plus the app icon in the same material. Live 3D (SceneKit/RealityKit) only for one signature moment, e.g. the reel spinning while recording. Pre-rendered = no performance cost, works the same on Windows. | M–L |
| 7 | **Instrument-panel details** | Mono uppercase labels with leader rows in Review and Setup ("SPEECH ········ BUILT IN", "SCREENSHOTS ···· 6"). Cheap, very "them". | S |
| 8 | **Skins (later)** | 2–3 colourways for pill/popover (Graphite, Paper, Signal Orange). Only after 1–7. | M |

**Guardrails** (from the complaints): basics first; no nags; one working sound switch; honour Reduce Motion
and Reduce Transparency; at most one animated thing on screen; keep the popover to *mode · Record · latest brief · Copy*;
a "How it works" link everywhere a new user might stall; every window must fit a 13" MacBook.

**Skip:** gamification/streaks/achievements (doesn't fit a work tool), shake/pinch gestures, haptics (Mac haptics only
fire on a Force Touch trackpad during a drag; not worth it for hotkey-driven flags).

## 4. What's built (macOS, 2026-12-07) — try it with `--design-preview`

```bash
open ~/Applications/ReelBrief.app --args --design-preview "/path/to/project/feedback/latest"
```
shows the recording pill (timer runs, **Flag** and **Stop** work, sounds play) and the review window for that session,
without recording anything. Stopping the preview fills the popover's "Brief ready" card.

- **Recording pill:** matte graphite object (always dark), pulsing red dot, `REC · DESKTOP` mono label, big condensed
  timer, orange **FLAG** key with count, round stop key. Respects Reduce Motion.
- **Popover:** graphite **RECORD** key with the shortcut keycap; "Brief ready" card with big numbers
  (NOTES / FLAGGED / PICTURES) and one prominent **Copy AI Prompt**; mono privacy line
  "RECORDED & PROCESSED ON THIS MAC · NOTHING IS UPLOADED"; Sounds switch in More.
- **Review window:** big stats (notes / flagged / length) and a **timeline**: numbered note segments (orange = flagged,
  then by type), orange flag pins, purple screenshot ticks; click a segment to jump to the note.
- **Shared:** `Theme.swift` (meaning colours, display + mono type, glyphs, `InstrumentRow`, `BigStat`, pressable keys).
- **Sounds:** our own, synthesised by `scripts/generate-sounds.py` (no third-party samples → no licence questions):
  Start/Stop are mirrored two-note mallet tones, Flag has 5 variants (never the same twice in a row), plus
  Brief Ready and Problem. Played with NSSound (mixes with music, never pauses it); our own audio is excluded from
  recordings; one switch turns all sounds off.

Not done yet: pre-rendered 3D art (needs Blender time or an illustrator), colourways/skins, restyling the
Setup window and the screenshot label bars in the brief images.

## 5. Fonts — what each platform already has

| Use | macOS | Windows 10 (1803+) / 11 | Linux |
|---|---|---|---|
| Big numbers | **SF Pro, condensed width** (built in) | **Bahnschrift Condensed** (built in since Win10 1803; DIN-style variable font with weight + width axes) | Nothing guaranteed → bundle an OFL font, e.g. **Barlow Condensed** or **Oswald** |
| Mono labels | **SF Mono** (built in) | **Consolas** (always) — Cascadia Mono where Windows Terminal is installed | Bundle **JetBrains Mono** or **IBM Plex Mono** (OFL), or fall back to the system monospace |
| Body text | SF Pro | Segoe UI Variable | System UI font (Cantarell/Noto/Inter…) |

So **Mac and Windows need no bundled fonts**; Linux does, and the Rust brief renderer (PNG labels, all platforms) should embed
one OFL mono font so labels look the same everywhere (replaces today's 5×7 bitmap font — parity item 4.6).
OFL allows bundling and redistribution in apps (include the licence text).

## 6. Sound pack options

| Option | Licence | Notes |
|---|---|---|
| **Our generated set** (`scripts/generate-sounds.py`) — *in use* | Ours | Tuned to the "similar opposites" rule; easy to tweak (pitch, length, brightness) and regenerate |
| [Kenney Interface Sounds](https://kenney.nl/assets/interface-sounds) (100 sounds) | CC0 | Good clicks/confirmations; no attribution needed. Not downloaded — say the word and I'll audition it |
| [Kenney UI Audio](https://kenney.nl/assets/ui-audio) (50 sounds) | CC0 | Buttons, switches, clicks |

The same `.caf`/`.wav` files work on Windows and Linux.

## 7. Carrying it to Windows (and Linux)

| Lesson | Windows | Linux |
|---|---|---|
| Big condensed numerals | Bahnschrift Condensed (built in) | Bundled OFL condensed font |
| Mono labels | Consolas / Cascadia Mono | Bundled OFL mono or system monospace |
| Accent = meaning | Same red/orange/green; Mica/Acrylic backdrop for the tray flyout; follow light/dark | Flat colours; follow the portal colour-scheme setting |
| Sounds | Same files; respect the system "Play sounds" setting and Focus Assist; exclude own audio from WASAPI loopback | Same files via PipeWire; off by default if no sound theme is active |
| Pre-rendered 3D | Same PNG assets (scale-100/150/200) | Same assets; no live 3D |
| Timeline review | Same design in the cross-platform UI (iced) | Same |
| Reduce Motion | "Animation effects" setting | `prefers-reduced-motion` / GTK enable-animations |

Linux is heterogeneous (GNOME/KDE/tiling WMs): keep it to bundled fonts + flat colours + sounds, no 3D or skins.

## Sources
- [!Camera product page](https://notbor.ing/product/camera) · [PetaPixel: Camera nominated for iPhone App of the Year](https://petapixel.com/2026/11/18/customizable-and-colorful-not-boring-camera-nominated-for-iphone-app-of-the-year/) · [iGeeksBlog: Camera is Apple's 2026 iPhone App of the Year](https://www.igeeksblog.com/not-boring-camera-iphone-app-of-the-year-2026/) · [iMore: 2026 App Store Award winners](https://www.imore.com/apps/iphone-apps/apple-reveals-its-2026-app-store-award-winners-not-boring-camera-takes-the-iphone-crown-with-things-3-and-bevel-also-recognized)
- Fonts: [Bahnschrift (Microsoft)](https://learn.microsoft.com/typography/font-list/bahnschrift) · [Windows 11 font list](https://learn.microsoft.com/typography/fonts/windows_11_font_list) · [Cascadia as a system font](https://www.ctrl.blog/entry/cascadia-system-font/)
- Sounds: [Kenney Interface Sounds (CC0)](https://kenney.nl/assets/interface-sounds) · [Kenney UI Audio](https://godotengine.org/asset-library/asset/796)
- [notbor.ing](https://notbor.ing/) · [Timer](https://notbor.ing/product/timer) · [Weather](https://notbor.ing/product/weather) · [Camera](https://notbor.ing/product/camera) · [Habits](https://notbor.ing/product/habits) · [Vibes](https://notbor.ing/product/vibes) · [The Sound of Software](https://notbor.ing/words/the-sound-of-software)
- App Store listings & reviews: [Weather](https://apps.apple.com/app/id1531063436) · [Timer](https://apps.apple.com/app/id1531048091) · [Calculator](https://apps.apple.com/app/id1533591596) · [Camera](https://apps.apple.com/app/id6737783441) · [Habits](https://apps.apple.com/app/id1593891243) · [Vibes](https://apps.apple.com/app/id1661440185)
- Andy Allen interviews: [State of Play](https://share.transistor.fm/s/eba95e0e) · [Dive Club S5E2](https://www.everand.com/podcast/711336899/S5-E2-Andy-Allen-What-s-wrong-with-software-design-today) · [UX Tools](https://www.uxtools.co/episodes/why-this-designer-takes-3-years-to-build-apps)
