import QtQuick
import QtQuick.Shapes
import ReelBrief

// One of the two sound sources (Microphone, Computer sound), drawn like the Mac's audio chip: a capsule with a
// small icon and the name. On = the accent colour on a light accent fill, off = grey, `warning` = orange (the
// microphone cannot be used). Locked (while recording): the state stays readable and the chip fades so it does
// not look clickable. Space/Enter toggles when focused. The item itself keeps its size; the chip sits inside it.
Item {
    id: sw

    property string title
    property bool checked: false
    property bool locked: false
    property bool warning: false
    // "mic" or "speaker".
    property string icon: "mic"
    property color tint: Theme.accent
    signal toggled()

    implicitHeight: 22
    opacity: locked ? (checked ? 0.75 : 0.35) : 1

    readonly property color foreground: warning ? Theme.orange : (checked ? tint : Theme.secondary)
    readonly property color fill: warning ? Qt.alpha(Theme.orange, 0.16)
                                          : (checked ? Qt.alpha(tint, 0.14) : Theme.faint)
    // The chip as it looks over the panel: the "!" is cut out of the warning triangle with it.
    readonly property color cutout: Qt.tint(Theme.base, fill)

    activeFocusOnTab: !locked
    Keys.onSpacePressed: if (!sw.locked) sw.toggled()
    Keys.onReturnPressed: if (!sw.locked) sw.toggled()
    Rectangle {
        anchors { fill: chip; margins: -2 }
        radius: height / 2
        color: "transparent"
        border.width: 2
        border.color: Qt.alpha(Theme.ink, 0.6)
        visible: sw.activeFocus
    }

    Accessible.role: Accessible.CheckBox
    Accessible.name: sw.title
    Accessible.checked: sw.checked
    Accessible.onToggleAction: if (!sw.locked) sw.toggled()
    Accessible.onPressAction: if (!sw.locked) sw.toggled()

    Rectangle {
        id: chip
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(sw.width, glyph.width + 3 + label.implicitWidth + 16)
        height: 22
        radius: 11
        color: sw.fill

        // The icon: a microphone or a speaker, crossed out while off, a warning triangle when it cannot be used.
        Item {
            id: glyph
            x: 8
            anchors.verticalCenter: parent.verticalCenter
            width: 12; height: 12
            readonly property bool off: !sw.checked && !sw.warning

            Shape {
                visible: sw.warning
                antialiasing: true
                ShapePath {
                    fillColor: sw.foreground
                    strokeColor: sw.foreground
                    strokeWidth: 1.4
                    joinStyle: ShapePath.RoundJoin
                    PathSvg { path: "M6 1.4 L11 10.4 L1 10.4 Z" }
                }
                ShapePath {
                    fillColor: "transparent"
                    strokeColor: sw.cutout
                    strokeWidth: 1.2
                    capStyle: ShapePath.RoundCap
                    PathSvg { path: "M6 4.6 L6 7.2" }
                }
                ShapePath {
                    fillColor: sw.cutout
                    strokeColor: "transparent"
                    PathSvg { path: "M5.4 8.4 L6.6 8.4 L6.6 9.6 L5.4 9.6 Z" }
                }
            }
            Shape {
                visible: !sw.warning && sw.icon === "mic"
                antialiasing: true
                ShapePath {
                    fillColor: sw.foreground
                    strokeColor: "transparent"
                    PathSvg { path: "M4 3 A2 2 0 0 1 8 3 L8 6 A2 2 0 0 1 4 6 Z" }
                }
                ShapePath {
                    fillColor: "transparent"
                    strokeColor: sw.foreground
                    strokeWidth: 1.2
                    capStyle: ShapePath.RoundCap
                    PathSvg { path: "M2.3 5.6 Q2.3 9 6 9 Q9.7 9 9.7 5.6 M6 9 L6 11.2" }
                }
            }
            Shape {
                visible: !sw.warning && sw.icon === "speaker"
                antialiasing: true
                ShapePath {
                    fillColor: sw.foreground
                    strokeColor: "transparent"
                    PathSvg { path: "M0.6 4.4 L3 4.4 L5.8 2 L5.8 10 L3 7.6 L0.6 7.6 Z" }
                }
                ShapePath {
                    fillColor: "transparent"
                    strokeColor: glyph.off ? "transparent" : sw.foreground
                    strokeWidth: 1.1
                    capStyle: ShapePath.RoundCap
                    PathSvg { path: "M7.4 4.4 Q8.6 6 7.4 7.6 M8.9 2.9 Q11.3 6 8.9 9.1" }
                }
            }
            // Crossed out while off.
            Shape {
                visible: glyph.off
                antialiasing: true
                ShapePath {
                    fillColor: "transparent"
                    strokeColor: sw.foreground
                    strokeWidth: 1.3
                    capStyle: ShapePath.RoundCap
                    PathSvg { path: "M1.8 1.2 L10.6 10.8" }
                }
            }
        }
        Text {
            id: label
            anchors { left: glyph.right; leftMargin: 3; right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
            text: sw.title
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: sw.foreground
            font.family: Theme.bodyFamily
            font.pixelSize: 11
            font.weight: Font.Medium
        }
    }
    MouseArea {
        anchors.fill: parent
        enabled: !sw.locked
        onClicked: sw.toggled()
    }
}
