import QtQuick
import ReelBrief

// A switch with a mono uppercase label: one of the two sound sources (Microphone, Computer sound).
// On = the meaning colour of the source, off = grey. Locked (while recording): the state stays readable
// and the switch fades so it does not look clickable. Space/Enter toggles when focused.
Item {
    id: sw

    property string title
    property bool checked: false
    property bool locked: false
    property color tint: Theme.voice
    signal toggled()

    implicitHeight: 22
    opacity: locked ? (checked ? 0.75 : 0.35) : 1

    activeFocusOnTab: !locked
    Keys.onSpacePressed: if (!sw.locked) sw.toggled()
    Keys.onReturnPressed: if (!sw.locked) sw.toggled()
    Rectangle {
        anchors { fill: parent; margins: -2 }
        radius: 8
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
        id: track
        anchors.verticalCenter: parent.verticalCenter
        width: 26; height: 14; radius: 7
        color: sw.checked ? sw.tint : Qt.alpha(Theme.ink, 0.18)
        Rectangle {
            x: sw.checked ? parent.width - width - 2 : 2
            anchors.verticalCenter: parent.verticalCenter
            width: 10; height: 10; radius: 5
            color: sw.checked ? "#FFFFFF" : Qt.alpha(Theme.ink, 0.55)
        }
    }
    LabelText {
        anchors { left: track.right; leftMargin: 7; right: parent.right; verticalCenter: parent.verticalCenter }
        text: sw.title
        color: sw.checked ? Theme.ink : Theme.secondary
        font.pixelSize: 9
        font.letterSpacing: 0.6
        fontSizeMode: Text.HorizontalFit
        minimumPixelSize: 6
    }
    MouseArea {
        anchors.fill: parent
        enabled: !sw.locked
        onClicked: sw.toggled()
    }
}
