# v1.3 review handoff, web share folder, and pointer halo

2027-01-01 · macOS and Windows first (Arch/Omarchy preview) · Source reviewed at `190f48e`

Plan for the next small release of ReelBrief before broader user outreach. It keeps the local-agent prompt as the primary default, improves pairing and preservation for both local agents and browser-based AI tools, adds a single quiet web handoff action, and introduces a lightweight pointer halo on Flag.

## Goal and constraints

- **Local, free, no account:** Everything runs on the user's computer; nothing is uploaded unless the user chooses to share it.
- **Platform order:** macOS (Developer ID–signed, Apple-notarized DMG) and Windows (Microsoft Store MSIX) first. Retain Android cable/Wi-Fi and iPhone cable on Mac. Linux stays personal Arch/Omarchy preview.
- **Primary default unchanged:** **Save & Copy AI Prompt** stays the main button for AI agents that can read the session folder directly.
- **Maintain trusted distribution:** Keep Microsoft Store (`runFullTrust`) and Apple Developer ID notarization clean — **zero** browser/app sniffing, **zero** process enumeration, **zero** browser profile reads, and **zero** new permissions or entitlements.
- **Keep it small:** Let the receiving AI structure the feedback. No batching wizard, no PDF/ZIP/HTML exports, no image editor.

| Item | Primary benefit | Key touchpoints |
| --- | --- | --- |
| **1. `NOTE # · ID` stamped PNG headers** | Stops image mix-ups in both local agents and web tools | `ShotRenderer.swift`, `render.rs`, callers |
| **2. Upgraded `FEEDBACK.md` & default prompt** | Preserves "Works well" items, answers questions first, stops leaking unedited wording | `MarkdownReportWriter.swift`, `report.rs`, `SessionProcessor.swift`, `lib.rs`, tests |
| **3. Secondary `Share for Web tools` action** | One clean drag (plus optional 1-line starter prompt) for browser-based chats and builders | `ReviewWindowController.swift`, `MenuBarController.swift`, `ReviewWindow.qml`, `reviewmodel.cpp`, `controller.cpp`, core share writer |
| **4. Screenshot-only pointer halo on Flag** | Points at what "this" means with zero extra permissions | `EventRecorder.swift`, `MenuBarController.swift`, `inputlog.cpp`, `controller.cpp`, `ShotRenderer.swift`, `render.rs` |
| **5. Smoke test + 25–30s README demo** | Validates zero leakage & real handoff, produces the core outreach demo | Mac + Windows synthetic run, `README.md` |

---

## 1. Stamp `NOTE # · ID` onto rendered screenshot headers

Current rendered PNG headers show timestamps and shot roles (`BEFORE · 00:10 (zoomed)`, `AFTER · 00:11 (zoomed)`, `BRIEFLY SHOWN · 00:11`, `WHOLE SCREEN · 00:11 (changed area outlined)`, `FLAGGED · 00:15`, `SCREEN · 00:15`), without the note or shot ID. Because vision APIs do not carry a native filename field and clipboard paste/uploads can strip names or reorder files, stamping the ID directly onto the existing non-occluding header bar makes pairing reliable in both local agents and web tools.

**Changes:**
- Update [`Sources/FeedbackCore/ShotRenderer.swift`](../Sources/FeedbackCore/ShotRenderer.swift) (`label(for:part:zoomed:)`, `draw(...)`) and [`cross-platform/crates/reelbrief-core/src/render.rs`](../cross-platform/crates/reelbrief-core/src/render.rs) (`label(...)`, `compose(...)`), plus their callers, to pass the note/shot ID (e.g., `1a`, `1b`, `2a`).
- Prefix each header bar with high-contrast bold `NOTE # · ID` (for example, `NOTE 1 · 1a · AFTER · 00:11 (zoomed)`).
- Keep the ID text large enough and high-contrast (white on dark header bar, outside the screenshot pixels) to stay legible even after `768px`–`1024px` downscaling.
- Ensure red change outlines have comfortable outward padding (~8–12px) so they never touch or obscure small UI text.

---

## 2. Upgrade `FEEDBACK.md` & default agent prompt (and stop leaking unedited wording)

Current `FEEDBACK.md` output prints `<sub>Originally transcribed as: “…”</sub>` on edited notes, links `transcript.md` and `session.json` at the bottom, and does not instruct the AI to preserve `"Works well"` notes before editing.

**Changes:**
- Touchpoints: [`Sources/FeedbackCore/MarkdownReportWriter.swift`](../Sources/FeedbackCore/MarkdownReportWriter.swift), [`cross-platform/crates/reelbrief-core/src/report.rs`](../cross-platform/crates/reelbrief-core/src/report.rs), [`Sources/FeedbackCore/SessionProcessor.swift`](../Sources/FeedbackCore/SessionProcessor.swift), [`cross-platform/crates/reelbrief-core/src/lib.rs`](../cross-platform/crates/reelbrief-core/src/lib.rs), plus corresponding tests in [`Tests/FeedbackCoreTests/ReportTests.swift`](../Tests/FeedbackCoreTests/ReportTests.swift) and unit tests in `report.rs` / `review.rs`.
- **Add a dedicated `Works well — keep untouched` section near the top** of `FEEDBACK.md` (and echo it in a short closing reminder at the bottom) so agents preserve what already works instead of overwriting it while making other edits.
- **Separate `Questions — answer before changing code`** so AI tools answer and confirm rather than guessing and editing prematurely.
- **Remove `Originally transcribed as: “…”` from BOTH local `FEEDBACK.md` and shared `00-feedback.md`.** Raw original wording stays safely in `transcript.md` and `session.json` inside the working folder for local reference and Restore.
- Keep `screenshots/` intact in the working folder so Restore continues to work without dead links.
- Add the matching `NOTE # · ID` instruction line so agents match each note to the label stamped in the top bar of each screenshot.

---

## 3. Quiet secondary `Share for Web tools` action

Browser-based chats and cloud app builders cannot read a pasted local folder path without MCP, and several cloud builders' desktop apps (such as Lovable Desktop and Base44 Mac) also run agents in the cloud. At the same time, multi-file clipboard paste drops files `2..N` in Firefox, and single-paste mixed text + files fails in Safari and Firefox. By contrast, **drag-and-drop and the `+` file picker deliver all `N` files reliably across Chrome, Edge, Brave, Vivaldi, Safari (macOS), and Firefox (macOS + Windows).**

Putting a clean Markdown brief right inside an isolated `share/` folder lets a user drag everything in once — without opening another file, manually sorting images, or accidentally leaking removed notes.

**Primary default stays `Save & Copy AI Prompt`.** Add one quiet secondary button labeled **`Share for Web tools`**.

**Touchpoints:**
- [`Sources/FeedbackRecorderApp/ReviewWindowController.swift`](../Sources/FeedbackRecorderApp/ReviewWindowController.swift)
- [`Sources/FeedbackRecorderApp/MenuBarController.swift`](../Sources/FeedbackRecorderApp/MenuBarController.swift)
- [`cross-platform/desktop/src/qml/ReviewWindow.qml`](../cross-platform/desktop/src/qml/ReviewWindow.qml)
- [`cross-platform/desktop/src/reviewmodel.cpp`](../cross-platform/desktop/src/reviewmodel.cpp)
- [`cross-platform/desktop/src/controller.cpp`](../cross-platform/desktop/src/controller.cpp)
- Clean share exporter in `FeedbackCore` and `reelbrief-core`.

**Behavior on click (1 click, zero dialogs, zero browser detection):**
1. Save any pending review edits.
2. Clear and recreate `<session>/share/` inside the user's real, unvirtualized save folder (e.g., `Documents/ReelBrief/feedback/<session>/share/` — **never** `%LOCALAPPDATA%`, which Windows MSIX virtualizes away from Explorer and browsers).
3. Write **`00-feedback.md`** inside `share/` with clean reviewed Markdown only:
   - Active notes only (no removed notes).
   - Edited wording only (no `Originally transcribed as:`).
   - No local machine paths (`/Users/...`, `C:\Users\...`) and no `transcript.md` / `session.json` links.
   - Dedicated `Works well — keep untouched` section at the top (+ brief closing anchor) and `Questions — answer before changing code`.
   - Matching `NOTE # · ID` picture callouts.
4. Copy **only** the active notes' ID-stamped PNGs into `share/` with ordered names (`01a-before.png`, `01a-after.png`, …). Leave `screenshots/` untouched in the working folder for Restore.
5. Quietly copy a 1-line starter prompt to the clipboard as an empty-box submit guard for web composers that disable Send on empty text boxes:
   > `Please read 00-feedback.md and the attached screenshots — list the issues and answer any questions before making changes.`
6. Open `<session>/share/` using the existing native APIs (`NSWorkspace.shared.open` on macOS, `QDesktopServices::openUrl` on Windows/Linux — zero Apple Events / zero new entitlements). Show brief inline confirmation so the user does `Cmd/Ctrl+A` → drag into the browser tool → press Enter (or `Cmd/Ctrl+V` + Enter if empty submit is disabled).

*Note on tight upload caps:* If a web tool caps attachments per message, the user simply drags `00-feedback.md` + the first batch of PNGs, then the remaining PNGs in a follow-up — no batching wizard or app-side limit guessing.

---

## 4. Screenshot-only pointer halo on keyboard / voice Flag

Pointing while speaking resolves *"this"* ambiguity without turning Review into an image editor and without requiring Accessibility permissions.

**Touchpoints:**
- [`Sources/FeedbackRecorderApp/EventRecorder.swift`](../Sources/FeedbackRecorderApp/EventRecorder.swift)
- [`Sources/FeedbackRecorderApp/MenuBarController.swift`](../Sources/FeedbackRecorderApp/MenuBarController.swift)
- [`cross-platform/desktop/src/inputlog.cpp`](../cross-platform/desktop/src/inputlog.cpp) / [`cross-platform/desktop/src/controller.cpp`](../cross-platform/desktop/src/controller.cpp)
- [`Sources/FeedbackCore/ShotRenderer.swift`](../Sources/FeedbackCore/ShotRenderer.swift)
- [`cross-platform/crates/reelbrief-core/src/render.rs`](../cross-platform/crates/reelbrief-core/src/render.rs)

**Behavior:**
- Capture pointer `(x, y)` using plain OS coordinates (`NSEvent.mouseLocation` on macOS, `GetCursorPos` on Windows — no Accessibility permission or new Store capability required) **only** on keyboard Flag (`⌘⇧8` / `Ctrl+Shift+8`) and voice `"flag this"`.
- Explicitly **skip** capturing a pointer halo on pill-button clicks (`FlagSource.button`, where the cursor is parked on ReelBrief's own pill), when the cursor is outside the recorded display/window, and during mobile phone capture.
- Render a wide **open orange ring with no filled center dot** (matching `Theme.flag`; adaptive radius such as `max(28, longEdge / 36)`) on the flagged shot so it points the AI toward the right region without covering small text.
- Document it in `FEEDBACK.md`'s image legend (*"An orange ring marks where the reviewer was pointing when they flagged it"*) and add a 1-line tip in `README.md` / Setup (*"Point at what you mean and press `⌘⇧8` / `Ctrl+Shift+8` or say 'flag this' — ReelBrief marks where you were pointing"*).
- Start **screenshot-only** in v1.3 to keep cross-platform overlay complexity low. Revisit a live ~300ms on-screen ripple only if real users feel unsure whether Flag captured their pointer.

---

## 5. Mac & Windows testing + README demo asset milestone

Once v1.3 is built, run both items together on real macOS and Windows machines (synthetic data only — no private or production data).

### 15-minute synthetic smoke test
Generate one synthetic 5–6 note session containing:
- Two visually similar screens (different notes, different badges/buttons).
- A disappearing confirmation toast (`BEFORE` + `BRIEFLY SHOWN` + `WHOLE SCREEN`).
- A `"Works well"` note placed in the middle of the walkthrough.
- A `Question` asking before changing code.
- One removed note (with its screenshot retained in working `screenshots/`).
- One edited phrase whose original misheard wording must stay out of shared files.

Verify:
- **Zero leakage:** `FEEDBACK.md`, `share/00-feedback.md`, and `share/*.png` contain zero matches for the removed note text/PNG, original misheard wording, `Originally transcribed as`, `transcript.md`, `session.json`, or local user paths.
- **Real web handoff:** Drag everything from `share/` into Lovable, ChatGPT Web, and Claude.ai across Chrome + Safari (macOS) and Chrome + Firefox (Windows). Check empty-box Enter vs. pasting the 1-line starter prompt, `NOTE # · ID` readback, disappearing toast quote accuracy, `"Works well"` preservation, and Question handling.
- **Pointer halo:** Confirm keyboard/voice Flag draws the open orange ring at the pointed control, while pill-button Flag and phone capture omit it.

### 25–30 second captioned looping README demo (create when Mac/Windows testing starts)
Record one crisp captioned looping video/GIF and place it at the top of `README.md` above the Microsoft Store and Mac download links:
- **0–5s:** Disappearing save confirmation toast + layout annoyance + "keep these switches".
- **5–15s:** Press Record, talk naturally for ~8 seconds, point & press Flag once, press Stop.
- **15–22s:** Check Your Notes opens with numbered notes, zoomed before/after toast capture, and the `"Works well"` label.
- **22–30s:** Handoff (`Save & Copy AI Prompt` or drag `share/` into Lovable/Claude) → AI lists issues cleanly and fixes them without breaking the switches.

---

## 6. Explicitly out of scope / deferred

- **PDF export:** Poor format for AI visual reading (several tools silently extract text only and drop embedded screenshots, including partial-page blindness on Base44 and non-visual PDF paths in ChatGPT Projects/consumer tiers).
- **Single-file HTML (inline base64) and ZIP web exports:** HTML is read as raw source text (exploding tokens while blinding vision); ZIP is rejected by Bolt.new, unextracted in Lovable chat preview, counted file-by-file against Gemini's 10-file cap, and not auto-viewed by ChatGPT Vision.
- **Overflow batching wizard:** Avoids guessing unpublished per-tool/per-tier caps; manual two-drop from `share/` handles tight caps with zero UI clutter.
- **Native drag-out pill (`NSDraggingSession` / `QDrag`):** Fails ergonomically over maximized/full-screen browsers, cannot drag partial subsets, and adds cross-platform maintenance (plus Qt Wayland drag quirks) while still needing `share/` as fallback.
- **Browser or installed-app detection / sniffing:** Preserves user privacy and Microsoft Store / Apple notarization trust.
- **Post-review image markup editor:** Live pointer halo + zoomed crops cover common `"this"` ambiguity without turning Review into an image editor.
- **Manual note splitting and merging:** Let the receiving AI organize/group the notes.
- **MCP servers, agent-specific plugins, and cross-session tracking:** Out of scope.
- **Webcam gestures:** Deferred for later.
- **Live on-screen Flag cursor ripple:** Deferred; revisit only if users feel unsure whether Flag captured their pointer.
