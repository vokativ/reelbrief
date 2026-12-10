import QtQuick
import ReelBrief

// One recording mode as a card that shows what you get (notes, pictures, video) instead of describing it,
// like the Mac's ModePicker: the selected card has a light accent fill, an accent outline and an accent title;
// the others are a faint grey. Locked (while recording) it is all grey, like the Mac's saturation(0).
Rectangle {
    id: card

    property string title
    property string detail
    property bool makesBrief: true
    property bool keepsVideo: false
    property bool selected: false
    property bool locked: false
    signal picked()

    implicitHeight: 46
    radius: 9
    // The colour of the selected card while it is not locked.
    readonly property color tint: locked ? Theme.ink : Theme.accent
    // What the card looks like with its tint laid over the panel: icon details are cut out with it.
    readonly property color surface: Qt.tint(Theme.base, selected ? Qt.alpha(card.tint, locked ? 0.09 : 0.14) : Theme.faint)
    color: surface
    border.width: selected ? 2 : 1
    border.color: selected ? card.tint : Qt.alpha(Theme.ink, 0.12)
    // Locked: the chosen mode stays readable, the others fade so they do not look clickable.
    opacity: locked ? (selected ? 0.75 : 0.35) : 1

    // Keyboard: Tab to a card, Space/Enter picks it.
    activeFocusOnTab: !locked
    Keys.onSpacePressed: if (!card.locked) card.picked()
    Keys.onReturnPressed: if (!card.locked) card.picked()
    Rectangle {
        anchors { fill: parent; margins: -4 }
        radius: card.radius + 4
        color: "transparent"
        border.width: 2
        border.color: Qt.alpha(Theme.ink, 0.6)
        visible: card.activeFocus
    }

    Accessible.role: Accessible.RadioButton
    Accessible.name: card.title
    Accessible.description: card.detail
    Accessible.checked: card.selected
    Accessible.onPressAction: if (!card.locked) card.picked()

    Column {
        anchors.centerIn: parent
        spacing: 5
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            width: card.width - 12
            horizontalAlignment: Text.AlignHCenter
            text: card.title
            textFormat: Text.PlainText
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: 9
            color: card.selected ? card.tint : Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 12
            font.weight: Font.Bold
        }
        Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 8
            OutputIcon { kind: "notes"; on: card.makesBrief; cutout: card.surface }
            OutputIcon { kind: "pictures"; on: card.makesBrief; cutout: card.surface }
            OutputIcon { kind: "video"; on: card.keepsVideo; cutout: card.surface }
        }
    }
    MouseArea {
        anchors.fill: parent
        enabled: !card.locked
        onClicked: card.picked()
    }
}
