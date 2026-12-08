import QtQuick
import ReelBrief

// One recording mode as a card that shows what you get (notes, pictures, video) instead of
// describing it. Monochrome: the selected card has a strong outline, a tinted fill and a bold title.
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
    // What the card looks like with its tint laid over the panel: icon details are cut out with it.
    readonly property color surface: Qt.tint(Theme.base, selected ? Qt.alpha(Theme.ink, 0.09) : Theme.faint)
    color: surface
    border.width: selected ? 2 : 1
    border.color: selected ? Theme.ink : Qt.alpha(Theme.ink, 0.12)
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
        LabelText {
            anchors.horizontalCenter: parent.horizontalCenter
            text: card.title
            color: Theme.ink
            font.pixelSize: 10
            font.weight: card.selected ? Font.ExtraBold : Font.DemiBold
            font.letterSpacing: 0.4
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
