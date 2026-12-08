import QtQuick
import ReelBrief

// A key such as "Ctrl", "⇧" or "8" on the dark pill: rounded, lighter fill, darker bottom edge.
// `lit` turns it orange and presses it down 1.5 px; the item's own size never changes.
Item {
    id: cap

    property string text
    property bool lit: false

    implicitWidth: Math.max(25, label.implicitWidth + 12)
    implicitHeight: 22
    width: implicitWidth
    height: implicitHeight

    Accessible.ignored: true

    Rectangle {
        // The darker edge under the key.
        y: cap.lit ? 0.5 : 2
        width: cap.width
        height: cap.height
        radius: 5
        color: Qt.rgba(0, 0, 0, 0.5)
    }
    Rectangle {
        id: face
        y: cap.lit && !Desktop.reducedMotion ? 1.5 : 0
        width: cap.width
        height: cap.height
        radius: 5
        // Opaque equivalents of white at 13% / 28% on graphite, so the edge underneath does not show through.
        color: cap.lit ? Theme.flag : Qt.tint(Theme.graphite, Qt.rgba(1, 1, 1, 0.13))
        border.width: 1
        border.color: cap.lit ? Theme.flag : Qt.tint(Theme.graphite, Qt.rgba(1, 1, 1, 0.28))
        Behavior on y { enabled: !Desktop.reducedMotion; NumberAnimation { duration: 120; easing.type: Easing.OutQuad } }

        Text {
            id: label
            anchors.centerIn: parent
            text: cap.text
            textFormat: Text.PlainText
            color: cap.lit ? Theme.graphite : Theme.textOnGraphite
            font.family: Theme.labelFamily
            font.weight: Theme.labelWeight
            // Symbols such as the shift arrow are drawn small in monospaced fonts.
            font.pixelSize: /^[A-Za-z0-9]/.test(cap.text) ? 12 : 15
        }
    }
}
