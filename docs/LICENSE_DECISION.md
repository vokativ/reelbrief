# License decision (research notes)

Status: **decided: Apache-2.0** (applied on this branch). Kept below for the reasoning. Before this change the repo was MIT.

Goal as stated: free app, no revenue plan, publish to help people and build the author's name.

## Facts about this repo that constrain the choice

| Fact | Consequence |
|---|---|
| Sole copyright holder (Nemanja Grujicic; the other commits are `OMP Agent`, AI-assisted). No outside contributors yet. | Free to relicense **now**. Once outside PRs land under MIT/Apache/GPL, relicensing needs each contributor's consent (or a CLA). Decide before the repo is promoted. |
| Swift app (`Package.swift`) has no third-party packages, only Apple frameworks. | No inbound license constraint on the macOS app. |
| Rust workspace deps: `clap`, `chrono`, `image`, `serde`, `serde_json`, `sha2`, `thiserror`, `junction`. | All MIT or MIT/Apache-2.0. Compatible with every option below (Apache-2.0 is compatible with GPLv3, not GPLv2). |
| Qt 6 Widgets/Quick (`cross-platform/desktop/CMakeLists.txt`). | Qt is LGPLv3/GPLv3/commercial. Dynamically linked Qt is fine under any option. If the Windows MSIX bundles Qt, ship the LGPL notice and keep Qt as replaceable DLLs. Same obligation under MIT, Apache or GPL. |
| `ffmpeg`, `scrcpy`, `adb`, `whisper-cli` are installed by the user / listed as package dependencies and run as separate processes. | No linking, so no copyleft contagion in either direction. If you ever **bundle** ffmpeg (AppImage, MSIX), you must comply with ffmpeg's own LGPL/GPL terms regardless of your license. |
| Bundled fonts: Barlow Condensed, JetBrains Mono (SIL OFL 1.1). | Redistributable inside MIT, Apache and GPL apps; keep the OFL text (already in `assets/fonts/`). |
| macOS ships Developer ID + notarization, **not** the Mac App Store (`docs/SIGNING_AND_DISTRIBUTION.md`). Windows ships via Microsoft Store (MSIX); Linux via AppImage/deb/rpm/AUR. | The classic GPL-vs-App-Store conflict does not block you today. It would if you ever wanted the Mac App Store (sandbox already blocks it technically). |

## Options

### MIT (current)
Pros
- Shortest, best-known; zero friction for individuals and companies.
- Works with every store and any future packaging.
- Maximizes spread: anyone can embed `FeedbackCore` or the Rust crates.

Cons
- No patent grant.
- Anyone may fork, rebrand and sell it closed-source; you get no obligation back.
- Attribution only requires keeping the notice in the source/license file, so it is weak for "get my name out there".

### Apache-2.0
Pros
- Everything MIT gives, plus an explicit **patent grant** with retaliation if a user sues over patents.
- Explicitly **does not grant trademark rights**, which protects the "ReelBrief" name.
- `NOTICE` file propagates attribution to derivative works, so it helps the name goal more than MIT.
- Contributions are licensed in under the same terms incl. patents (inbound = outbound), so no CLA needed for most cases.
- Rust convention is `MIT OR Apache-2.0`, matching the Cargo side.

Cons
- Longer and a little heavier to comply with (NOTICE, state changes).
- Not compatible with GPLv2-only code (fine with GPLv3). Irrelevant here today.
- Same "can be forked closed" weakness as MIT.

### GPL-3.0
Pros
- Strong copyleft: anyone distributing a fork or derivative must publish source under GPL. Stops a closed rebrand.
- Matches your stated bias; has a good reputation in the FOSS community.
- Patent grant included. GPLv3 §7 allows trademark terms.
- As sole copyright holder you can still **dual-license** later (e.g. sell a commercial license) if you collect CLAs.

Cons
- **Mac App Store**: GPL is widely considered incompatible with App Store terms (VLC for iOS was pulled in 2011 after a GPL complaint; FSF blog: https://fsf.org/blogs/licensing/vlc-enforcement). You can still ship the **copyright holder's own** build, but any third-party GPL contributor can object. Not blocking today since you use Developer ID.
- **Microsoft Store**: [INFERENCE] not an equivalent known blocker, but I did not verify its current policy. Check before committing if the Store is the only Windows channel.
- Companies and some employers ban GPL/AGPL. For a developer/QA/product feedback tool whose target users are teams, this narrows adoption.
- Libraries (`FeedbackCore`, `reelbrief-core`) become unusable in non-GPL projects, which limits reuse and visibility.
- Embedding Apple frameworks and Qt is fine, but any future proprietary SDK would be a problem.

### Others worth a line
- **AGPL-3.0**: the network clause targets hosted services; this is a local desktop app. All of GPL's costs, little extra benefit.
- **MPL-2.0**: file-level copyleft. Modified files stay open, but it can be combined with closed code. Store-compatible. A reasonable middle ground, but less familiar to contributors.
- **Source-available (PolyForm Noncommercial, BSL)**: stops resale, but is **not open source**, so no OSI or distro packaging and a weaker goodwill story.

## What a license does NOT do
- It does not protect the name. Use a short trademark notice in the README ("ReelBrief is a trademark of …; forks must rename") under any option. Apache-2.0 and GPLv3 §7 allow this cleanly.
- It does not give you credit by itself. Credit comes from the README, the About box, release notes and the NOTICE/copyright lines. Keep the copyright line "Nemanja Grujicic" in every file header (SPDX) so it survives forks.
- It cannot be revoked for versions already released. If you start permissive and later want copyleft or commercial, old releases stay permissive; new releases can change as long as you hold the copyright.

## Recommendation

**Apache-2.0** for the whole repo (or `MIT OR Apache-2.0` for the Rust crates if you want ecosystem parity).

Reasoning: the goal is reach and reputation, and there is no revenue to defend. The realistic risks are (a) adoption friction and distribution constraints, which hit GPL, and (b) a closed-source clone, which is low probability for a niche local tool and which a trademark notice partly handles. Apache adds the patent grant and the NOTICE attribution that MIT lacks.

**Choose GPL-3.0 instead if** your priority is "forks must stay open" over "anyone can use it", and you accept: no Mac App Store, some corporate users opting out, and the unverified Microsoft Store point. If you pick GPL, add a CLA or DCO policy now so you keep the option to relicense or dual-license later.

## Files to touch if switching
- `LICENSE` (+ `NOTICE` for Apache)
- `README.md` license section (line 166-168)
- `cross-platform/Cargo.toml:12` (`license = "MIT"`) and `cross-platform/crates/reelbrief-cli/Cargo.toml:41`
- `cross-platform/packaging/linux/PKGBUILD:8` (`license=('MIT')`), `reelbrief.spec:6` (`License: MIT`), `com.reelbrief.app.metainfo.xml:8` (`<project_license>`)
- Optional: SPDX headers (`// SPDX-License-Identifier: Apache-2.0`) in sources

## Follow-ups (after the macOS notarization is done)

Applied on this branch already: `LICENSE`, `NOTICE`, license fields, `NSHumanReadableCopyright`, and LICENSE/NOTICE shipped in the macOS bundle, AppImage, MSIX staging, deb, rpm, AUR and CMake install.

To do later:
1. **"About ReelBrief" in the app.** Show version, "Copyright © 2026 Nemanja Grujicic", "Apache License 2.0", a link to the repo, and a button that opens the bundled `LICENSE` / `NOTICE`.
   - macOS: new item in the menu-bar menu (`Sources/FeedbackRecorderApp/MenuBarController.swift`, near the "How it Works & Setup..." item at line ~293). `NSApp.orderFrontStandardAboutPanel(options:)` reads the new Info.plist copyright; credits can carry the license line. The app is `LSUIElement`, so activate the app first.
   - Linux/Windows Qt tray: new action in `cross-platform/desktop/src/tray.cpp` (menu at line ~41), plus a small QML dialog. `REELBRIEF_VERSION` is already a compile definition.
   - Possibly an "about" folder or page in `docs/` for the same text.
2. **Re-notarize.** The bundle contents changed (Info.plist, `Contents/Resources/LICENSE` + `NOTICE`), so any build notarized before this branch lands is a different artifact. Merge this branch before cutting the notarized release, or rebuild after.
3. **Qt LGPL texts for Windows.** If the MSIX bundles Qt DLLs, ship Qt's LGPL text next to them and keep Qt as replaceable DLLs. The `NOTICE` line does not replace this.
4. **Verify packaging builds.** The deb, rpm, AppImage and MSIX asset paths for LICENSE/NOTICE were not built locally; confirm in CI.
5. **SPDX headers** (`SPDX-License-Identifier: Apache-2.0` plus the copyright line) in source files, optional.
6. **Contributions.** Before accepting outside PRs, add a short CONTRIBUTING note (Apache-2.0 inbound = outbound, optionally DCO sign-off).
