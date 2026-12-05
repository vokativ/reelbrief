# ReelBrief UX, Communication & Progressive Disclosure Plan

> **Goal**: Make **ReelBrief** instantly understandable and zero-friction for **everyday non-technical users** and **AI-assisted "vibe coders"** (Lovable, v0, Bolt, Cursor, Claude Code, Antigravity), while still letting **power users and mobile developers** unlock Mobile Device Mode (iPhone/Android + synchronized logs), sensitivity tuning, and CLI automation without ever cluttering the default experience.

---

## 1. Our Three Audiences (and What Each One Cares About)

| Audience | Who They Are | What They Want | What Turns Them Off |
| :--- | :--- | :--- | :--- |
| **1. Non-Technical Users** | Founders, designers, PMs, QA reviewers, clients | Hit record, talk through what's broken or confusing, and send clear notes + screenshots (or a quick screen video) without typing essays. | Developer jargon (`whisper.cpp`, `ScreenCaptureKit`, `symlink`, `logcat`), terminal commands, or 15 settings in a menu. |
| **2. Web Builders / "Vibe Coders"** | People building apps with Lovable, v0, Bolt, Cursor, Claude Code, Antigravity | Show their AI assistant *exactly* what's wrong on screen in 20 seconds instead of taking 6 manual screenshots and writing paragraphs — then paste 1 prompt. | Complex setup, cloud accounts, extra AI API keys/billing, or confusing file paths. |
| **3. Power & Mobile Developers** | Native/cross-platform engineers debugging desktop & mobile apps | Plug in an iPhone or Android phone to capture screen + voice + synchronized device logs; tune visual diff sensitivity; script batch runs via `reelbrief-process`. | Dumbed-down tools that hide or remove advanced capabilities entirely. |

---

## 2. Core Messaging & Mental Model (Zero-Jargon Playbook)

### The 1-Sentence Pitch
> **"Show and tell for your screen — record your screen while talking, and ReelBrief turns it into written notes and automatic before/after screenshots, 100% private on your computer."**

### The 3-Bullet Explanation (README, Welcome Window, Landing Page)
- **Talk instead of typing long bug reports** — Click record, walk through what you see, and speak naturally.
- **Automatic before & after screenshots** — ReelBrief listens to what you say and pulls out the matching screenshots — automatically pairing a *Before* and *After* frame side by side whenever something changes on screen.
- **Private, local, and free** — Everything runs right on your computer. No cloud uploads, no accounts, and no extra AI API bills. *(Also works as a simple, clean screen recorder whenever you just want a video.)*

### Visual "Before vs. After ReelBrief" Comparison (for README & Landing Page)

| Without ReelBrief | With ReelBrief |
| :--- | :--- |
| Take 5–10 manual screenshots, crop them, rename them, and try to remember what happened first | Press **`⌘⇧9`**, talk for 20 seconds, press **`⌘⇧9`** again |
| Type 3 paragraphs explaining *"before I clicked Save it looked like X, then the popup broke"* | Get one clean `FEEDBACK.md` with your exact words + automatic **Before / After** side-by-side screenshots |
| Upload private screens to a paid cloud recorder or burn AI vision tokens on raw video | Click **Copy AI Assistant Prompt** and paste into Cursor, Claude, ChatGPT, Lovable, or Antigravity — **$0 cloud cost** |

### Jargon Translation Table (Enforced Across All UI Copy)

| Never Say in UI | Say Instead |
| :--- | :--- |
| `whisper.cpp` / `ggml-base.en.bin` / `Apple Metal` | **Voice Transcription** / **Voice Model (Ready)** |
| `ScreenCaptureKit` / `TCC` | **Screen Recording Permission** |
| `CoreGraphics visual diff` / `luma grid` | **Before/After Change Detection** |
| `feedback/latest symlink` | **Latest Feedback Folder** |
| `Post-processing pipeline` | **Creating your notes & screenshots…** |
| `ADB logcat` / `CoreMediaIO` / `syslog` | **Phone Screen & Live App Logs** *(only shown inside Devices / Advanced)* |

---

## 3. Golden Rule: Default = Desktop (Zero-Friction Happy Path)

**90% of users just want to record their computer screen and talk.**
- Out of the box, ReelBrief is **always set to Desktop + Feedback Notes & Screenshots**.
- A newcomer should NEVER be asked *"Desktop or Mobile?"*, *"Which sensitivity preset?"*, or *"Select log filter"* before their first recording.
- **Mobile Device Mode is invisible until relevant**:
  - It lives neatly under **Devices / Advanced**, AND
  - Only surfaces contextually as a subtle option when a physical iPhone/Android phone or Simulator is actually detected (e.g., `📱 iPhone 16 Pro detected — Record Phone?`).

---

## 4. Logical Progressive Disclosure: 3-Tier Menu & UI Hierarchy

### Tier 1 — Always Front-and-Center (Everyday Use)
What 95% of clicks hit:
1. **Start Recording** (`⌘⇧9`) — immediately uses Desktop default (or opens the clean 3-mode chooser).
2. **Last Session Actions** (only enabled once a recording exists):
   - **Copy AI Assistant Prompt** *(one-click paste for Cursor, Claude, Lovable, Antigravity)*
   - **Open Latest Feedback Folder**
3. **Quick Mode Choice** (in the pre-recording popup):
   - **Feedback Notes & Screenshots** *(Recommended — default)*
   - **Feedback Notes + Keep Video**
   - **Video Only** *(Simple screen recorder)*

### Tier 2 — Contextual / One Click Away (Light Customization)
Kept tidy in the menu without overwhelming newcomers:
- **Save Folder** (shows current folder name, e.g., `my-app` + recent folders + *Choose Folder…*)
- **Audio** submenu (or two clean checkmarks):
  - **Record Microphone** *(ON by default)*
  - **Record Computer Audio** *(ON by default)*
- **How to Use & Permissions…** (plain-English Welcome & 2-step setup guide)

### Tier 3 — Cleanly Tucked Under "Devices" / "Advanced" (Power & Mobile Devs)
Never clutters the top-level menu for non-technical users:
- **Capture Source** *(submenu — defaults to `Main Display`, only expands if user has multiple monitors or a connected phone)*:
  - Displays (`Built-in Display`, `External Monitor`)
  - `─── Mobile Devices ───`
  - **Record a Phone (iOS / Android + Logs)** *(disabled/subtle when no phone is connected; shows connected device name automatically when plugged in, with optional "Include Live App Logs" toggle)*
- **Advanced** *(submenu)*:
  - **Screenshot Change Sensitivity** (`Low` / `Medium (Default)` / `High` — with plain descriptions: *"Only big screen changes"*, *"Balanced"*, *"Catch small UI tweaks"*)
  - **Videos Folder** (for Video Only mode, defaults to `~/Movies/ReelBrief`)
  - **Voice Model Status** (`Ready (Runs locally)` / `Download Voice Model`)
  - **Command-Line Tool (`reelbrief-process`)** *(subtle info item for devs)*

---

## 5. Concrete Before / After Menu Tree Mockup

### Current Flat Menu (Getting Crowded as Features Grow)
```text
Start Recording (⌘⇧9)
───
Save Folder: my-app ▸
Display: Built-in Display ▸
Record Microphone ✓
Record Computer Audio ✓
Keep Full Video (.mp4)
Screenshot Change Sensitivity ▸
Videos Folder: Movies/ReelBrief ▸
───
Open Latest Feedback Folder
Copy AI Assistant Prompt
───
Voice Transcription Ready ✓
How to Use & Setup…
Quit ReelBrief
```

### Recommended Progressive-Disclosure Menu (Clean & Future-Proof)
```text
● Start Recording                          ⌘⇧9
  (Desktop · Notes & Screenshots)
───
  Copy AI Assistant Prompt
  Open Latest Feedback Folder
───
  Save Folder: my-app                      ▸
  Audio (Mic + Computer)                   ▸   ← Record Microphone ✓ / Record Computer Audio ✓
  Capture Source: Built-in Display         ▸   ← Displays + 📱 Connected Phones (Mobile Mode)
  Advanced                                 ▸   ← Sensitivity, Videos Folder, Voice Model, Keep Video
───
  How to Use & Setup…
  Quit ReelBrief                           ⌘Q
```

**Why this is dramatically cleaner:**
- Top-level menu drops from **13 items to 8**, with a crystal-clear visual hierarchy: **Act → Share → Configure → Help**.
- Adding **Mobile Device Mode** (iPhone/Android + synchronized logs) adds **zero clutter** to the top-level menu — it lives naturally inside `Capture Source ▸` (and only shows a badge like `Capture Source: Built-in Display (1 phone connected) ▸` when a phone is actually plugged in!).

---

## 6. Pre-Recording Chooser Copy (Friendly for Vibe Coders & Non-Tech Users)

When the user clicks **Start Recording** (or presses `⌘⇧9`), the compact floating chooser keeps it effortless:

- **Header**: **Ready to Record** *(Subtext: `Recording Built-in Display · Saving to my-app` — with a subtle `Change…` link)*
- **3 Clear Radio Cards**:
  1. **Feedback Notes & Screenshots** *(Recommended)*
     *"Turns what you say into written notes with automatic before/after screenshots. Deletes the raw video afterward to save space."*
  2. **Feedback Notes + Keep Video**
     *"Creates your notes and screenshots, and saves the full `.mp4` recording too."*
  3. **Video Only**
     *"Simple screen recorder — saves a clean `.mp4` video to your Movies folder with no transcription."*
- **Primary Button**: **Start Recording** *(plus subtle checkbox: `Remember my choice and start immediately next time` for repeat power users!)*

---

## 7. README & Landing-Page Messaging Structure

To serve all three audiences on GitHub and a future landing page without overwhelming anyone:
1. **Above the Fold (5 seconds to understand)**:
   - Tagline: *"Show and tell for your screen. Turn spoken feedback into written notes and before/after screenshots — 100% private on your Mac."*
   - 1 crisp visual diagram or GIF showing: **Talk + Click → `FEEDBACK.md` with Before/After PNG → Paste into Cursor / Claude / Lovable**.
2. **Who It's For (3 short cards)**:
   - **Building with AI? (Cursor, Claude, Lovable, Bolt, Antigravity)** — Stop typing bug essays and taking manual screenshots.
   - **Reviewing designs or websites?** — Share a folder of clear notes + visual comparisons instead of a 10-minute video nobody watches.
   - **Just need a quick screen video?** — Switch to *Video Only* mode for a fast, watermark-free `.mp4`.
3. **3-Step Quick Start** (plain English, no terminal jargon unless installing from source).
4. **Collapsible `<details>` at the Bottom**:
   - *For Developers & CLI Usage* (`reelbrief-process`, Swift package layout).
   - *Roadmap* (links to `docs/CROSS_PLATFORM_PLAN.md` and `docs/MOBILE_DEVICE_MODE_PLAN.md` — framed as "Coming Soon: Windows & Linux + Mobile Phone Recording with Live Logs").
