pragma Singleton
import QtQuick
import ReelBrief

// ReelBrief's visual language, the same tokens as Sources/FeedbackRecorderApp/Theme.swift
// (see docs/DESIGN_LESSONS.md):
//  - big, heavy, condensed numbers for the one thing that matters on screen
//  - tiny monospaced uppercase labels for everything else ("instrument panel")
//  - monochrome base; colour only where it means something
QtObject {
    // Colours with a meaning
    readonly property color rec: Qt.rgba(1.00, 0.23, 0.19, 1)     // recording / live: the only red
    readonly property color flag: Qt.rgba(1.00, 0.58, 0.00, 1)    // a flagged moment
    readonly property color ready: Qt.rgba(0.20, 0.78, 0.35, 1)   // a finished brief
    readonly property color voice: Qt.rgba(0.25, 0.55, 1.00, 1)   // speech
    readonly property color screen: Qt.rgba(0.62, 0.42, 1.00, 1)  // screen changes / screenshots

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
    // Running text follows the desktop's UI font.
    readonly property string bodyFamily: Desktop.bodyFamily

    // Light/dark surfaces for the panel (the pill ignores these).
    readonly property bool dark: Desktop.dark
    readonly property color ink: dark ? "#F2F2F7" : "#1C1C1E"
    readonly property color base: dark ? "#1C1C1E" : "#F2F2F7"
    readonly property color secondary: Qt.alpha(ink, 0.55)
    readonly property color hairline: Qt.alpha(ink, 0.14)
    readonly property color faint: Qt.alpha(ink, 0.05)
    // White on the graphite objects, at the opacities the Mac app uses.
    readonly property color textOnGraphite: "#FFFFFF"
    readonly property color textOnGraphiteDim: Qt.rgba(1, 1, 1, 0.55)
}
