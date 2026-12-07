import QtQuick

// Selectable mode card. Monochrome: the selected card gets a strong outline and a filled radio dot.
Rectangle {
    id: card
    property string title
    property string detail
    property bool selected: false
    property bool locked: false
    property color ink: "#000000"
    property color surface: "#FFFFFF"
    signal picked()

    implicitHeight: 56
    radius: 10
    color: surface
    border.width: selected ? 2 : 1
    border.color: selected ? ink : Qt.alpha(ink, 0.18)
    opacity: locked ? 0.45 : 1

    // Keyboard: Tab to a card, Space/Enter picks it.
    activeFocusOnTab: !locked
    Keys.onSpacePressed: if (!locked) picked()
    Keys.onReturnPressed: if (!locked) picked()
    Rectangle {
        anchors { fill: parent; margins: -4 }
        radius: card.radius + 4
        color: "transparent"
        border.width: 2
        border.color: Qt.alpha(card.ink, 0.6)
        visible: card.activeFocus
    }

    Accessible.role: Accessible.RadioButton
    Accessible.name: title
    Accessible.description: detail
    Accessible.checked: selected
    Accessible.onPressAction: if (!locked) picked()

    Rectangle {
        id: radio
        x: 14
        anchors.verticalCenter: parent.verticalCenter
        width: 16; height: 16; radius: 8
        color: "transparent"
        border.width: 2
        border.color: card.selected ? card.ink : Qt.alpha(card.ink, 0.4)
        Rectangle {
            anchors.centerIn: parent
            width: 8; height: 8; radius: 4
            color: card.ink
            visible: card.selected
        }
    }
    Column {
        anchors { left: radio.right; leftMargin: 12; right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
        spacing: 1
        Text { text: card.title; color: card.ink; font.pixelSize: 14; font.weight: Font.DemiBold }
        Text {
            width: parent.width
            text: card.detail
            elide: Text.ElideRight
            color: Qt.alpha(card.ink, 0.6)
            font.pixelSize: 11
        }
    }
    MouseArea {
        anchors.fill: parent
        enabled: !card.locked
        onClicked: card.picked()
    }
}
