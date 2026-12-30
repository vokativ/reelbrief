pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
import ReelBrief

// The tray panel, laid out like the Mac popover: header, three mode cards (with the explanation or,
// while recording, the lock note), the Microphone / Computer sound switches, "Screen or Device" (screens and Android
// phones), "Save to" (the project folder), the graphite RECORD key with its shortcut, the flag tip, the latest brief
// (Open Notes, Check Your Notes, Show in Folder), the mono privacy footer and the menu rows. Drawn like the Mac
// popover (accent blue cards and chips, the desktop's UI font for everything but the RECORD key, the timer and the
// little mono captions). Follows the desktop's light/dark preference; Esc or losing focus closes it (on Windows it
// is an ordinary window instead: see `framed`). Idle and recording have exactly the same layout.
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
        // The one thing to do next: accent blue with white text, like the Mac's "Copy AI Prompt".
        property bool primary: false
        signal clicked()
        height: 28
        radius: 8
        color: primary ? (btnArea.containsMouse ? Qt.darker(Theme.accent, 1.12) : Theme.accent)
                       : Qt.alpha(Theme.ink, btnArea.containsMouse ? 0.14 : 0.08)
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
            color: btn.primary ? "#FFFFFF" : Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 11
            font.weight: Font.DemiBold
        }
        MouseArea {
            id: btnArea
            anchors.fill: parent
            hoverEnabled: true
            onClicked: btn.clicked()
        }
    }

    // A small underlined link of the microphone warning.
    component WarningLink: Text {
        id: link
        signal clicked()
        color: Theme.accent
        font.family: Theme.bodyFamily
        font.pixelSize: 11
        font.weight: Font.DemiBold
        font.underline: true
        activeFocusOnTab: true
        Keys.onSpacePressed: link.clicked()
        Keys.onReturnPressed: link.clicked()
        Accessible.role: Accessible.Button
        Accessible.name: link.text
        Accessible.onPressAction: link.clicked()
        MouseArea {
            anchors { fill: parent; margins: -4 }
            cursorShape: Qt.PointingHandCursor
            onClicked: link.clicked()
        }
    }

    // An ordinary window (Windows): title bar, taskbar button, it stays open when it loses focus and Close only
    // hides it to the tray. Elsewhere a popup that closes when it loses focus.
    readonly property bool framed: Desktop.panelFramed

    width: 340
    height: content.implicitHeight + 2 * margin
    visible: false
    color: framed ? Theme.base : "transparent"
    title: qsTr("ReelBrief")

    // Layer-shell on-demand focus can arrive after show; only an actual loss closes the popup (not while the folder
    // dialog or the project menu is open: the dialog takes the focus). An ordinary window never closes by itself.
    property bool hadFocus: false
    onVisibleChanged: {
        if (visible) {
            App.refreshSources()
            App.refreshMicrophone()
        } else {
            hadFocus = false
            projectPicker.open = false
        }
    }
    onActiveChanged: {
        if (active) {
            hadFocus = true
            App.refreshMicrophone() // back from Windows Settings: the warning follows what was just changed
        } else if (!framed && hadFocus && visible && !projectPicker.busy) {
            App.hidePanel()
        }
    }

    Shortcut {
        sequence: "Escape"
        onActivated: {
            if (projectPicker.open)
                projectPicker.open = false
            else if (!win.framed)
                App.hidePanel()
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: win.framed ? 0 : 14
        color: Theme.base
        border.width: win.framed ? 0 : 1
        border.color: Theme.hairline

        Column {
            id: content
            objectName: "content"
            x: win.margin
            y: win.margin
            width: parent.width - 2 * win.margin
            spacing: 12

            // 1. Header: the app icon, the name, and a status badge (a tinted capsule, like the Mac's).
            Item {
                width: content.width
                height: 28
                Image {
                    id: mark
                    x: 2
                    anchors.verticalCenter: parent.verticalCenter
                    width: 24; height: 24
                    source: "qrc:/icons/appicon.png"
                    smooth: true
                    mipmap: true
                    Accessible.ignored: true
                }
                Text {
                    anchors { left: mark.right; leftMargin: 12; verticalCenter: parent.verticalCenter }
                    text: "ReelBrief"
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 14
                    font.weight: Font.Bold
                }
                Rectangle {
                    id: badge
                    readonly property color tint: App.recording ? Theme.red : App.processing ? Theme.orange : Theme.green
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: statusLabel.implicitWidth + 16
                    height: statusLabel.implicitHeight + 6
                    radius: height / 2
                    color: Qt.alpha(badge.tint, 0.15)
                    Text {
                        id: statusLabel
                        objectName: "status"
                        anchors.centerIn: parent
                        text: App.recording ? qsTr("REC %1").arg(App.elapsed) : App.processing ? qsTr("Working") : qsTr("Ready")
                        textFormat: Text.PlainText
                        color: badge.tint
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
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
                color: App.locked ? Qt.alpha(Theme.red, 0.08) : "transparent"
                border.width: 1
                border.color: App.locked ? Qt.alpha(Theme.red, 0.25) : "transparent"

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
                            anchors {
                                left: parent.left
                                right: noticeButton.visible ? noticeButton.left : parent.right
                                leftMargin: 2
                                rightMargin: noticeButton.visible ? 8 : 2
                            }
                            wrapMode: Text.WordWrap
                            maximumLineCount: 3
                            elide: Text.ElideRight
                            // Something went wrong with the last Record: say it here until the next try.
                            text: App.notice !== "" && !(App.noticeInWarning && micWarning.visible) ? App.notice
                                  : App.processing ? (App.processingStep > 0
                                      ? qsTr("Step %1 of %2: %3").arg(App.processingStep).arg(App.processingTotalSteps).arg(App.processingTitle)
                                      : qsTr("Creating your notes & screenshots…"))
                                  : win.modes[App.mode].detail
                            color: Theme.ink
                            font.family: Theme.bodyFamily
                            font.pixelSize: 11
                            font.weight: App.notice !== "" || App.processing ? Font.Medium : Font.Normal
                        }
                        // The way to fix what the notice says (Microphone access is off: Open Settings).
                        SmallButton {
                            id: noticeButton
                            objectName: "noticeButton"
                            visible: !App.locked && App.noticeAction !== ""
                            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                            width: 96
                            text: qsTr("Open Settings")
                            onClicked: App.runNoticeAction()
                        }
                        Row {
                            visible: App.locked
                            spacing: 8
                            width: parent.width
                            Rectangle { y: 4; width: 8; height: 8; radius: 4; color: App.microphoneLostNote !== "" ? Theme.orange : Theme.red }
                            Text {
                                objectName: "lockNote"
                                width: parent.width - 16
                                wrapMode: Text.WordWrap
                                maximumLineCount: 3
                                elide: Text.ElideRight
                                text: App.microphoneLostNote !== "" ? App.microphoneLostNote
                                      : App.starting ? qsTr("Starting the recording…")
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
                            icon: "mic"
                            checked: App.captureMic
                            // Windows does not let ReelBrief use the microphone: the chip is orange. Clicking it then
                            // fixes that (asks Windows, or opens Settings); it turns the microphone off only while all is well.
                            warning: App.captureMic && App.microphoneWarning !== ""
                            locked: App.locked
                            onToggled: App.micChipClicked()
                        }
                        SoundSwitch {
                            objectName: "systemSwitch"
                            width: (parent.width - 12) / 2
                            title: qsTr("Computer sound")
                            icon: "speaker"
                            // A phone records no sound of its own (the Mac records none either): the switch is off and locked.
                            checked: !App.phoneSelected && App.captureSystemAudio
                            locked: App.locked || App.phoneSelected
                            onToggled: App.captureSystemAudio = !App.captureSystemAudio
                        }
                    }
                }
            }

            // 2a. Microphone access is off in Windows: said right under the switches, with the way to fix it.
            Rectangle {
                id: micWarning
                objectName: "micWarning"
                visible: !App.locked && App.captureMic && App.microphoneWarning !== "" && App.noticeAction === ""
                width: content.width
                height: warningColumn.implicitHeight + 16
                radius: 8
                color: Qt.alpha(Theme.orange, 0.14)
                border.width: 1
                border.color: Qt.alpha(Theme.orange, 0.35)
                // The warning triangle of the Mac's banner.
                Shape {
                    x: 10
                    y: 10
                    antialiasing: true
                    ShapePath {
                        fillColor: Theme.orange
                        strokeColor: Theme.orange
                        strokeWidth: 1.4
                        joinStyle: ShapePath.RoundJoin
                        PathSvg { path: "M6 1.4 L11 10.4 L1 10.4 Z" }
                    }
                    ShapePath {
                        fillColor: "transparent"
                        strokeColor: Qt.tint(Theme.base, Qt.alpha(Theme.orange, 0.14))
                        strokeWidth: 1.2
                        capStyle: ShapePath.RoundCap
                        PathSvg { path: "M6 4.6 L6 7.2 M6 9 L6 9.1" }
                    }
                }
                Column {
                    id: warningColumn
                    x: 28
                    y: 8
                    width: parent.width - 38
                    spacing: 4
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        maximumLineCount: 3
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        text: App.microphoneWarning
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                        font.weight: Font.Medium
                    }
                    // Ask Windows / Settings, or give the microphone up for this recording.
                    Row {
                        spacing: 14
                        WarningLink {
                            objectName: "micAllow"
                            visible: App.microphoneState === "prompt"
                            text: qsTr("Allow microphone")
                            onClicked: App.fixMicrophone()
                        }
                        WarningLink {
                            objectName: "micWarningAction"
                            visible: App.microphoneWarningFixable
                            text: qsTr("Open Settings")
                            onClicked: App.fixMicrophone()
                        }
                        WarningLink {
                            objectName: "micCancel"
                            visible: App.microphoneState === "asking"
                            text: qsTr("Cancel")
                            onClicked: App.cancelMicrophoneRequest()
                        }
                        WarningLink {
                            objectName: "micRecordWithout"
                            visible: App.microphoneState !== "asking"
                            text: qsTr("Record without microphone")
                            onClicked: App.recordWithoutMicrophone()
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
                // Windows is being asked about the microphone: Record waits for its answer.
                readonly property bool waiting: !App.locked && App.captureMic && App.microphoneState === "asking"
                objectName: "recordKey"
                width: content.width
                height: 52
                opacity: waiting ? 0.6 : 1
                radius: 12
                gradient: Gradient {
                    GradientStop { position: 0; color: Qt.tint(Theme.graphiteRaised, Qt.rgba(1, 1, 1, 0.2)) }
                    GradientStop { position: 1; color: Qt.tint(Theme.graphite, Qt.rgba(1, 1, 1, 0.03)) }
                }
                scale: keyArea.pressed ? 0.98 : 1
                Behavior on scale { NumberAnimation { duration: 80 } }

                // The soft drop shadow of the Mac's key (black 18%, radius 4, 2 down): stacked translucent rounded rects.
                Repeater {
                    model: 3
                    Rectangle {
                        required property int index
                        readonly property real grow: (index + 1) * 1.1
                        z: -1
                        x: -grow
                        y: 2 - grow
                        width: recordKey.width + 2 * grow
                        height: recordKey.height + 2 * grow
                        radius: recordKey.radius + grow
                        color: Qt.rgba(0, 0, 0, Theme.dark ? 0.10 : 0.035)
                    }
                }

                activeFocusOnTab: true
                Keys.onSpacePressed: App.recordClicked()
                Keys.onReturnPressed: App.recordClicked()
                Rectangle {
                    anchors { fill: parent; margins: -4 }
                    radius: recordKey.radius + 4
                    color: "transparent"
                    border.width: 2
                    border.color: Qt.alpha(Theme.ink, 0.6)
                    visible: recordKey.activeFocus
                }

                Accessible.role: Accessible.Button
                Accessible.name: App.recording ? qsTr("Stop") : recordKey.waiting ? qsTr("Waiting for Windows") : qsTr("Record")
                Accessible.onPressAction: App.recordClicked()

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
                    width: shortcutChip.x - 48 - 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: recordKey.waiting ? qsTr("WAITING FOR WINDOWS…") : App.mode === 2 ? qsTr("RECORD VIDEO") : qsTr("RECORD")
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: 12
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
                    id: shortcutChip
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
                MouseArea { id: keyArea; anchors.fill: parent; onClicked: App.recordClicked() }
            }

            // 4. Flag tip (keeps its space in Video mode, so the panel never changes size). Like the Mac's: the
            // instruction in the text colour, the reason in grey.
            Row {
                objectName: "flagTip"
                width: content.width
                height: 44
                spacing: 6
                clip: true
                opacity: App.mode === 2 ? 0 : 1
                FlagGlyph { y: 2; size: 10; color: Theme.orange }
                Column {
                    width: parent.width - 16
                    spacing: 2
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        maximumLineCount: App.hotkeyProblem !== "" ? 3 : 2
                        elide: Text.ElideRight
                        textFormat: Text.StyledText
                        text: App.hotkeyProblem !== "" ? App.hotkeyProblem
                              : qsTr("To flag a problem, press <b>%1</b> while recording.").arg(App.flagShortcut)
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                    }
                    Text {
                        visible: App.hotkeyProblem === ""
                        width: parent.width
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        text: qsTr("Best way: it keeps open menus and dropdowns on screen.")
                        color: Theme.secondary
                        font.family: Theme.bodyFamily
                        font.pixelSize: 10
                    }
                }
            }

            // 4b. The latest brief (or Video-only recording), once there is one.
            Rectangle {
                id: latestCard
                objectName: "latestCard"
                visible: App.latestKind !== ""
                width: content.width
                height: latestColumn.implicitHeight + 24
                radius: 12
                color: Theme.faint
                border.width: 1
                border.color: Qt.alpha(Theme.ink, 0.08)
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
                            color: App.latestKind === "brief" ? Theme.green : Theme.secondary
                        }
                        LabelText {
                            objectName: "latestTitle"
                            text: App.latestKind === "video" ? qsTr("Latest video") : qsTr("Latest brief")
                            color: App.latestKind === "brief" ? Theme.green : Theme.secondary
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
                            primary: true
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
                    // Standalone Video-mode `.srt` subtitle status row (#14).
                    Item {
                        id: subtitleRow
                        objectName: "subtitleRow"
                        visible: App.latestKind === "video" && App.subtitleMessage !== ""
                        width: latestColumn.width
                        height: visible ? Math.max(subtitleNote.implicitHeight, subtitleActionButton.visible ? subtitleActionButton.height : 0) : 0
                        Text {
                            id: subtitleNote
                            objectName: "subtitleNote"
                            anchors {
                                left: parent.left
                                right: subtitleActionButton.visible ? subtitleActionButton.left : parent.right
                                rightMargin: subtitleActionButton.visible ? 8 : 0
                                verticalCenter: parent.verticalCenter
                            }
                            text: App.subtitleMessage
                            textFormat: Text.PlainText
                            wrapMode: Text.WordWrap
                            color: App.subtitleState === "failed" ? Theme.red : Theme.secondary
                            font.family: Theme.bodyFamily
                            font.pixelSize: 11
                        }
                        SmallButton {
                            id: subtitleActionButton
                            objectName: "subtitleActionButton"
                            visible: App.subtitleAction !== ""
                            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                            width: 88
                            height: 24
                            text: App.subtitleAction === "stop" ? qsTr("Stop")
                                : App.subtitleAction === "retry" ? qsTr("Try again")
                                : App.subtitleAction === "setup" ? qsTr("Open Setup")
                                : qsTr("Show in Folder")
                            onClicked: App.runSubtitleAction()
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
                MenuRow { width: parent.width; title: qsTr("Copy AI Prompt"); glyph: "copy"; onTriggered: App.copyPrompt() }
                MenuRow { width: parent.width; title: qsTr("Settings…"); glyph: "gear"; onTriggered: App.showSettings() }
                MenuRow { width: parent.width; title: qsTr("Quit ReelBrief"); glyph: "power"; onTriggered: App.quit() }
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
