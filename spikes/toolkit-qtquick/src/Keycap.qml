import QtQuick

// A small keyboard-key hint such as "Ctrl ⇧ 9".
Rectangle {
    id: cap
    property alias text: label.text
    property color ink: "#000000"
    implicitWidth: label.implicitWidth + 14
    implicitHeight: 22
    radius: 6
    color: "transparent"
    border.width: 1
    border.color: Qt.alpha(ink, 0.45)
    Text {
        id: label
        anchors.centerIn: parent
        color: cap.ink
        font.family: "JetBrains Mono"
        font.pixelSize: 11
        font.weight: Font.Medium
    }
}
