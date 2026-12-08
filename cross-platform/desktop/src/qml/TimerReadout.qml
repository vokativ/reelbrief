pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// A big condensed timer that never changes size. Every digit sits in a cell as wide as the widest
// digit and the box has a fixed width, so the number can change every second without anything
// next to it moving. Past one hour ("1:23:45", "10:00:00") the glyphs shrink to fit the same box.
Item {
    id: root

    property string text: "00:00"
    property int pixelSize: 28
    property color color: Theme.textOnGraphite
    // Width of the box: "00:00" unless the caller reserves more.
    property real boxWidth: 4 * digitWidth + colonWidth

    readonly property real digitWidth: {
        let w = 0;
        for (let i = 0; i < 10; ++i)
            w = Math.max(w, metrics.advanceWidth(String(i)));
        return Math.ceil(w);
    }
    readonly property real colonWidth: Math.ceil(metrics.advanceWidth(":")) + 1

    width: boxWidth
    height: pixelSize

    Accessible.role: Accessible.StaticText
    Accessible.name: root.text

    FontMetrics {
        id: metrics
        font.family: Theme.displayFamily
        font.weight: Theme.displayWeight
        font.pixelSize: root.pixelSize
    }

    Row {
        id: row
        height: root.height
        transformOrigin: Item.Left
        scale: Math.min(1, root.boxWidth / Math.max(1, row.implicitWidth))

        Repeater {
            model: root.text.length
            delegate: Item {
                id: cell
                required property int index
                readonly property string character: root.text.charAt(cell.index)
                width: cell.character === ":" ? root.colonWidth : root.digitWidth
                height: row.height
                Text {
                    anchors.centerIn: parent
                    text: cell.character
                    color: root.color
                    textFormat: Text.PlainText
                    font.family: Theme.displayFamily
                    font.weight: Theme.displayWeight
                    font.pixelSize: root.pixelSize
                }
            }
        }
    }
}
