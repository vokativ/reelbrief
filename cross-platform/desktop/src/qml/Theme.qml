pragma Singleton
import QtQuick
import ReelBrief

// ReelBrief's visual language, the same tokens as Sources/FeedbackRecorderApp/Theme.swift
// (see docs/DESIGN_LESSONS.md):
//  - big, heavy, condensed numbers for the one thing that matters on screen
//  - tiny monospaced uppercase labels for the "instrument panel" captions (SAVE TO, STOP, the privacy line)
//  - everything else (titles, cards, buttons, running text) in the desktop's own UI font, like the Mac app
//  - monochrome base; colour only where it means something
QtObject {
    // Colours with a meaning. The Mac app draws these roles with the system colours (Color.red / .orange /
    // .green / accent), which are brighter than the plain sRGB numbers in Theme.swift. The pill is always dark,
    // so it uses the dark variants (#FF453A, #FF9F0A, #30D158, #0A84FF) in light and dark mode alike; `screen`
    // keeps the Theme.swift value.
    readonly property color rec: "#FF453A"      // recording / live: the only red
    readonly property color flag: "#FF9F0A"     // a flagged moment
    readonly property color ready: "#30D158"    // a finished brief
    readonly property color voice: "#0A84FF"    // speech (also the macOS switch / accent blue)
    readonly property color screen: Qt.rgba(0.62, 0.42, 1.00, 1)  // screen changes / screenshots

    // The same roles on the panel, which follows light and dark like the Mac popover: the system colour of
    // the current appearance. Use these on `base`; they are never darkened by laying them over grey at low
    // opacity (that is what reads as brown) - tints below use the Mac's opacities.
    readonly property color accent: dark ? "#0A84FF" : "#007AFF"
    readonly property color orange: dark ? "#FF9F0A" : "#FF9500"
    readonly property color red: dark ? "#FF453A" : "#FF3B30"
    readonly property color green: dark ? "#30D158" : "#34C759"
    // The yellow folder of the "Save to" row (Glyph.folder in Theme.swift).
    readonly property color folder: Qt.rgba(0.95, 0.75, 0.20, 1)

    // The recording pill and the record key are always dark, matte objects, in light and dark mode alike.
    readonly property color graphite: Qt.rgba(0.11, 0.11, 0.12, 1)
    readonly property color graphiteRaised: Qt.rgba(0.19, 0.19, 0.21, 1)

    // Type. Display: Barlow Condensed ExtraBold with fixed-width digits (see TimerReadout).
    // Label: JetBrains Mono semibold, uppercase, tracked out. Both are embedded in the binary.
    readonly property string displayFamily: "Barlow Condensed"
    readonly property int displayWeight: Font.ExtraBold
    readonly property string labelFamily: "JetBrains Mono"
    readonly property int labelWeight: Font.DemiBold
    readonly property real labelTracking: 0.9
    // Running text follows the desktop's UI font (Segoe UI on Windows).
    readonly property string bodyFamily: Desktop.bodyFamily

    // Light/dark surfaces for the panel (the pill ignores these): NSColor.windowBackgroundColor and the
    // label colours (primary 85%, secondary 50% / 55%) of the Mac.
    readonly property bool dark: Desktop.dark
    readonly property color ink: dark ? Qt.rgba(1, 1, 1, 0.85) : Qt.rgba(0, 0, 0, 0.85)
    readonly property color base: dark ? "#2B2B2B" : "#ECECEC"
    readonly property color secondary: Qt.alpha(ink, dark ? 0.55 : 0.5)
    readonly property color hairline: Qt.alpha(ink, 0.12)
    readonly property color faint: Qt.alpha(ink, 0.05)
    // White on the graphite objects, at the opacities the Mac app uses.
    readonly property color textOnGraphite: "#FFFFFF"
    readonly property color textOnGraphiteDim: Qt.rgba(1, 1, 1, 0.55)
}
