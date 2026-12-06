# ReelBrief — YouTube Video Script

- **Target Length**: ~5:30 (easy to pace between 5 and 6.5 minutes)
- **Tone**: Calm, direct, conversational. Short sentences. Speak like you're showing a friend a tool you built on your desk.
- **Setup Before Rolling**:
  - Clean desktop, `ReelBrief` running in the menu bar (vintage cameraman icon visible).
  - A web app or demo site open with one obvious visual bug (e.g., clicking a button opens a broken popup or misaligned layout).
  - An AI coding assistant open in a second window (Cursor, Claude Code, Lovable, or Antigravity).

---

## 0:00 – 0:30 · Hook

**[VISUAL / SCREEN CUE]**
*Quick 3-second montage: taking 5 manual screenshots, dragging them into chat, typing a giant wall of text. Cut to a clean shot of `FEEDBACK.md` opening with a crisp `BEFORE | AFTER` side-by-side screenshot and a 2-sentence quote.*

**[SPOKEN]**
If you've ever tried to just record your screen with audio on a Mac — without installing virtual audio drivers or learning OBS — you know how annoying it is.

And if you build apps with AI — Cursor, Claude, Lovable, Antigravity — it's even worse. Something breaks on screen, so you take five manual screenshots, crop them, and write three paragraphs explaining what happened *before* you clicked and what broke *after*.

Tools like Loom upload your private screen to the cloud. Jam.dev is awesome, but it lives inside your browser. CleanShot and Screen Studio are great paid tools, just not built for AI feedback folders.

So I built a tiny, 100% local app to fill that exact gap. It's called **ReelBrief**. You hit record, talk for twenty seconds, and it writes the notes and pulls automatic before-and-after screenshots straight into your project folder. No cloud. No API bills. Let me show you how it works.

---

## 0:25 – 1:15 · The Secret Trick (Zero API Cost, 100% Private)

**[VISUAL / SCREEN CUE]**
*Simple clean diagram or quick screen graphic showing: `Recording (.mp4)` → `Local Voice Transcription` → `Check 4 frames: t-6s, t-3s, t-1s, t` → `Changed? Stitch BEFORE | AFTER` / `Same? Keep 1 clean shot`.*

**[SPOKEN]**
Here is the whole trick, and it is dead simple.

Most tools try to send your video to a cloud vision model. That costs money, it's slow, and you're uploading your private screen to someone else's server.

ReelBrief doesn't use a single cloud API call.

First, it transcribes your voice right on your Mac using local Whisper on Apple Silicon. That gives us exact timestamps for every thought you say.

Then, for each moment you talk about, ReelBrief checks just four frames from your video: six seconds before, three seconds before, one second before, and right when you spoke.

It compares those four frames locally on your machine.
- If something actually changed on screen — a popup opened, a layout jumped, an error appeared — ReelBrief stitches a crisp **Before and After** image side by side.
- If the screen stayed still, it just keeps one clean screenshot. And if you keep talking about the same screen, it skips duplicates.

Zero cloud tokens. Runs in a few seconds. And your recordings never leave your computer.

---

## 1:15 – 3:00 · Live Demo (Desktop Feedback → AI Coding Agent)

**[VISUAL / SCREEN CUE]**
*Zoom in on the macOS menu bar. Point to the vintage Hollywood cameraman icon. Click it to open the clean popover.*

**[SPOKEN]**
Up here in the menu bar is ReelBrief — that little vintage cameraman icon.

Click it, and you get a super clean popover. There are three modes:
- **Feedback** — creates your written notes and screenshots, then deletes the raw video to save space.
- **+ Video** — gives you the notes, the screenshots, *and* keeps the `.mp4`.
- **Video Only** — just a plain, fast screen recorder.

Let's leave it on **Feedback**. Notice the save folder is already set to my project. Microphone and computer audio are one tap each.

Now I'll press **Command + Shift + 9** — or click **Start Recording**.

**[VISUAL / SCREEN CUE]**
*Press `⌘⇧9`. Show the floating dark `● 00:01 [ ■ Stop ]` pill at the bottom of the screen. Walk through the demo app, click a button that triggers a visual UI change/error, and speak naturally.*

**[SPOKEN]**
*(Speaking as demo feedback)*
"Okay, look at this checkout card. When I click Apply Promo with an empty field, the whole button row shifts down and this weird red banner covers the total."

*(Talking back to the camera)*
Notice this little floating **Stop** pill at the bottom. It stays out of your way — and better yet, ReelBrief hides it from the recording automatically, so it never shows up in your video or screenshots.

I'll hit **Stop**.

**[VISUAL / SCREEN CUE]**
*Click `■ Stop`. Popover shows brief `Processing…` state (~3–5 seconds), then switches to the Ready card with `Copy AI Prompt` and `Open Folder`. Click `Open Folder`, open `FEEDBACK.md`.*

**[SPOKEN]**
Give it a few seconds — all local on the Mac — and it's done.

Let's open the folder. Here is `FEEDBACK.md`. Look at that:
- My exact spoken words, timestamped.
- And right underneath, a single side-by-side **Before and After** screenshot. On the left, the clean screen before I clicked. On the right, the broken banner after I clicked.

Now watch the best part. I go back to ReelBrief, click **Copy AI Prompt**, switch to my AI coding assistant, and hit **Paste**.

**[VISUAL / SCREEN CUE]**
*Click `Copy AI Prompt` in ReelBrief popover. Paste into Cursor / Claude Code / Antigravity and press Enter. Show the agent immediately reading `feedback/latest/FEEDBACK.md` and inspecting the before/after screenshot.*

**[SPOKEN]**
That's it. The AI reads the exact notes and sees the exact before-and-after visual diff. No manual screenshots. No typing essays. Even if you're a designer, a founder, or a client who never touches code, you can just zip up that folder and send it to your team.

---

## 3:00 – 3:50 · Everyday Screen Recorder (`Video Only`)

**[VISUAL / SCREEN CUE]**
*Click ReelBrief menu bar icon → select **Video Only** mode → point out `Movies/ReelBrief` folder + Mic / System Audio chips.*

**[SPOKEN]**
One more thing I love using it for: sometimes you don't want notes or AI prompts at all. You just want a clean screen recording with system audio.

Built-in macOS screen recording still won't capture your computer's audio without virtual audio drivers. OBS is amazing for streaming, but overkill for a quick clip.

In ReelBrief, just switch to **Video Only**, toggle your mic and computer audio, and hit **Command + Shift + 9**. No watermarks. No 5-minute cloud cap. No subscription. It drops a crisp `.mp4` straight into your `Movies/ReelBrief` folder.

---

## 3:50 – 4:45 · Mobile Device Mode (Android + iOS Simulator + Live Logs)

**[VISUAL / SCREEN CUE]**
*Open `Capture Source` in the popover. Show Desktop displays at the top, and under `Phones & Simulators`, show a connected Android phone / booted iOS Simulator. Then show an example `FEEDBACK.md` with a portrait `BEFORE | AFTER` mobile shot and the collapsible `Device Logs (00:06 – 00:16 · 2 errors)` block expanded.*

**[SPOKEN]**
Now, if you build mobile apps, this part is huge.

By default, ReelBrief stays focused on your Desktop so nothing gets in your way. But the moment you plug in an Android phone — or boot an iOS Simulator — it shows up right under **Capture Source**.

When you record a mobile device, ReelBrief captures **three things locked to the exact same timeline**:
1. The phone's screen.
2. Your Mac's microphone as you talk through the bug.
3. The live device logs — `adb logcat` on Android, or the live system log stream on iOS Simulator.

When you stop, ReelBrief doesn't dump fifty thousand lines of noisy logs on your AI. For every comment you made, it slices out just the ten-second window around that moment — eight seconds before, two seconds after — filters out OS noise, highlights crashes and HTTP 500s, and puts them in a neat collapsible block right under the phone's before-and-after screenshot.

Your coding agent gets what you said, what the phone showed, and the exact stack trace — all in one file.

---

## 4:45 – 5:30 · Windows, Linux & Outro

**[VISUAL / SCREEN CUE]**
*Quick glance at the GitHub repo (`cross-platform/` Rust workspace and `docs/` folder), then back to camera / clean end screen with repo link.*

**[SPOKEN]**
Right now the native Mac app is up and running. And we already started a pure-Rust cross-platform engine for **Windows and Linux** — no heavy Electron wrapper, no WebView bloat — designed to run locally on your machine's GPU or NPU. I'll be testing the Windows and Linux builds next.

If you're tired of taking ten manual screenshots every time you want to show an AI — or a teammate — what's broken on your screen, check out **ReelBrief**.

Everything is linked in the description below. Drop a comment if you want to test the Windows or Linux build next, and I'll see you in the next one.

---

## YouTube Packaging Pack

### 5 High-CTR Title Options
1. **I Built a 100% Local Mac App That Turns Voice + Screen Into Before/After AI Bug Reports**
2. **Stop Taking Manual Screenshots for AI Coding Agents (Meet ReelBrief)**
3. **Talk to Your Screen → Automatic Before/After Screenshots & Notes ($0 API Cost)**
4. **This Tiny Mac Menu Bar App Replaces Manual Bug Reports (100% Local, Zero Cloud)**
5. **The Fastest Way to Give Visual Feedback to Cursor, Claude & Lovable (Free & Local)**

### 2 Thumbnail Concepts

**Concept A — "Before / After Magic" (Clean, High-Contrast Split)**
- **Left side**: A cluttered screen with 6 messy screenshot icons + a red `$` token meter crossed out.
- **Right side**: Clean dark `BEFORE | AFTER` card from ReelBrief with the **vintage Hollywood cameraman icon** popping out of a glowing corner badge.
- **Big 3-word text**: **`TALK → BEFORE / AFTER`** (or **`ZERO CLOUD TOKENS`**).

**Concept B — "Tiny Menu Bar Hero" (Minimal Apple Aesthetic)**
- **Center**: Bold zoom-in of the macOS menu bar showing the **vintage Hollywood cameraman icon** + the sleek floating **`● 00:19 [ ■ Stop ]`** pill.
- **Bottom arrow**: Points to a crisp `FEEDBACK.md` preview with a side-by-side UI diff screenshot.
- **Big 3-word text**: **`100% LOCAL FEEDBACK`**.

### Ready-to-Paste YouTube Description

```text
Stop taking 10 manual screenshots and typing essays every time something looks broken on screen.

Meet ReelBrief — a tiny, 100% local Mac menu bar app that records your screen while you talk, transcribes your voice on-device, and automatically pulls out the matching screenshots — stitching crisp side-by-side BEFORE | AFTER images whenever something changes on screen.

Zero cloud uploads. Zero accounts. Zero AI API bills.

Works great for:
• AI coding & web builders (Cursor, Claude Code, Lovable, Bolt, Antigravity)
• Founders, designers, and PMs giving visual feedback without long videos
• Anyone who wants a fast, free, watermark-free Mac screen recorder (Video Only mode)
• Mobile developers recording Android USB or iOS Simulator with synchronized device logs

⏱️ Chapters:
0:00 Stop typing long bug reports
0:25 The secret trick ($0 API cost, 100% private)
1:15 Live Demo: Record → Before/After Notes → Paste into AI
3:00 Everyday Mac Screen Recorder (Video Only mode)
3:50 Mobile Device Mode (Android + iOS Simulator + Live Logs)
4:45 Windows & Linux Rust engine + What's next

🛠️ Tools Needed (Free & Local):
• Video Only (Mac): Nothing extra! Uses built-in macOS ScreenCaptureKit.
• Desktop Feedback (Mac): brew install ffmpeg whisper-cpp
• Android Mobile Mode (Mac): brew install android-platform-tools scrcpy
• iOS Simulator Mode (Mac): Xcode (xcrun simctl)
• Windows / Linux full install commands: see docs/REQUIREMENTS_AND_SETUP.md in the repo.

🔗 Links:
• ReelBrief on GitHub: https://github.com/vokativ/reelbrief

#macOS #AICoding #Cursor #ClaudeCode #IndieDev #ScreenRecorder #LocalAI #Whisper
```
