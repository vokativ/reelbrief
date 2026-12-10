pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// The tray panel, laid out like the Mac popover: header, three mode cards (with the explanation or,
// while recording, the lock note), the Microphone / Computer sound switches, "Screen or Device" (screens and Android
// phones), "Save to" (the project folder), the graphite RECORD key with its shortcut, the flag tip, the latest brief
// (Open Notes, Check Your Notes, Show in Folder), the mono privacy footer and the menu rows. Follows the desktop's
// light/dark preference; Esc or losing focus closes it. Idle and recording have exactly the same layout.
Window {
    id: win

    readonly property int margin: 18
    readonly property var modes: [
        { title: qsTr("Brief"), brief: true, video: false,
          detail: qsTr("You get notes of what you said, with pictures, and one prompt to paste into your AI. The video is deleted.") },
        { title: qsTr("Brief + Video"), brief: true, video: true,
          detail: qsTr("The same notes, pictures and AI prompt, and the video is kept as an .mp4 file.") },
        { title: qsTr("Video"), brief: false, video: true,
          detail: qsTr("Just a video file (.mp4). No notes and no AI prompt.") }
    ]

    // A small flat button of the latest-brief card.
    component SmallButton: Rectangle {
        id: btn
        property string text
        signal clicked()
        height: 26
        radius: 7
        color: btnArea.containsMouse ? Theme.hairline : Theme.faint
        border.width: 1
        border.color: Theme.hairline
        activeFocusOnTab: true
        Keys.onSpacePressed: btn.clicked()
        Keys.onReturnPressed: btn.clicked()
        Rectangle {
            anchors { fill: parent; margins: -2 }
            radius: btn.radius + 2
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(Theme.ink, 0.6)
            visible: btn.activeFocus
        }
        Accessible.role: Accessible.Button
        Accessible.name: btn.text
        Accessible.onPressAction: btn.clicked()
        Text {
            anchors { fill: parent; leftMargin: 4; rightMargin: 4 }
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            text: btn.text
            textFormat: Text.PlainText
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: 9
            color: Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 11
            font.weight: Font.Medium
        }
        MouseArea {
            id: btnArea
            anchors.fill: parent
            hoverEnabled: true
            onClicked: btn.clicked()
        }
    }

    width: 340
    height: content.implicitHeight + 2 * margin
    visible: false
    color: "transparent"
    title: qsTr("ReelBrief")

    // Layer-shell on-demand focus can arrive after show; only an actual loss closes the panel (not while the folder
    // dialog or the project menu is open: the dialog takes the focus).
    property bool hadFocus: false
    onVisibleChanged: {
        if (visible)
            App.refreshSources()
        else {
            hadFocus = false
            projectPicker.open = false
        }
    }
    onActiveChanged: {
        if (active)
            hadFocus = true
        else if (hadFocus && visible && !projectPicker.busy)
            App.hidePanel()
    }

    Shortcut {
        sequence: "Escape"
        onActivated: {
            if (projectPicker.open)
                projectPicker.open = false
            else
                App.hidePanel()
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: 14
        color: Theme.base
        border.width: 1
        border.color: Theme.hairline

        Column {
            id: content
            objectName: "content"
            x: win.margin
            y: win.margin
            width: parent.width - 2 * win.margin
            spacing: 12

            // 1. Header
            Item {
                width: content.width
                height: 28
                Rectangle {
                    id: mark
                    width: 28; height: 28; radius: 7
                    gradient: Gradient {
                        GradientStop { position: 0; color: Theme.graphiteRaised }
                        GradientStop { position: 1; color: Theme.graphite }
                    }
                    Rectangle { anchors.centerIn: parent; width: 10; height: 10; radius: 5; color: Theme.rec }
                }
                Text {
                    anchors { left: mark.right; leftMargin: 10; verticalCenter: parent.verticalCenter }
                    text: "ReelBrief"
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 15
                    font.weight: Font.Bold
                }
                Row {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    spacing: 6
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 8; height: 8; radius: 4
                        color: App.recording ? Theme.rec : App.processing ? Theme.screen : Theme.ready
                    }
                    LabelText {
                        objectName: "status"
                        anchors.verticalCenter: parent.verticalCenter
                        text: App.recording ? qsTr("Recording") : App.processing ? qsTr("Working") : qsTr("Ready")
                        color: App.recording ? Theme.rec : App.processing ? Theme.screen : Theme.ready
                        font.pixelSize: 10
                        font.weight: Font.Bold
                    }
                }
            }

            // 2. Modes, as cards that show what you get. Locked while recording.
            Rectangle {
                id: modeBox
                objectName: "modeBox"
                width: content.width
                height: 146
                radius: 10
                color: App.locked ? Qt.alpha(Theme.rec, 0.08) : "transparent"
                border.width: 1
                border.color: App.locked ? Qt.alpha(Theme.rec, 0.25) : "transparent"

                Column {
                    x: 8
                    y: 8
                    width: modeBox.width - 16
                    spacing: 8
                    Row {
                        spacing: 6
                        Repeater {
                            model: win.modes
                            ModeCard {
                                required property var modelData
                                required property int index
                                width: (modeBox.width - 16 - 12) / 3
                                title: modelData.title
                                detail: modelData.detail
                                makesBrief: modelData.brief
                                keepsVideo: modelData.video
                                selected: App.mode === index
                                locked: App.locked
                                onPicked: App.mode = index
                            }
                        }
                    }
                    Item {
                        width: parent.width
                        height: 46
                        Text {
                            objectName: "modeNote"
                            visible: !App.locked
                            anchors { left: parent.left; right: parent.right; leftMargin: 2; rightMargin: 2 }
                            wrapMode: Text.WordWrap
                            maximumLineCount: 3
                            elide: Text.ElideRight
                            // Something went wrong with the last Record: say it here until the next try.
                            text: App.notice !== "" ? App.notice
                                  : App.processing ? qsTr("Creating your notes & screenshots…")
                                  : win.modes[App.mode].detail
                            color: Theme.ink
                            font.family: Theme.bodyFamily
                            font.pixelSize: 11
                            font.weight: App.notice !== "" || App.processing ? Font.Medium : Font.Normal
                        }
                        Row {
                            visible: App.locked
                            spacing: 8
                            width: parent.width
                            Rectangle { y: 4; width: 8; height: 8; radius: 4; color: Theme.rec }
                            Text {
                                objectName: "lockNote"
                                width: parent.width - 16
                                wrapMode: Text.WordWrap
                                maximumLineCount: 3
                                elide: Text.ElideRight
                                text: App.starting ? qsTr("Starting the recording…")
                                                   : qsTr("Recording in progress. You can change the mode and the sound after you stop.")
                                color: Theme.ink
                                font.family: Theme.bodyFamily
                                font.pixelSize: 11
                                font.weight: Font.Medium
                            }
                        }
                    }
                    // What it hears: two switches, two separate tracks. Notes use the microphone only.
                    Row {
                        objectName: "soundRow"
                        spacing: 12
                        width: parent.width
                        SoundSwitch {
                            objectName: "micSwitch"
                            width: (parent.width - 12) / 2
                            title: qsTr("Microphone")
                            tint: Theme.voice
                            checked: App.captureMic
                            locked: App.locked
                            onToggled: App.captureMic = !App.captureMic
                        }
                        SoundSwitch {
                            objectName: "systemSwitch"
                            width: (parent.width - 12) / 2
                            title: qsTr("Computer sound")
                            tint: Theme.screen
                            // A phone records no sound of its own (the Mac records none either): the switch is off and locked.
                            checked: !App.phoneSelected && App.captureSystemAudio
                            locked: App.locked || App.phoneSelected
                            onToggled: App.captureSystemAudio = !App.captureSystemAudio
                        }
                    }
                }
            }

            // 2b. What to record, and where it goes.
            SourcePicker {
                id: sourcePicker
                width: content.width
            }
            ProjectPicker {
                id: projectPicker
                width: content.width
                overlay: menuLayer
            }

            // 3. The big graphite key: RECORD / STOP with its shortcut.
            Rectangle {
                id: recordKey
                objectName: "recordKey"
                width: content.width
                height: 52
                radius: 12
                gradient: Gradient {
                    GradientStop { position: 0; color: Qt.tint(Theme.graphiteRaised, Qt.rgba(1, 1, 1, 0.2)) }
                    GradientStop { position: 1; color: Qt.tint(Theme.graphite, Qt.rgba(1, 1, 1, 0.03)) }
                }
                scale: keyArea.pressed ? 0.98 : 1
                Behavior on scale { NumberAnimation { duration: 80 } }

                activeFocusOnTab: true
                Keys.onSpacePressed: App.toggle()
                Keys.onReturnPressed: App.toggle()
                Rectangle {
                    anchors { fill: parent; margins: -4 }
                    radius: recordKey.radius + 4
                    color: "transparent"
                    border.width: 2
                    border.color: Qt.alpha(Theme.ink, 0.6)
                    visible: recordKey.activeFocus
                }

                Accessible.role: Accessible.Button
                Accessible.name: App.recording ? qsTr("Stop") : qsTr("Record")
                Accessible.onPressAction: App.toggle()

                Rectangle {
                    anchors { fill: parent; margins: 1 }
                    radius: recordKey.radius - 1
                    gradient: Gradient {
                        GradientStop { position: 0; color: Theme.graphiteRaised }
                        GradientStop { position: 1; color: Theme.graphite }
                    }
                }
                // A red edge while recording.
                Rectangle {
                    anchors.fill: parent
                    radius: recordKey.radius
                    color: "transparent"
                    border.width: 1.5
                    border.color: Qt.alpha(Theme.rec, 0.6)
                    visible: App.recording
                }

                // Idle: red dot with a halo, RECORD. Recording: red stop square, STOP over the timer.
                Item {
                    x: 12
                    width: 26
                    height: parent.height
                    Rectangle {
                        visible: !App.recording
                        anchors.centerIn: parent
                        width: 26; height: 26; radius: 13
                        color: Qt.alpha(Theme.rec, 0.18)
                        Rectangle { anchors.centerIn: parent; width: 12; height: 12; radius: 6; color: Theme.rec }
                    }
                    Rectangle {
                        visible: App.recording
                        anchors.centerIn: parent
                        width: 12; height: 12; radius: 3
                        color: Theme.rec
                    }
                }
                Text {
                    visible: !App.recording
                    x: 48
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("RECORD")
                    textFormat: Text.PlainText
                    color: Theme.textOnGraphite
                    font.family: Theme.displayFamily
                    font.weight: Theme.displayWeight
                    font.pixelSize: 24
                    font.letterSpacing: 0.4
                }
                Column {
                    visible: App.recording
                    x: 48
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: -3
                    LabelText {
                        text: qsTr("Stop")
                        color: Theme.textOnGraphiteDim
                        font.pixelSize: 9
                    }
                    TimerReadout {
                        objectName: "timer"
                        text: App.elapsed
                        pixelSize: 24
                        boxWidth: 70
                    }
                }
                Rectangle {
                    // The shortcut, e.g. "Ctrl ⇧ 9".
                    objectName: "shortcutChip"
                    anchors { right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                    width: chipLabel.implicitWidth + 12
                    height: 22
                    radius: 5
                    color: Qt.rgba(1, 1, 1, App.recording ? 0.06 : 0.1)
                    LabelText {
                        id: chipLabel
                        anchors.centerIn: parent
                        text: App.recordShortcut
                        font.capitalization: Font.MixedCase
                        font.pixelSize: 11
                        font.weight: Font.Bold
                        font.letterSpacing: 0.3
                        color: Qt.rgba(1, 1, 1, App.recording ? 0.6 : 0.75)
                    }
                }
                MouseArea { id: keyArea; anchors.fill: parent; onClicked: App.toggle() }
            }

            // 4. Flag tip (keeps its space in Video mode, so the panel never changes size).
            Row {
                objectName: "flagTip"
                width: content.width
                height: 44
                spacing: 6
                opacity: App.mode === 2 ? 0 : 1
                FlagGlyph { y: 2; size: 10 }
                Text {
                    width: parent.width - 16
                    wrapMode: Text.WordWrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    textFormat: Text.StyledText
                    text: App.hotkeyProblem !== "" ? App.hotkeyProblem
                          : qsTr("To flag a problem, press <b>%1</b> while recording. Best way: it keeps open menus and dropdowns on screen.").arg(App.flagShortcut)
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                }
            }

            // 4b. The latest brief (or Video-only recording), once there is one.
            Rectangle {
                id: latestCard
                objectName: "latestCard"
                visible: App.latestKind !== ""
                width: content.width
                height: latestColumn.implicitHeight + 24
                radius: 10
                color: Theme.faint
                border.width: 1
                border.color: Theme.hairline
                Column {
                    id: latestColumn
                    x: 12
                    y: 12
                    width: parent.width - 24
                    spacing: 8
                    Row {
                        spacing: 6
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: 8; height: 8; radius: 4
                            color: App.latestKind === "brief" ? Theme.ready : Theme.secondary
                        }
                        LabelText {
                            objectName: "latestTitle"
                            text: App.latestKind === "video" ? qsTr("Latest video") : qsTr("Latest brief")
                            color: App.latestKind === "brief" ? Theme.ready : Theme.secondary
                            font.pixelSize: 9
                            font.weight: Font.Bold
                        }
                    }
                    Text {
                        objectName: "latestName"
                        width: parent.width
                        text: App.latestName
                        elide: Text.ElideMiddle
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                    }
                    Row {
                        spacing: 8
                        SmallButton {
                            objectName: "openNotes"
                            visible: App.latestKind === "brief"
                            width: (latestColumn.width - 16) / 3
                            text: qsTr("Open Notes")
                            onClicked: App.openNotes()
                        }
                        SmallButton {
                            objectName: "checkNotes"
                            visible: App.latestKind === "brief"
                            width: (latestColumn.width - 16) / 3
                            text: qsTr("Check Your Notes")
                            onClicked: App.reviewLatest()
                        }
                        SmallButton {
                            objectName: "showInFolder"
                            width: App.latestKind === "brief" ? (latestColumn.width - 16) / 3 : latestColumn.width
                            text: qsTr("Show in Folder")
                            onClicked: App.showInFolder()
                        }
                    }
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // 5. Privacy, said plainly.
            Item {
                objectName: "footer"
                width: content.width
                height: 12
                Row {
                    anchors.centerIn: parent
                    spacing: 5
                    // A small padlock.
                    Item {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 8; height: 10
                        Rectangle {
                            x: 1.5; y: 0; width: 5; height: 6; radius: 2.5
                            color: "transparent"
                            border.width: 1.2
                            border.color: Theme.secondary
                        }
                        Rectangle { y: 4; width: 8; height: 6; radius: 1.5; color: Theme.secondary }
                    }
                    LabelText {
                        anchors.verticalCenter: parent.verticalCenter
                        width: content.width - 8 - 5 - 8
                        text: qsTr("Recorded & processed on this computer · nothing is uploaded")
                        font.pixelSize: 8
                        font.letterSpacing: 0.3
                        fontSizeMode: Text.HorizontalFit
                        minimumPixelSize: 6
                    }
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // 6. Menu rows.
            Column {
                width: content.width
                spacing: 2
                MenuRow { width: parent.width; title: qsTr("Copy AI Prompt"); onTriggered: App.copyPrompt() }
                MenuRow { width: parent.width; title: qsTr("Settings…"); onTriggered: App.showSettings() }
                MenuRow { width: parent.width; title: qsTr("Quit ReelBrief"); onTriggered: App.quit() }
            }
        }
        // The project menu is drawn here, over everything else.
        Item {
            id: menuLayer
            anchors.fill: parent
            z: 10
        }
    }
}
