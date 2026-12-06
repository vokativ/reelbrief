# ReelBrief Market Positioning (2026 Honest Landscape)

Good tools know what they replace — and what they don't. This is an honest look at the 2026 market across both jobs **ReelBrief** does: everyday local screen recording and turning spoken screen feedback into AI-ready context.

---

## 1. Need A: Everyday Mac Screen Recording

| Tool | Price (2026) | Strengths | Where It Trips People Up |
| :--- | :--- | :--- | :--- |
| **macOS `⌘⇧5` / QuickTime** | Free (built-in) | Already on every Mac. | **No native system audio** without installing virtual audio drivers (like BlackHole). Clunky save flow. |
| **OBS Studio** | Free (open-source) | Unbeatable for livestreaming, scenes, and pro video. | Huge cognitive overload just to record a 30-second bug or demo. |
| **Loom** | Free (25 videos, 5 min cap) · $15–$24/user/mo | Fast cloud links and team comments. | Cloud-first. Uploads private screens. Paywalls length and AI summaries. |
| **CleanShot X** | $35 one-time (+$19/yr updates) or Setapp | Best Mac screenshot, annotation, and quick-clip utility. | Paid; built for manual screenshots/clips, not AI feedback folders or voice-to-diff notes. |
| **Screen Studio** | $9/mo (yearly) or $29/mo | Gorgeous auto-zoom marketing demos and product launches. | Subscription; built for polished marketing videos, not quick dev feedback. |
| **Kap** | Free (open-source) | Simple Mac GIF/video capture. | Video/GIF only — no voice transcription or structured notes. |

---

## 2. Need B: Screen + Voice → AI Coding Agent Context

| Tool | Price & Model (2026) | Strengths | What's Different vs. ReelBrief |
| :--- | :--- | :--- | :--- |
| **Jam.dev** | Free (30 Jams/mo) · $14/creator/mo | Fantastic Chrome extension: instant replay, browser console/network logs, and MCP support for AI agents. | **Browser-only & cloud-hosted.** Doesn't record native desktop apps, local mobile simulators/phones, or write local repo folders. |
| **MacWhisper / Wispr Flow / Granola** | Free / Paid | Great local or cloud voice transcription. | **Audio-only.** No screenshots and no visual before/after context. |
| **Cloud Multimodal Video LLMs** | Pay-per-token API | Can watch raw video directly. | Expensive on long clips, slow to upload, and sends private screens to third-party servers. |
| **Emerging Local Mac Handoff Tools** *(Scrawl, Clipy, ReviewFlow, Screenpipe)* | Open-source / Indie | Validate this exact workflow: local screen + voice + screenshots for Cursor / Claude Code. | Focus mostly on desktop click/pointer snapshots or continuous background history — not side-by-side `BEFORE | AFTER` state diffs, mobile device logs, or a clean standalone screen recorder. |

---

## 3. What Makes ReelBrief Genuinely Distinct

ReelBrief sits at a specific, practical intersection no single tool covers cleanly today:

1. **Automatic Side-by-Side `BEFORE | AFTER` Visual Diffs ($0 API Cost)**:
   Instead of snapping one random frame or burning vision LLM tokens, ReelBrief checks `t-6s`, `t-3s`, `t-1s`, and `t` locally. When something changes on screen, it stitches a crisp **Before | After** PNG so an AI agent (or teammate) sees the exact transition in one glance.
2. **Synchronized Mobile Device Mode (Android USB + iOS Simulator)**:
   Records the phone screen, your Mac mic, and live device logs (`adb logcat` / `simctl log stream`) on one unified clock — slicing just the `[t-8s, t+2s]` error/crash window right under each mobile screenshot.
3. **Agent-Agnostic Local Repo Output**:
   Writes clean Markdown + PNGs straight into `<project>/feedback/latest/FEEDBACK.md`. Works with Cursor, Claude Code, Antigravity, Lovable, Bolt, Codex, or a human teammate — no vendor lock-in, no cloud account.
4. **Clean Everyday Mac Screen Recorder Built In**:
   Switch to **Video Only** to record your screen + mic + system audio natively on macOS with zero virtual audio drivers, zero watermarks, and zero OBS setup — backed by a pure-Rust cross-platform core for Windows and Linux.

---

## 4. When to Use Another Tool Instead

Be honest with users — ReelBrief isn't trying to replace everything:
- **Use Screen Studio** when you want cinematic auto-zoom product launch videos.
- **Use OBS Studio** for livestreams, multi-camera setups, or gaming.
- **Use Jam.dev** when a SaaS team wants shareable cloud browser-bug links synced to Jira/Linear.
- **Use CleanShot X** when you live in manual screenshot markup and scrolling web captures.
- **Use ReelBrief** when you want to **talk through a desktop or mobile screen locally** and hand an AI agent (or teammate) crisp notes, before/after screenshots, and synced mobile logs in seconds — or grab a fast, clean screen recording with system audio.
