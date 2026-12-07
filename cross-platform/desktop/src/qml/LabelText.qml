import QtQuick
import ReelBrief

// A small monospaced uppercase label: the "instrument panel" voice of the app.
Text {
    color: Theme.secondary
    textFormat: Text.PlainText
    font.family: Theme.labelFamily
    font.weight: Theme.labelWeight
    font.letterSpacing: Theme.labelTracking
    font.capitalization: Font.AllUppercase
    font.pixelSize: 10
}
