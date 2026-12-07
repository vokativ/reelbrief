import QtQuick

// The recording pill. Always dark, whatever the desktop theme. Placement (layer-shell or a
// frameless always-on-top window) is applied from C++ by Platform::configurePill.
Window {
    id: win
    width: 220
    height: 64
    visible: false
    color: "transparent"
    title: "ReelBrief recording"

    readonly property color graphite: "#1C1C1E"
    readonly property color keyGrey: "#3A3A3C"
    readonly property color red: "#FF3B30"
    readonly property color orange: "#FF9500"

    Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: win.graphite
        border.width: 1
        border.color: "#48484A"

        Accessible.role: Accessible.StaticText
        Accessible.name: qsTr("Recording %1, %2 flags").arg(app.elapsed).arg(app.flags)

        Column {
            x: 18
            anchors.verticalCenter: parent.verticalCenter
            spacing: -2

            Row {
                spacing: 6
                Rectangle {
                    id: dot
                    width: 8; height: 8; radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: win.red
                    SequentialAnimation on opacity {
                        // No animation at all when the desktop asks for reduced motion;
                        // Qt Quick then renders only when the timer text changes.
                        running: win.visible && !platform.reducedMotion
                        loops: Animation.Infinite
                        NumberAnimation { to: 0.25; duration: 700; easing.type: Easing.InOutSine }
                        NumberAnimation { to: 1.0; duration: 700; easing.type: Easing.InOutSine }
                    }
                }
                Text {
                    text: "REC · DESKTOP"
                    color: "#AEAEB2"
                    font.family: "JetBrains Mono"
                    font.pixelSize: 9
                    font.weight: Font.Medium
                    font.letterSpacing: 0.4
                }
            }
            Text {
                text: app.elapsed
                color: "#FFFFFF"
                font.family: "Barlow Condensed"
                font.weight: Font.ExtraBold
                font.pixelSize: 30
                font.features: { "tnum": 1 }
            }
        }

        // FLAG key with count badge.
        Rectangle {
            id: flagKey
            x: 112
            anchors.verticalCenter: parent.verticalCenter
            width: 48; height: 32; radius: 9
            color: win.orange
            scale: flagArea.pressed ? 0.94 : 1
            Behavior on scale { NumberAnimation { duration: 80 } }

            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Flag")
            Accessible.onPressAction: app.flag()

            Text {
                anchors.centerIn: parent
                text: "FLAG"
                color: win.graphite
                font.family: "JetBrains Mono"
                font.pixelSize: 11
                font.weight: Font.ExtraBold
            }
            MouseArea { id: flagArea; anchors.fill: parent; onClicked: app.flag() }

            Rectangle {
                x: parent.width - 11; y: -7
                width: Math.max(18, badgeText.implicitWidth + 8); height: 18; radius: 9
                color: "#F2F2F7"
                border.width: 2
                border.color: win.graphite
                Text {
                    id: badgeText
                    anchors.centerIn: parent
                    text: app.flags
                    color: win.graphite
                    font.family: "JetBrains Mono"
                    font.pixelSize: 9
                    font.weight: Font.Bold
                }
            }
        }

        // Round Stop key.
        Rectangle {
            x: parent.width - width - 14
            anchors.verticalCenter: parent.verticalCenter
            width: 38; height: 38; radius: 19
            color: win.keyGrey
            scale: stopArea.pressed ? 0.94 : 1
            Behavior on scale { NumberAnimation { duration: 80 } }

            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Stop recording")
            Accessible.onPressAction: app.toggle()

            Rectangle { anchors.centerIn: parent; width: 12; height: 12; radius: 3; color: "#FFFFFF" }
            MouseArea { id: stopArea; anchors.fill: parent; onClicked: app.toggle() }
        }
    }
}
