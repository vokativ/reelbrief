# Microsoft Store submission sheet: ReelBrief 1.1.0

Everything Partner Center asks for, in the order of the submission pages, ready to paste. Product: **ReelBrief**, Store ID `9N6X3ZPKLD3Q`, identity `NemanjaG.ReelBrief`, publisher display name `Nemanja G` (Individual developer account, Singapore). Package build and identity details: [SIGNING_AND_DISTRIBUTION.md](SIGNING_AND_DISTRIBUTION.md) §2. The name reservation lapses on **2027-03-10**.

Limits below come from Microsoft Learn ([Store listing](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msix/add-and-edit-store-listing-info), [screenshots and images](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msix/screenshots-and-images), [support info](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msix/support-info)) as read on 2026-12-10. Limits marked *(check)* were not on those pages: confirm them in the Partner Center form. Items marked **CONFIRM** are answers only you can give.

---

## 1. Pricing and availability

| Field | Value |
| :--- | :--- |
| Markets | All markets (leave the default selection) |
| Visibility | Public, discoverable in the Store |
| Price | **Free**. No trial, no in-app purchases, no subscriptions |
| Schedule | Publish as soon as certification passes |
| Free-trial / sale / Store-managed offers | None |

## 2. Properties

| Field | Value |
| :--- | :--- |
| Category | **Developer tools** |
| Secondary category (optional) | **Productivity** |
| Why | The audience is people who report bugs to developers or to an AI coding assistant, and the output is a developer-readable folder (`FEEDBACK.md`, screenshots). "Productivity" would be the fallback if "Developer tools" is rejected; Photo & video is a worse fit because the video is a by-product. |
| Accesses, collects or transmits personal information? | The microphone capability makes Partner Center set this to **Yes** automatically. A privacy policy URL is then required (below). Answer truthfully: the app records your own voice and screen locally and sends nothing. |
| Privacy policy URL | `https://github.com/vokativ/reelbrief/blob/main/PRIVACY.md` (public on branch `main`: **merge the branch before submitting** or the link 404s) |
| Website | `https://github.com/vokativ/reelbrief` |
| Support contact info | `https://github.com/vokativ/reelbrief/issues` |
| Phone / address | Optional for individuals; not shown to customers (regulatory use only) |
| Display mode / Game settings | Nothing (not a game) |
| Product declarations | Leave all unchecked. Not Xbox, not a game, no accessibility claims, no Windows-Hello/PC-gaming items. The app does not modify other apps' behaviour. |
| System requirements | Minimum: Windows 10 version 2004 (build 19041) or later, x64. Hardware: **Microphone** (recommended, not required: without it there is no voice and no transcript). Do not mark Touch, Keyboard or Mouse as required unless you want them. |

Additional system requirements text (max 11 items, 200 characters each):

- Minimum: Windows 10 version 2004 or later (x64)
- Minimum: Free disk space for recordings (the package size is not measured yet: check the .msix size and state it)
- Recommended: A microphone, to speak your notes
- Recommended: Windows 11
- Optional: Android phone with USB debugging, plus scrcpy and adb installed (phone mode only)

## 3. Age rating (IARC questionnaire)

Category to pick: **All other app types** (utility, productivity, reference, news, or other). Suggested answers, each of which you must **CONFIRM** against the questionnaire as shown:

| Question | Answer |
| :--- | :--- |
| Violence, blood, fear, sexual content, nudity, profanity, drugs, alcohol, tobacco, gambling | No to all |
| Users can interact or share user-generated content with each other | **No**: ReelBrief has no online features; recordings stay on the computer |
| Shares the user's location with others | No |
| Allows unrestricted internet access / a web browser | No |
| Digital purchases or in-app currency | No |
| Collects personal information / is directed to children | No / No (it collects nothing; see PRIVACY.md) |
| Ads | No |

Expected result: lowest rating (3+ / Everyone / equivalents).

## 4. Packages

Upload `dist\ReelBrief-1.1.0.0-x64.msix` (built with `-Store`, see the checklist). Device family: Windows 10/11 Desktop. Leave "Allow package to install on S Mode" off unless Partner Center forces a choice: the app runs bundled `.exe` tools, which S mode does not allow. No Xbox, no HoloLens, no Surface Hub.

## 5. Store listing (English, en-us)

### Product name

```
ReelBrief
```

### Short description (limit 1000; ~270 shown)

```
Talk through what you see on screen. ReelBrief writes it up as numbered notes with before/after screenshots, ready for a developer or your AI assistant. Free, and everything stays on your PC.
```

### Description (limit 10,000 characters, plain text, no URLs or HTML)

```
Show and tell for your screen. Private and free on your computer.

Hit record. Click through your app and say what's wrong. Stop.

ReelBrief writes it up: one numbered note per thing you said, each with the screenshots that show it. Hand the folder to a developer, or paste one prompt into your AI assistant.

No typing. No manual screenshots. No uploads. No API fees.

HOW IT WORKS
1. Talk. Press Ctrl+Shift+9 and talk through what you see.
2. Flag. Something's wrong? Press Ctrl+Shift+8, or say "flag this".
3. Stop. Press Ctrl+Shift+9 again. ReelBrief makes your notes.
4. Paste. Check the notes, then copy the AI prompt and paste it into your assistant.

WHO IT IS FOR
Testers, designers, product people and developers who want to report a bug, a design problem or an idea without writing it all down. A video makes the other person watch all of it and write down what you meant. ReelBrief gives them a minute of reading instead: numbered notes in order, your words written out, and a picture for each.

SHORT-LIVED THINGS ARE CAUGHT
When a popup opens, a toast flashes or a layout shifts, ReelBrief saves the frame before and after, zoomed in on the change, plus a whole-screen view with the change outlined.

PRIVATE BY DESIGN
Your screen, your voice and your computer's sound are recorded and processed on your PC. Nothing is uploaded. There are no accounts, no ads, no analytics and no API fees. The speech model is included in the app, so there is nothing else to install for a voice brief. Temporary videos are deleted unless you choose to keep them.

WHAT YOU GET
Each brief is a folder on your PC: FEEDBACK.md (instructions for the AI, a notes-at-a-glance table, then one section per note), a screenshots folder, the full timestamped transcript, and structured data files. Pick Brief, Brief + Video, or Video (a plain screen recorder).

ON WINDOWS
- Records your chosen screen, your microphone and your computer's sound as separate tracks
- "Only this app" keeps other windows and notifications out of the recording
- Global shortcuts that work in any app, plus a small recording pill that stays out of the video
- Check Your Notes window: delete noise, fix words, optionally sort notes into Bug, Idea, Question or Works well
- Optional click logging (off by default) records where and when you clicked and which window was in front, so an assistant can repeat your steps. It never records typing or reads text fields
- Android phone mode: record your phone's screen over USB with its device log and your voice lined up in one brief (needs scrcpy and adb, installed separately)
- Sound cues and "Brief Ready" notifications
- Command line: start, flag and stop recordings from scripts

ReelBrief is open source (Apache 2.0). It is also available for macOS and Linux.
```

(≈2,500 characters; well inside the limit.)

### What's new in this version (limit 1500)

First submission: Partner Center says to leave this blank for a first release. If you want text anyway (only if the field accepts it), use:

```
First release on the Microsoft Store: built-in screen, microphone and computer sound recording; global shortcuts and flags; "Only this app"; Check Your Notes; Android phone mode with device logs; optional click logging.
```

### Product features (max 20, each ≤200 characters; do not add bullets)

```
Numbered notes from your voice, one per thought, with the screenshots that show each one
Before/after screenshots of popups, toasts and layout shifts, zoomed in on the change
Flag a moment with Ctrl+Shift+8, a button or by saying "flag this"
Start and stop anywhere with Ctrl+Shift+9
Records your screen, microphone and computer sound as separate tracks
Record one app only, so other windows and notifications stay out
Check Your Notes window to delete noise, fix words and tag Bug, Idea, Question or Works well
One-click AI prompt that tells your assistant to look at the pictures and ask before changing code
Brief, Brief + Video or Video-only modes
Android phone mode: phone screen, device log and your voice on one timeline
Optional click logging (off by default) so an assistant can repeat your steps
Works offline: speech recognition runs on your PC, with the speech model included
No account, no ads, no analytics, no uploads, no API fees
Open source under the Apache 2.0 license
```

(14 items.)

### Search terms (keywords)

Partner Center allows up to 7 terms, ~30 characters each *(check)*:

```
screen recorder
voice notes
bug report
feedback
screenshot
transcription
offline
```

### Additional assets

| Asset | Plan |
| :--- | :--- |
| 1:1 App tile icon 300 x 300 | Upload (from `Resources\AppIcon.png`, PNG, 300 x 300). Recommended: otherwise the Store uses the package image. |
| Poster art 2:3, box art 1:1 | Skip (they apply to games). |
| 16:9 Super hero art 1920 x 1080 | Skip; optional, no UI and no text allowed in it. |
| Trailer | Skip. |

### Copyright and trademark info

```
© 2026 Nemanja Grujicic
```

Matches `NOTICE` ("Copyright 2026 Nemanja Grujicic"). Limit 200 characters *(check)*. The publisher display name `Nemanja G` is separate and unchanged.

### Additional license terms

Leave blank (the Standard Application License Terms apply) or paste `Apache License 2.0, see https://github.com/vokativ/reelbrief/blob/main/LICENSE`. Blank is simpler: the Apache 2.0 text already ships in the package under `licenses\`.

### Screenshots (Desktop, PNG, 1366 x 768 or larger, 4K supported, max 50 MB each; min 1, max 10; caption ≤200 characters)

Capture on Windows 11 at 1920 x 1080 (or larger, same 16:9 ratio), light mode, no personal data on screen, Windows taskbar visible. Keep the important part in the top two-thirds; no added logos or marketing text. Real captures only. Do not use the offscreen renders from `--screenshot` as the only images. Names: `store-01-*.png`.

| # | App state to capture | Caption |
| :-: | :--- | :--- |
| 1 | The panel opened from the tray, idle, Brief mode selected, both Microphone and Computer sound switches on | Pick a mode and press Record, or use Ctrl+Shift+9 |
| 2 | The recording pill at the bottom of a real app window being demonstrated (for example a settings screen with a visible problem), timer running, 2 flags | Talk and flag moments while you click through |
| 3 | The panel while recording (REC state, mode locked) | Recording: the panel shows the timer and flags |
| 4 | The Check Your Notes window right after a recording, several notes visible, one note's screenshot shown | Check your notes before you share them |
| 5 | `FEEDBACK.md` of a finished brief opened in an editor (VS Code or Notepad), showing the "notes at a glance" table and the first note | One numbered note per thing you said |
| 6 | The `screenshots` folder in File Explorer (large icons), showing `01a-before.png` / `01a-after.png` / `01a-context.png` | Each note comes with before and after screenshots |
| 7 | One before/after pair opened side by side (an image viewer) showing a small UI change zoomed in | Changes are zoomed in and outlined |
| 8 | Setup window: microphone check ticked, save folder shown | Setup: permissions, modes and where briefs go |
| 9 | Settings window, Advanced section with the click-logging switch visible but off | Optional click logging, off by default |
| 10 | The panel's source picker open, showing a screen and an Android phone | Record a screen, one app or an Android phone |

Use a throw-away demo app or a staged dummy project; do not show real customers, tokens or file paths with your user name. Use the same demo content across shots 2, 4, 5, 6 and 7 so they tell one story. 5 to 8 shots is the recommended count; 1 is the minimum.

---

## 6. Submission options

### Notes for certification (limit 2000 characters *(check)*)

```
ReelBrief is a free desktop screen and voice recorder that turns a recording into written notes with screenshots. No account or sign-in is needed. It makes no network connections: everything runs on this PC and the speech model is bundled in the package.

To test:
1. Install and open ReelBrief from the Start menu. A tray icon appears and the panel opens. If asked, allow microphone access (Settings > Privacy > Microphone).
2. Press Record in the panel, or press Ctrl+Shift+9. A small recording pill appears at the bottom of the screen.
3. Speak a sentence or two, for example "The save button does nothing". Open any app window and click around.
4. Press Ctrl+Shift+8 once to flag a moment.
5. Press Ctrl+Shift+9 again (or Stop) to end. Notes are made in a few seconds (up to about a minute on slow machines). A "Brief Ready" notification and the Check Your Notes window appear.
6. The brief is in Documents\ReelBrief\feedback\latest\ (FEEDBACK.md, screenshots, transcript).
Without a microphone, turn off the Microphone switch in the panel: the screen is still recorded but no notes are made from voice (use Video mode).

Android phone mode is optional and needs a phone with USB debugging plus scrcpy and adb installed separately. Not required to test.

Restricted capability runFullTrust: see the justification field. The microphone capability is used only to record the user's own voice commentary after they press Record.
```

### Restricted capability justification (`runFullTrust`)

```
ReelBrief is a Win32 (C++/Qt) desktop program, not a UWP app, so it must run with full trust (runFullTrust) to work. It uses Desktop Duplication and Media Foundation to record the screen the user chooses, WASAPI to record the microphone and the computer's sound, global hotkeys (RegisterHotKey) so the user can start, flag and stop a recording from any app, and optional low-level mouse and UI Automation hooks for a click log that is off by default. After a recording it starts its own bundled console tools (reelbrief-cli.exe, ffmpeg.exe, ffprobe.exe and whisper-cli.exe, all in the package) to make the notes, and, only if the user chooses phone mode, adb and scrcpy that the user installed. None of this can run inside an AppContainer. All processing is local; nothing is uploaded. Recordings are written only to folders the user chooses and to the app's own data folder.
```

(≈1,000 characters; limit for this field is not stated on the pages I read *(check)*.)

---

## 7. Checklist

Before building:

1. Merge `feature/windows-app` into `main` so the privacy policy URL resolves, then verify `https://github.com/vokativ/reelbrief/blob/main/PRIVACY.md` opens in a private browser window.
2. Capture the screenshots (section 5) from the installed or built app, and the 300 x 300 tile icon.

Build and test (PowerShell, from the repo):

```powershell
cd cross-platform
.\packaging\windows\build-msix.ps1 -DesktopStage desktop\stage -ToolsDir target\bundled-tools -Store
# output: dist\ReelBrief-1.1.0.0-x64.msix
```

(Stage first as in SIGNING_AND_DISTRIBUTION.md §2 step 3: `stage-windows.ps1`, `fetch-tools.ps1`. Or use the CI artifact `reelbrief-windows-x64` and the checks in "Windows Release Checks".)

3. Check identity: `Name NemanjaG.ReelBrief`, `Publisher CN=AE09B92B-C43C-409D-9D9D-39C7180403EF`, `Version 1.1.0.0`. Record `Get-FileHash` SHA-256.
4. Run the Windows App Certification Kit (WACK) on the built `.msix`, on a clean Windows machine: *Validate Store App* in the Kit, fix any failure, keep the report. WACK validates an installed package, so install it first with a dev-signed build (SIGNING_AND_DISTRIBUTION.md, "Local test install") (check).
5. In Partner Center open **ReelBrief → Start your submission**:
   1. **Pricing and availability**: section 1.
   2. **Properties**: section 2 (category, privacy policy URL, support info, system requirements).
   3. **Age ratings**: section 3.
   4. **Packages**: drag in the `.msix`, wait for validation to pass. Fix identity errors by comparing with the table in SIGNING_AND_DISTRIBUTION.md.
   5. **Store listings → English**: sections 5 (description, features, keywords, screenshots, tile icon, copyright).
   6. **Submission options**: certification notes and `runFullTrust` justification (section 6), publish-on-approval.
6. **Submit to the Store**. Certification usually takes up to a few business days.
7. After it is published, on a test PC install it from the Store and check:

```powershell
Get-AppxPackage -Name NemanjaG.ReelBrief | Select-Object Name, Version, SignatureKind   # Version 1.1.0.0, SignatureKind Store
```

8. Then run the "Notes for certification" steps once on that installed copy and check the brief folder opens.
9. Update README's Install section: replace "the Microsoft Store, *coming*" with the Store link.

## 8. Open questions for the owner

- Confirm the age-rating answers (section 3) and the data-collection answer (section 2).
- Whether to publish on approval at once or after a manual step.
- Confirm "Developer tools" as the primary category.
- Check the items marked *(check)*: keyword and notes limits, installed size, the Windows data folder path in PRIVACY.md, and which model downloads Linux starts by itself.

## 9. WACK results (Windows App Certification Kit)

First run on `ReelBrief-1.1.0.0-x64.msix` found three problems, fixed in the package: two `Application` entries (now one; only the `reelbrief-cli` execution alias remains, because the schema allows one alias extension per application), two scale-400 tile images over 204,800 bytes (omitted; `build-msix.ps1` now fails on any such file), and no DPI declaration (the exe now embeds a manifest with per-monitor DPI awareness).

"Blocked executables" still lists process-launch API references and strings such as `cmd`/`reg` in Qt, FFmpeg, whisper and D3D DLLs. It is an optional Desktop Bridge test, informational only, and Microsoft's guidance is to ignore it when the flagged files are part of the app. If certification raises it, paste this into the notes (≈330 characters, check the 2000 limit):

```
The Windows App Certification Kit "Blocked executables" test is optional for Desktop Bridge apps. Its findings are in the bundled Qt, FFmpeg and whisper libraries. ReelBrief only starts its own bundled reelbrief-cli.exe, ffmpeg.exe, ffprobe.exe and whisper-cli.exe, and, in the optional phone mode, the adb and scrcpy the user installed.
```
