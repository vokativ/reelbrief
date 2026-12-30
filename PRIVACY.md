# ReelBrief Privacy Policy

Last updated: 2026-12-30

Published at <https://github.com/vokativ/reelbrief/blob/main/PRIVACY.md>

ReelBrief records your screen and your voice and turns them into written notes with screenshots. It covers the apps for **Windows** (Microsoft Store), **macOS** and **Linux**. The developer is Nemanja Grujicic (Microsoft Store publisher name "Nemanja G").

**The short version: everything stays on your computer. ReelBrief does not upload, send or share anything, and it has no accounts, analytics or telemetry.**

## What ReelBrief records

Only when you press Record (or the shortcut), and only until you press Stop:

- **Your screen**: the screen you chose, or only one app if you pick "Only this app". The ReelBrief recording pill is kept out of the picture.
- **Your microphone**, if the Microphone switch is on. It is used for the spoken notes.
- **Computer sound** (what your speakers play), if the Computer sound switch is on. It is saved in the video but is never turned into text.
- **An Android phone's screen and device log**, only if you pick a phone as the source. ReelBrief reads them over USB or local Wi-Fi through `adb` and `scrcpy` (installed by you, or downloaded optionally inside ReelBrief). Your computer's microphone is used for your voice; the phone's own sound is not recorded.
- **Clicks and app switches** (Windows and macOS, **off by default**): when and where you clicked, which app and window title was in front. If you also turn on "Name the buttons I click", the name of the clicked button. ReelBrief never records what you type, never reads what is inside a text field, and never describes a password field.

## What ReelBrief makes from it

A speech-to-text step runs on your computer (Apple's on-device speech recognition on macOS 26 and later, otherwise whisper.cpp) and ffmpeg reads the video. The result is a folder with `FEEDBACK.md`, screenshots, a transcript and `session.json` / `events.json`. Nothing in that step uses the internet.

## Where it is stored

- **Your save folder**: the brief goes into `<your save folder>/feedback/`. On Windows and Linux the default is `Documents/ReelBrief`; you can change it. On macOS you pick it in Setup.
- **Your videos folder**: when you use Video mode, or keep the video, it goes there (default `Videos/ReelBrief`, `~/Movies/ReelBrief` on macOS).
- **ReelBrief's own data folder**: temporary recordings while a brief is made (they are deleted once the brief is made, unless you keep the video) and your settings, including the folder choices and the last brief's prompt. On Windows this is inside the app's per-user data folder (`%LOCALAPPDATA%`; the Store package keeps it under `%LOCALAPPDATA%\Packages\NemanjaG.ReelBrief_*`).

ReelBrief writes nowhere else. Files are not encrypted by ReelBrief and have the same permissions as any other file in those folders. Whoever can open your Documents folder can read your briefs.

## What leaves your computer

**Nothing.** ReelBrief has no server, no accounts, no ads, no analytics and no crash reporting, and it does not send your recordings, notes, screenshots or settings anywhere. It does not share data with third parties.

The only optional network use is downloading local helper tools or speech models when you click Download:

- **Windows (Microsoft Store version)**: the speech models are inside the package, so desktop recording and notes download nothing. If you choose Phone recording and click Download Android helper in Setup or Connect phone, ReelBrief downloads the pinned `Genymobile/scrcpy` archive (~11 MB, containing `scrcpy` and `adb`) from GitHub Releases and verifies its SHA-256 checksum before unpacking it. No recordings are sent; GitHub's servers receive standard connection details such as your IP address.
- **Linux** downloads the English speech file from Hugging Face when you choose Download in Setup. ReelBrief checks the file before saving it. You can skip this step for Video mode.
- **macOS** can download Whisper speech files from Hugging Face on first use, from Settings, with `--download-model` or during installation from source, and can optionally download the pinned, SHA-256-verified `Genymobile/scrcpy` Android helper (~13–14 MB) from GitHub Releases when you click Download. These downloads send no recordings. Hugging Face, GitHub, and their delivery servers receive connection details such as your IP address.
- The Microsoft Store, Apple and your package manager handle installs and updates under their own policies.

When you paste a brief into an AI assistant, that is your choice and your assistant's policy applies. ReelBrief itself never sends it.

If you use Android phone mode, `adb` and `scrcpy` run on your computer and talk to your phone over USB or local Wi-Fi (adb's local server uses your computer's loopback network). That is separate software with its own licences.

## Permissions

- **Microphone**: Windows shows the microphone privacy setting; macOS asks for permission. Without it ReelBrief records no voice.
- **Screen**: macOS asks for Screen Recording. Windows needs no permission to record the screen.
- **Windows "full trust"**: the Store package declares `runFullTrust` because it is a desktop program that records the screen and runs its bundled tools. It is not used to read anything outside the recording.

## Deleting your data

- Delete the `feedback` folder in your save folder (or any single brief inside it) and any `.mp4` in your videos folder.
- Delete ReelBrief's data folder to remove settings and leftovers. Uninstalling the Windows Store app removes its data folder; your own folders are never touched by an uninstall.
- Delete your phone recordings the same way: they are ordinary files in those folders.
- There is nothing to delete on a server, because there is no server.

## Children

ReelBrief is a developer and productivity tool and collects no information from anyone, including children.

## Changes

If this policy changes, the new text and date will be published at the address above, with the change visible in the repository history.

## Contact

Questions or concerns: open an issue at <https://github.com/vokativ/reelbrief/issues>.
