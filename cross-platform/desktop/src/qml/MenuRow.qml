import QtQuick
import ReelBrief

// A row you can see is clickable, in the style of a Mac menu: title on the left, optional hint on the right.
Rectangle {
    id: row

    property string title
    property string hint
    signal triggered()

    implicitHeight: 30
    radius: 6
    color: mouse.containsMouse ? Theme.faint : "transparent"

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

    Text {
        anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
        text: row.title
        color: Theme.ink
        font.family: Theme.bodyFamily
        font.pixelSize: 13
    }
    LabelText {
        anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
        text: row.hint
        font.pixelSize: 9
    }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        onClicked: row.triggered()
    }
}
