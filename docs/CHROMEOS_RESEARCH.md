# ReelBrief on Chromebooks

*Research 2026-12-09. **Status: something to think about, not a plan.** Nothing here is scheduled. The two engine bugs
found along the way are in the backlog: [#6](https://github.com/vokativ/reelbrief/issues/6) and
[#7](https://github.com/vokativ/reelbrief/issues/7). Sources are linked inline: Google, Chromium and W3C pages, plus a
few third-party benchmarks, which are marked as such. Nothing here was run on a Chromebook. **(test)** = needs a real
device. **[INFERENCE]** = my reading, no source says it.*

## Verdict

**If we build for Chromebooks, it should be a web app, not a package.** A Chromebook can't run the Qt app with the Rust
engine in a way that reaches the screen. The browser can record the screen and the microphone, save to a folder, show a
floating pill, and run Whisper locally. The look carries over almost one-to-one: it is two OFL fonts, eight colours and
rounded rectangles.

| Route | Records the Chromebook screen? | Hotkeys from any app? | Verdict |
|---|---|---|---|
| **Web app (PWA)** in Chrome | **Yes**, with Chrome's picker each time | No | **Best fit** |
| Chrome **extension** | Yes, same picker (plus one tab with no picker) | Only while Chrome has focus | Optional add-on to the PWA |
| **Linux** (Crostini) running today's Qt app | No | No | Dead end for recording |
| **Linux CLI** on a video from ChromeOS's own recorder | Yes, via the built-in recorder | No | **Works now** (§5) |
| **Android** app (Play Store) | Unreliable, device-dependent | No | Not worth it |
| Isolated Web App | Yes, with no picker, **but only if an admin allows it** | No API found | Schools and companies only |
| Chrome App | n/a | n/a | Discontinued |

The thing that does not carry over is **the hotkey that works while you're in another app**. ChromeOS doesn't allow it,
not even for extensions. On a Chromebook you flag by saying "flag this" or clicking **Flag** on the pill. The keys
work only while Chrome itself has focus.

## 1. What a Chromebook can run in December 2026

- **Web apps and PWAs**: yes, on every Chromebook. Google keeps "a robust set of APIs for web developers" through the
  Android transition ([Google admin help, updated 2026-09-23](https://support.google.com/chrome/a/answer/16634428)).
  A PWA installs from its own website, and it can also be wrapped and listed on Google Play
  ([publish guide](https://developers.google.com/chromeos/app-development/publish/prepare-a-chromeos-app-for-launch-on-google-play)).
- **Chrome extensions**: yes, from the Chrome Web Store.
- **Chrome Apps**: discontinued. Users could no longer install them after ChromeOS 138, and they reach end of life in
  Jan 2028 ([timeline](https://support.google.com/chrome/a/answer/15950395)). This is the "packaged app" format you may
  remember.
- **Android apps** (ARCVM): yes, from Play.
- **Linux** (Crostini): available on 2019+ models but **off by default**, **not available on child accounts**, and
  "if you use your Chromebook at work or school, you might not be able to use Linux"
  ([help](https://support.google.com/chromebook/answer/9145439),
  [FAQ](https://developers.google.com/chromeos/app-development/develop/linux-on-chromeos-faq)).
  - From M147, new installs use "Baguette" (no container), and graphics acceleration there is "no longer supported"
    ([news](https://developers.google.com/chromeos/app-development/develop/news)).
- **Isolated Web Apps** (signed, high-trust web apps): ChromeOS 150 "lets users manually install Isolated Web Apps"
  ([release notes](https://support.google.com/chrome/a/answer/10314655)). The docs still say IWAs are for managed
  devices and select partners ([intro](https://developer.chrome.com/docs/iwa/introduction)), and the allowlist needs a
  Google partner contact ([allowlist](https://developer.chrome.com/docs/iwa/allowlist)). How a consumer would actually
  get one is undocumented.

### Googlebook OS (the Android-based successor)

- Google shipped **Googlebook** laptops on Oct 4–5, 2026. They run **Googlebook OS**: "built on the Android technology
  stack and paired with desktop foundations from ChromeOS", with "the desktop-class Chrome browser with extensions"
  ([blog.google, 2026-09-21](https://blog.google/products-and-platforms/devices/googlebook/pre-order-googlebook/)).
- Current Chromebooks keep getting ChromeOS updates "through mid-2034". "Many of our newest Chromebook devices will be
  eligible to transition over to Googlebook OS"; which ones is not published yet
  ([admin help](https://support.google.com/chrome/a/answer/16634428)).
- Cheap and school Chromebooks stay on ChromeOS. Those are the devices the people asking about this most likely have.
- **A web build runs on both systems.** An extension mostly does too, with differences: no native messaging yet, no
  ChromeOS-only APIs, and `SharedArrayBuffer` only in extension pages and offscreen documents
  ([Googlebook extension notes](https://developer.chrome.com/docs/extensions/how-to/googlebook)).

## 2. The web app: what works, what doesn't

### Recording: works

- `getDisplayMedia` with "Entire screen" records the whole Chromebook screen, including Android and Linux windows.
  ChromeOS offers a **Share system audio** checkbox for it
  ([screen-sharing controls](https://developer.chrome.com/docs/web-platform/screen-sharing-controls),
  [crbug 477036018](https://issues.chromium.org/issues/477036018)).
  - That bug is an open regression from Jan 2026: Citrix audio came through silent on ChromeOS 143/144. A Google
    engineer's test with ordinary tab and Android audio worked. **(test)**
- **Chrome's picker appears every time.** An ordinary Chromebook has no way to skip it: recording without the picker
  needs an admin policy and an IWA ([capability policies](https://support.google.com/chrome/a/answer/15820883)).
  - In the app this means Record → picker → "Entire screen" → Share.
- The microphone comes from `getUserMedia`, and `MediaRecorder` writes WebM (VP8/VP9 + Opus).
  - MP4/AAC on ChromeOS is unconfirmed; check `isTypeSupported()` at runtime.
  - WebM from a recording split into chunks has **no duration** in its header
    ([addpipe, third-party, 2026-06](https://blog.addpipe.com/duration-in-webm-videos-produced-by-chrome)). The brief
    handles that, but `--audio` and the session start time don't ([#6](https://github.com/vokativ/reelbrief/issues/6)).

### The pill: works, but it shows up in the video

- **Document Picture-in-Picture** gives an always-on-top window holding any HTML: the timer, the key caps, **Flag**
  with its count, and **Stop** ([docs](https://developer.chrome.com/docs/web-platform/document-picture-in-picture)).
- Limits:
  - It must open from a click. The **Record** click counts.
  - The app can't choose where it goes.
  - It has a small title bar.
  - It closes when the ReelBrief window closes.
- **It appears in whole-screen recordings on ChromeOS.** Chrome added hiding the pill from captures in M157, but the
  feature is on by default only on Windows; it is off on Mac, Linux and ChromeOS
  ([capture_switches.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/media/capture/capture_switches.cc),
  [crbug 574347876](https://issues.chromium.org/issues/574347876)). A web API to exclude it is still only a proposal
  ([w3c #330](https://github.com/w3c/mediacapture-screen-share/issues/330)).
  - Mitigation: the pill window knows its own position on screen (`screenX`/`screenY`). The app can log that rectangle
    during recording and leave it out of the visual diff, so moving the pill never counts as "something changed".
    **[INFERENCE] (test)**: screen coordinates have to be matched to the captured frame's scale.
- It is unconfirmed that the pill stays above Android and Linux windows on ChromeOS. **(test)**

### Flagging: two of the three ways work

| | macOS / Linux / Windows | Chromebook |
|---|---|---|
| Say "flag this" | ✅ | ✅ (needs only the transcript) |
| **Flag** button on the pill | ✅ | ✅ |
| `Ctrl ⇧ 8` while in another app | ✅ | ❌ |
| `Ctrl ⇧ 8` while in a Chrome tab | ✅ | Only with the extension. **(test)** |

- The extension docs say: "ChromeOS does not support global commands." Without global commands, "when the browser does
  not have focus, command shortcuts are inactive"
  ([chrome.commands](https://developer.chrome.com/docs/extensions/reference/api/commands)).
- Most people giving feedback on a web app are testing it **in a Chrome tab**. For them an extension shortcut does
  work, and that is the one real reason for an extension. **(test)**: whether it also fires while a PWA window or the
  pill is focused.
- The pill must not show key caps for a shortcut that won't work. Show them only when the extension is installed.

### Saving the brief to a project folder: works

- **File System Access** (`showDirectoryPicker`) writes `feedback/latest/` straight into a chosen folder. In an
  installed PWA the permission persists ([Chrome 122+](https://developer.chrome.com/blog/persistent-permissions-for-the-file-system-access-api)).
- Chrome refuses the root of Downloads, Documents and Desktop, but a folder inside them is fine
  ([blocklist](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/chrome/browser/file_system_access/blocklist_policy.md)).
- Unconfirmed: whether a project folder inside Linux files (Crostini) can be picked. That is where a developer's repo
  lives on a Chromebook. **(test)**
- Fallback: a `.zip` download.

## 3. Processing in the browser: possible, slower

Today's engine shells out to `ffmpeg`, `ffprobe` and `whisper-cli`. A browser can't run any of those, so the media
layer has to be replaced. The note logic itself can be reused.

- **Video frames:** WebCodecs plus a JS demuxer. In one third-party test, Mediabunny (WebCodecs) took 10.5 s where
  multithreaded ffmpeg.wasm took 49 s, and its download is 146 KB against 10.2 MB
  ([pixohub, 2026-11](https://pixohub.com/blog/webcodecs-vs-ffmpeg-wasm)).
  - ReelBrief only needs 160×90 thumbnails and a few full frames. Skip ffmpeg.wasm: it runs at 0.04–0.08× native speed
    ([ffmpeg.wasm benchmark](https://github.com/ffmpegwasm/ffmpeg.wasm/blob/main/apps/website/docs/performance.md)).
- **Note logic** (`reelbrief-core`: segmenting, diffing, crops, FEEDBACK.md): compile to WebAssembly once the
  ffmpeg/whisper calls sit behind an interface. Then the Mac, Linux, Windows and Chromebook briefs come from one
  codebase. **[INFERENCE]**: how much of the crate is free of process calls hasn't been checked.
- **Speech-to-text:**
  - **Whisper base.en in WebAssembly** (whisper.cpp wasm or Transformers.js) is the baseline. It runs about 2–3× real
    time on desktop CPUs ([whisper.wasm](https://github.com/ggml-org/whisper.cpp/blob/master/examples/whisper.wasm/README.md),
    [whisperweb, third-party, 2026-11](https://whisperweb.dev/blog/browser-whisper-speed-accuracy-benchmark-2026)).
    The model is a one-time 73–278 MB download, cached.
  - Multithreading needs cross-origin isolation (COOP/COEP headers), and the host has to send them.
  - Use WebGPU when `requestAdapter()` returns an adapter. No Chromebook GPU numbers exist.
  - **Chrome's built-in on-device speech recognition is off on ChromeOS.** It was "disabled on ChromeOS as the
    implementation is incomplete" in Aug 2025 ([crbug 436137785](https://issues.chromium.org/issues/436137785)), and
    the request to bring it back is still open ([crbug 534893147](https://issues.chromium.org/issues/534893147), Jul 2026).
    It also only listens live; it can't transcribe a file.
- **Note types (Bug / Idea / Question):** Chrome's Prompt API (Gemini Nano) runs only on **Chromebook Plus**, with 22 GB
  free and either a GPU with more than 4 GB of VRAM or 16 GB of RAM
  ([Prompt API](https://developer.chrome.com/docs/ai/prompt-api), updated 2026-10-21). Most Chromebooks miss that, so
  treat it as an extra, the way Apple Intelligence is on the Mac.

**Time to a brief, for a 5-minute recording [INFERENCE, no Chromebook benchmark exists]:**

| Chromebook | Speech (Whisper base.en, CPU) | Everything else |
|---|---|---|
| Chromebook Plus (i3 12th gen / Ryzen 3, 8 GB) | ~2–4 min | seconds |
| Entry level (Intel N100/N200, MediaTek) | ~4–8 min | seconds |
| 4 GB school models | Risky: Whisper in one tab may run out of memory | |

That is slower than the Mac's one second, but still without upload. Two speed-ups:

- Transcribe while recording, in a Worker, so only the last chunk is left at Stop. This is the same idea as the Mac's
  live mode.
- Offer `tiny.en` on slow devices.

## 4. Keeping the look

All the tokens are in `cross-platform/desktop/src/qml/Theme.qml`:

- **Colours:** rec `#FF3B30`, flag `#FF9500`, ready `#34C759`, voice `#408CFF`, screen `#9E6BFF`, graphite
  `#1C1C1F` / `#303035`, and ink/base `#F2F2F7` / `#1C1C1E` (lines 12–42).
- **Fonts:** Barlow Condensed ExtraBold for the timer and RECORD, JetBrains Mono DemiBold for the caps labels (lines
  24–28).
  - Both are **SIL OFL**. They are bundled in `cross-platform/desktop/assets/fonts/` with their licence files, so they
    can ship as self-hosted `woff2`.
  - Self-hosting is required anyway: the app works offline, and extensions can't load remote assets.

| Desktop | Chromebook | What changes |
|---|---|---|
| Tray panel (`PanelWindow.qml`, 340 px) | Installed PWA window, or the extension popup | Same layout. There is no tray: it lives on the shelf. |
| Recording pill (`PillWindow.qml`) | Document PiP window | No custom shadow or rounded window edge: the PiP has its own frame. The pill stays graphite in both themes, as on the Mac. |
| Key caps lighting up on flag (`Keycap.qml`) | Same, in HTML | Shown only when the extension shortcut exists |
| Review window | Web page | New work on every platform except the Mac (`docs/PLATFORM_PARITY.md`) |
| Light/dark, reduced motion | `prefers-color-scheme`, `prefers-reduced-motion` | Same rules. **(test)**: that ChromeOS's dark mode reaches the PiP window. |
| Privacy line | Same text | Must say the pill may show in the video |

- **Rewrite the UI in HTML/CSS; don't port the QML.** Qt for WebAssembly draws to a canvas, so screen readers and text
  selection lose out. The app bundle is several MB, and the wasm port is GPLv3 or commercial
  ([Qt wasm](https://doc.qt.io/qt-6.11/wasm.html)). The UI is about ten small QML files.
- **Generate the tokens from one file** (`tokens.json` → `Theme.swift`, `Theme.qml`, `tokens.css`). The Mac and Linux
  apps already copy the same values by hand (`Theme.qml` lines 5–6). A third copy would drift.
- **Fixed-width timer digits:** `TimerReadout.qml` pins each digit cell. In CSS that is
  `font-variant-numeric: tabular-nums`, if Barlow has `tnum` **(test)**; otherwise use fixed-width spans as the QML does.

## 5. Something that works today: ChromeOS recorder + CLI in Linux

For Chromebook users who have Linux turned on, this needs no new app:

1. Turn on **Linux** and **Allow Linux to access your microphone**
   ([help](https://support.google.com/chromebook/answer/9145439)).
2. Install `reelbrief-cli`, `ffmpeg` and `whisper-cli` in Linux. The build must match the device: x86_64 or arm64.
3. Record with **Screen capture** (`Shift + Ctrl + Show windows`). Choose **Microphone** audio; **Device audio** would
   get transcribed too. The recording saves as a `.webm` in Downloads
   ([help](https://support.google.com/chromebook/answer/10474268)).
4. Right-click Downloads → **Share with Linux**, then run `reelbrief-cli <video> --project <repo>`.
   - Flags come only from saying "flag this".

**Checked here, without a Chromebook:** a WebM written as a stream has no duration (`ffmpeg … -f webm -live 1`, after
which `ffprobe -show_entries format=duration` prints `N/A`). Running `reelbrief-cli` on it, with a stand-in
`whisper-cli`, still gives a complete brief: `durationSec` 6.0 and the before/after pair. The engine falls back to the
last scanned frame (`lib.rs:439`). Two places don't fall back, both filed as
[#6](https://github.com/vokativ/reelbrief/issues/6):

- `--keep-video --audio` fails after the brief is written ("could not read the recording's duration").
- The session start time becomes the processing time instead of the recording time. On a Chromebook these can be far
  apart.

It is unconfirmed whether ChromeOS's recorder writes a duration; browser recordings split into chunks never do.

## 6. If we do it: the path

```mermaid
flowchart LR
  A[Record: getDisplayMedia + mic] --> B[MediaRecorder chunks]
  A --> P[Document PiP pill: timer, Flag, Stop]
  B --> W[Worker: Whisper wasm/WebGPU, live]
  B --> C[WebCodecs thumbnails]
  P --> E[events: flags, pill rect]
  W --> R[reelbrief-core in wasm]
  C --> R
  E --> R
  R --> F[feedback/latest via File System Access]
```

1. **Now (cheap):** fix [#6](https://github.com/vokativ/reelbrief/issues/6), then document the Linux + ChromeOS
   recorder route (§5).
2. **Spike on one real Chromebook,** ideally one entry-level and one Plus. Answer every **(test)** above, in a single
   throwaway page:
   - Does the PiP stay above Android and Linux windows?
   - Can the pill's rectangle be masked out of the diff?
   - Does system audio come through?
   - Can File System Access reach a folder in Linux files?
   - How fast is Whisper base.en?
   - Does dark mode reach the PiP?
3. **Split `reelbrief-core`** so its media and speech calls sit behind an interface, and build it to wasm. This
   benefits every platform, not just Chromebooks.
4. **PWA:** panel, pill, review page, and the shared tokens.
5. **Optional extension:** only for `Ctrl ⇧ 9` / `Ctrl ⇧ 8` while the user works in a Chrome tab.

**Don't build:** an Android app (screen recording through Android on ChromeOS works on some devices and not others,
[issue 215402572](https://issuetracker.google.com/issues/215402572)); a Chrome App (discontinued); an Isolated Web App
(admin-only for now).

## 7. Why not just use a Chrome extension that already exists?

Plenty of Chrome extensions record the screen, and several turn recordings into bug reports or agent prompts. Two
agents surveyed them (Dec 2026, vendor pages and Chrome Web Store listings; summary below).

| Product | Upload required? | Where the AI / transcription runs | Free? | AI or coding-assistant output |
|---|---|---|---|---|
| [Jam](https://jam.dev/docs/security) | Yes (Google Cloud) | Google Gemini | Capped | [Jam MCP](https://jam.dev/docs/jam-mcp) for Claude Code, Cursor, Codex |
| [Loom](https://support.atlassian.com/loom/docs/loom-ai-features) | Yes | OpenAI, Gemini, Speechmatics | Capped | [Record for agent](https://support.atlassian.com/loom/docs/record-for-agent/) (paid, 5 min, beta) |
| [Marker.io](https://help.marker.io/en/articles/12991910-ai-data-security-privacy) | Yes (AWS EU) | Amazon Bedrock (text only) | No | MCP |
| [BugHerd](https://bugherd.com/feature/mcp) | Yes | OpenAI (third-party index) | No | MCP |
| [Screencastify](https://www.screencastify.com/legal/subprocessors) | Mostly | OpenAI | Capped | Summaries, captions |
| [Screenity](https://screenity.io/help/privacy/privacy-and-data) | No (local) | Its own service, if you want captions | Yes | None |
| [Click & Record](https://clickandrecord.tech/) | No | Whisper inside the extension | Yes | Captions, HAR logs; no brief |
| [Bolo](https://github.com/NakliTechie/Bolo) (web app) | No | Whisper in the page | Yes | Transcript, summary; no brief |

**What none of them does:** record locally, transcribe locally, and write a numbered brief with one note per thought,
before/after screenshots, and a prompt for any AI assistant. The cloud tools come close on output, but they upload
the recording and run the AI at OpenAI, Google or Amazon. The local ones stop at captions.

**Where they beat ReelBrief:**

- **Developer context.** Jam, Marker.io and Click & Record also capture console logs, network requests and page
  events. A web app can't; only an extension can.
- **Team features.** Sharing links, Jira/Linear/GitHub integration, SOC 2 (Jam).
- **Reach.** Jam has 200K Chrome users, Screenity 300K, and Loom sits inside Atlassian.
- **Bigger models** write better summaries than small on-device ones.

### The privacy case, and why a web app is better than an extension for it

- **An extension is a standing permission.** Bug reporters typically ask to "read and change all your data on all
  websites" (`<all_urls>`), which covers every page you open, not only the one you record
  ([match patterns](https://developer.chrome.com/docs/extensions/develop/concepts/match-patterns)). Jam's and BugHerd's
  Web Store listings say they handle website content, and BugHerd's also authentication information.
- **Extensions update silently, and that has been abused.**
  - Cyberhaven's extension (~400K users) was hijacked through its Web Store account on 25 Dec 2024 and pushed an update
    that stole sessions and cookies
    ([TechCrunch](https://techcrunch.com/2024/12/27/cyberhaven-says-it-was-hacked-to-publish-a-malicious-update-to-its-chrome-extension)).
  - In 2026, ShotBird, a screenshot extension whose developer had promised local-only processing, was sold, and the
    new owner pushed a malicious update
    ([The Hacker News](https://thehackernews.com/2026/03/chrome-extension-turns-malicious-after.html)).
  - "Processes everything locally" is only true until the next update.
- **A web app has no access to other sites.** It can only see what you hand it: the screen you pick in Chrome's picker,
  the mic you allow, and the folder you choose. **[INFERENCE]**: that follows from the same-origin sandbox; no source
  compares the two directly.
- **A web app can also change under you,** through whoever controls its server. Mitigations:
  - Open source with published, versioned builds.
  - A strict content policy that blocks all outgoing requests except the one-time model download.
  - Optionally a downloadable offline build, as [Bolo](https://github.com/NakliTechie/Bolo) does with one HTML file.
- **If we add an extension (§6 step 5), keep it to `commands` only:** no host permissions, no content scripts, so it
  shows no permission warning. A permission added later disables the extension until the user accepts it
  ([permission warnings](https://developer.chrome.com/docs/extensions/develop/concepts/permission-warnings)). Users
  would notice if it started asking for more.

**What ReelBrief would offer on a Chromebook, in one line:** a full feedback brief from a recording that never leaves
the device, at no cost and with no account, from an app that can't see your other tabs. The extensions above give up
at least one of those.

## Open questions

- Which Chromebooks do the people you know have? Entry-level devices decide whether Whisper base.en is usable or
  `tiny.en` has to be the default there.
- Are they on managed school or work accounts? If so, Linux and some extensions may be blocked by their admin.
- Is privacy, plus free with no account, enough of a reason for them to choose ReelBrief over Jam or Loom? If they mostly
  give feedback on websites, console and network logs may matter more to them, and only an extension can capture those.
