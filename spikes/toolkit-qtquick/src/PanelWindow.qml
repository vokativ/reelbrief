import QtQuick

// The tray panel. Follows the desktop's light/dark preference; Esc or losing focus closes it.
Window {
    id: win
    width: 340
    height: 420
    visible: false
    color: "transparent"
    title: "ReelBrief"

    readonly property bool dark: platform.dark
    readonly property color ink: dark ? "#F2F2F7" : "#1C1C1E"
    readonly property color surface: dark ? "#2C2C2E" : "#FFFFFF"
    readonly property color base: dark ? "#1C1C1E" : "#F2F2F7"
    readonly property color red: "#FF3B30"

    // Layer-shell on-demand focus can arrive after show; only an actual loss closes the panel.
    property bool hadFocus: false
    onVisibleChanged: if (!visible) hadFocus = false
    onActiveChanged: {
        if (active)
            hadFocus = true
        else if (hadFocus && visible)
            app.hidePanel()
    }

    Shortcut { sequence: "Escape"; onActivated: app.hidePanel() }

    Rectangle {
        anchors.fill: parent
        radius: 14
        color: win.base
        border.width: 1
        border.color: Qt.alpha(win.ink, 0.15)

        Column {
            anchors { fill: parent; margins: 20 }
            spacing: 12

            Text {
                text: "ReelBrief"
                color: win.ink
                font.pixelSize: 24
                font.weight: Font.Bold
            }

            Column {
                width: parent.width
                spacing: 8
                Repeater {
                    model: [
                        { title: qsTr("Brief"), detail: qsTr("Transcript and flagged moments") },
                        { title: qsTr("Brief + Video"), detail: qsTr("The brief plus a screen recording") },
                        { title: qsTr("Video"), detail: qsTr("Screen recording only") }
                    ]
                    ModeCard {
                        required property var modelData
                        required property int index
                        width: parent.width
                        title: modelData.title
                        detail: modelData.detail
                        selected: app.mode === index
                        locked: app.recording
                        ink: win.ink
                        surface: win.surface
                        onPicked: app.mode = index
                    }
                }
            }

            Text {
                width: parent.width
                height: 14
                visible: app.recording
                text: qsTr("Stop recording to change the mode.")
                color: win.red
                font.pixelSize: 11
            }

            Rectangle {
                id: recordKey
                width: parent.width
                height: 60
                radius: 12
                color: app.recording ? win.red : win.ink
                scale: keyArea.pressed ? 0.98 : 1
                Behavior on scale { NumberAnimation { duration: 80 } }
                readonly property color onKey: app.recording ? "#FFFFFF" : win.base

                activeFocusOnTab: true
                Keys.onSpacePressed: app.toggle()
                Keys.onReturnPressed: app.toggle()
                Rectangle {
                    anchors { fill: parent; margins: -4 }
                    radius: recordKey.radius + 4
                    color: "transparent"
                    border.width: 2
                    border.color: Qt.alpha(win.ink, 0.6)
                    visible: recordKey.activeFocus
                }

                Accessible.role: Accessible.Button
                Accessible.name: app.recording ? qsTr("Stop") : qsTr("Record")
                Accessible.onPressAction: app.toggle()

                Row {
                    anchors.centerIn: parent
                    spacing: 12
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 14; height: 14
                        radius: app.recording ? 3 : 7
                        color: app.recording ? "#FFFFFF" : win.red
                    }
                    Text {
                        text: app.recording ? qsTr("STOP") : qsTr("RECORD")
                        color: recordKey.onKey
                        font.family: "Barlow Condensed"
                        font.weight: Font.ExtraBold
                        font.pixelSize: 28
                        font.letterSpacing: 1
                    }
                    Keycap {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Ctrl ⇧ 9"
                        ink: recordKey.onKey
                    }
                }
                MouseArea { id: keyArea; anchors.fill: parent; onClicked: app.toggle() }
            }

            Item { width: 1; height: 2 }

            Text {
                width: 250
                anchors.horizontalCenter: parent.horizontalCenter
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: "RECORDED & PROCESSED ON THIS COMPUTER · NOTHING IS UPLOADED"
                color: Qt.alpha(win.ink, 0.55)
                font.family: "JetBrains Mono"
                font.pixelSize: 9
                font.weight: Font.Medium
                font.letterSpacing: 0.3
            }
        }
    }
}
