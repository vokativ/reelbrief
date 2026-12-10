import QtQuick
import QtQuick.Shapes
import ReelBrief

// A row you can see is clickable, in the style of a Mac menu (MenuRowButton): optional small icon, title, optional
// hint on the right; under the pointer the row turns accent blue with white text.
Rectangle {
    id: row

    property string title
    property string hint
    // "", "copy", "gear" or "power".
    property string glyph: ""
    signal triggered()

    readonly property bool hovered: mouse.containsMouse
    readonly property color foreground: hovered ? "#FFFFFF" : Theme.ink

    implicitHeight: 30
    radius: 6
    color: hovered ? Theme.accent : "transparent"

    activeFocusOnTab: true
    Keys.onSpacePressed: row.triggered()
    Keys.onReturnPressed: row.triggered()
    Rectangle {
        anchors { fill: parent; margins: -2 }
        radius: row.radius + 2
        color: "transparent"
        border.width: 2
        border.color: Qt.alpha(Theme.ink, 0.6)
        visible: row.activeFocus
    }

    Accessible.role: Accessible.Button
    Accessible.name: row.title
    Accessible.onPressAction: row.triggered()

    Item {
        id: icon
        visible: row.glyph !== ""
        x: 8
        anchors.verticalCenter: parent.verticalCenter
        width: 14; height: 14
        Shape {
            visible: row.glyph === "copy"
            antialiasing: true
            ShapePath {
                fillColor: "transparent"
                strokeColor: row.foreground
                strokeWidth: 1.3
                joinStyle: ShapePath.RoundJoin
                PathSvg { path: "M4.5 3.5 V2.5 A1.5 1.5 0 0 1 6 1 H11.5 A1.5 1.5 0 0 1 13 2.5 V8 A1.5 1.5 0 0 1 11.5 9.5 H10.5" }
                PathSvg { path: "M3 4.5 H8.5 A1.5 1.5 0 0 1 10 6 V11.5 A1.5 1.5 0 0 1 8.5 13 H3 A1.5 1.5 0 0 1 1.5 11.5 V6 A1.5 1.5 0 0 1 3 4.5 Z" }
            }
        }
        Shape {
            visible: row.glyph === "gear"
            antialiasing: true
            ShapePath {
                fillColor: "transparent"
                strokeColor: row.foreground
                strokeWidth: 1.3
                capStyle: ShapePath.RoundCap
                PathSvg { path: "M11.3 7 A4.3 4.3 0 1 1 2.7 7 A4.3 4.3 0 1 1 11.3 7 Z" }
                PathSvg { path: "M8.8 7 A1.8 1.8 0 1 1 5.2 7 A1.8 1.8 0 1 1 8.8 7 Z" }
                PathSvg { path: "M12.3 7 L13.6 7 M10.75 10.75 L11.7 11.7 M7 12.3 L7 13.6 M3.25 10.75 L2.3 11.7 M1.7 7 L0.4 7 M3.25 3.25 L2.3 2.3 M7 1.7 L7 0.4 M10.75 3.25 L11.7 2.3" }
            }
        }
        Shape {
            visible: row.glyph === "power"
            antialiasing: true
            ShapePath {
                fillColor: "transparent"
                strokeColor: row.foreground
                strokeWidth: 1.4
                capStyle: ShapePath.RoundCap
                PathSvg { path: "M4.2 3.4 A5.2 5.2 0 1 0 9.8 3.4" }
                PathSvg { path: "M7 1 L7 6.6" }
            }
        }
    }
    Text {
        anchors { left: parent.left; leftMargin: row.glyph !== "" ? 30 : 8; verticalCenter: parent.verticalCenter }
        text: row.title
        textFormat: Text.PlainText
        color: row.foreground
        font.family: Theme.bodyFamily
        font.pixelSize: 13
    }
    Text {
        anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
        text: row.hint
        textFormat: Text.PlainText
        color: row.hovered ? Qt.rgba(1, 1, 1, 0.85) : Theme.secondary
        font.family: Theme.bodyFamily
        font.pixelSize: 12
    }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        onClicked: row.triggered()
    }
}
