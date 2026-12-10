pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// "Start Recording": asks which of the three modes to use before recording begins (Settings > Ask which mode to
// use). The controller sets initialMode, shows the window and listens to confirmed() / cancelled(); closing the
// window by its close button counts as cancelled. Enter records, Esc cancels.
Window {
    id: win

    property int initialMode: 0
    signal confirmed(int mode, bool dontAskAgain)
    signal cancelled()

    // The same three modes, in the same words, as the panel.
    readonly property var modes: [
        { title: qsTr("Brief"), brief: true, video: false,
          detail: qsTr("You get notes of what you said, with pictures, and one prompt to paste into your AI. The video is deleted.") },
        { title: qsTr("Brief + Video"), brief: true, video: true,
          detail: qsTr("The same notes, pictures and AI prompt, and the video is kept as an .mp4 file.") },
        { title: qsTr("Video"), brief: false, video: true,
          detail: qsTr("Just a video file (.mp4). No notes and no AI prompt.") }
    ]
    readonly property int margin: 22

    // What the user has picked so far; starts as initialMode each time the window opens.
    property int selectedMode: initialMode
    property bool dontAskAgain: false
    // confirmed() or cancelled() went out already: closing afterwards says nothing more.
    property bool decided: false

    function confirm(): void {
        if (decided)
            return
        decided = true
        confirmed(selectedMode, dontAskAgain)
        close()
    }
    function cancel(): void {
        if (decided)
            return
        decided = true
        cancelled()
        close()
    }

    readonly property int wantedHeight: content.height + 2 * margin
    width: 420
    height: wantedHeight
    minimumWidth: width
    maximumWidth: width
    minimumHeight: wantedHeight
    maximumHeight: wantedHeight
    visible: false
    color: Theme.base
    flags: Qt.Dialog | Qt.WindowStaysOnTopHint
    title: qsTr("ReelBrief")

    onVisibleChanged: {
        if (visible) {
            decided = false
            selectedMode = initialMode
            dontAskAgain = false
            recordButton.forceActiveFocus()
        }
    }
    onClosing: {
        if (!decided) {
            decided = true
            cancelled()
        }
    }

    Shortcut { sequence: "Escape"; onActivated: win.cancel() }

    Column {
        id: content
        objectName: "content"
        x: win.margin
        y: win.margin
        width: win.width - 2 * win.margin
        spacing: 14

        Row {
            spacing: 12
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 36; height: 36; radius: 18
                color: Qt.alpha(Theme.rec, 0.18)
                Rectangle { anchors.centerIn: parent; width: 16; height: 16; radius: 8; color: Theme.rec }
            }
            Column {
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Text {
                    text: qsTr("Start Recording")
                    textFormat: Text.PlainText
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 18
                    font.weight: Font.Bold
                }
                Text {
                    text: qsTr("Choose what to save when you stop.")
                    textFormat: Text.PlainText
                    color: Theme.secondary
                    font.family: Theme.bodyFamily
                    font.pixelSize: 12
                }
            }
        }

        Row {
            objectName: "modes"
            spacing: 8
            Repeater {
                model: win.modes
                ModeCard {
                    required property var modelData
                    required property int index
                    width: (content.width - 16) / 3
                    title: modelData.title
                    detail: modelData.detail
                    makesBrief: modelData.brief
                    keepsVideo: modelData.video
                    selected: win.selectedMode === index
                    onPicked: win.selectedMode = index
                }
            }
        }

        Text {
            objectName: "modeNote"
            width: content.width
            height: 46
            wrapMode: Text.WordWrap
            maximumLineCount: 3
            elide: Text.ElideRight
            text: win.modes[win.selectedMode].detail
            textFormat: Text.PlainText
            color: Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 12
        }

        SettingsRow.CheckBox {
            objectName: "dontAsk"
            text: qsTr("Don't ask next time (use the choice in the panel)")
            checked: win.dontAskAgain
            onToggled: win.dontAskAgain = !win.dontAskAgain
        }

        Item {
            width: content.width
            height: recordButton.height
            Row {
                anchors.right: parent.right
                spacing: 8
                SettingsRow.ActionButton {
                    objectName: "cancelButton"
                    text: qsTr("Cancel")
                    onClicked: win.cancel()
                }
                SettingsRow.ActionButton {
                    id: recordButton
                    objectName: "recordButton"
                    primary: true
                    text: qsTr("Record")
                    onClicked: win.confirm()
                }
            }
        }
    }
}
