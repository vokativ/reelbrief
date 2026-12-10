pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
import ReelBrief

// What a mode produces: notes (a page), pictures (a photo), video (a film frame).
// Filled when the mode makes it, a faint ghost when it does not.
Item {
    id: icon

    property string kind: "notes"   // "notes" | "pictures" | "video"
    property bool on: true
    property color ink: Theme.ink
    // The colour behind the icon; the details are cut out of the shape with it.
    property color cutout: Theme.base

    implicitWidth: 14
    implicitHeight: 13
    width: implicitWidth
    height: implicitHeight
    Accessible.ignored: true

    readonly property color fill: on ? ink : Qt.alpha(ink, 0.18)

    // Notes: a page with two lines of text.
    Rectangle {
        visible: icon.kind === "notes"
        anchors.centerIn: parent
        width: 10; height: 13; radius: 2
        color: icon.fill
        Rectangle { x: 2; y: 4; width: 6; height: 1.5; color: icon.cutout }
        Rectangle { x: 2; y: 7; width: 6; height: 1.5; color: icon.cutout }
        Rectangle { x: 2; y: 10; width: 4; height: 1.5; color: icon.cutout }
    }
    // Pictures: a photo with a sun and a hill.
    Rectangle {
        visible: icon.kind === "pictures"
        anchors.centerIn: parent
        width: 14; height: 11; radius: 2
        color: icon.fill
        clip: true
        Rectangle { x: 2; y: 2; width: 3; height: 3; radius: 1.5; color: icon.cutout }
        Shape {
            antialiasing: true
            ShapePath {
                fillColor: icon.cutout
                strokeColor: "transparent"
                PathSvg { path: "M0 11 L0 9 L3.5 5.8 L6.5 8.3 L9 6.2 L14 10 L14 11 Z" }
            }
        }
    }
    // Video: a film frame with sprocket holes.
    Rectangle {
        visible: icon.kind === "video"
        anchors.centerIn: parent
        width: 14; height: 11; radius: 2
        color: icon.fill
        Repeater {
            model: 3
            Rectangle {
                required property int index
                x: 2 + index * 4; y: 1.5; width: 2; height: 1.5; color: icon.cutout
            }
        }
        Repeater {
            model: 3
            Rectangle {
                required property int index
                x: 2 + index * 4; y: 8; width: 2; height: 1.5; color: icon.cutout
            }
        }
        Rectangle { x: 2; y: 4; width: 10; height: 3; color: icon.cutout }
    }
}
