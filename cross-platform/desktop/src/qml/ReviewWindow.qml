pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// "Check Your Notes": the notes of one finished brief, to fix words, leave notes out, and (when sorting is on) mark each
// as a Bug, Idea, Question or Works well. Save & Copy rewrites FEEDBACK.md through the engine, puts the AI prompt on
// the clipboard and closes; Skip closes without saving. The controller sets sessionDir before it shows the window.
Window {
    id: win

    property string sessionDir

    readonly property int margin: 20
    readonly property var kinds: [
        { value: "bug", title: qsTr("Bug") },
        { value: "idea", title: qsTr("Idea") },
        { value: "question", title: qsTr("Question") },
        { value: "praise", title: qsTr("Works well") }
    ]

    width: 780
    height: 640
    minimumWidth: 640
    minimumHeight: 480
    visible: false
    color: Theme.base
    title: qsTr("ReelBrief \u2014 Check Your Notes")

    // Shown again for the same brief: start from what is on disk, not from the last (skipped) edits.
    onVisibleChanged: if (visible) reviewModel.reload()

    ReviewModel {
        id: reviewModel
        sessionDir: win.sessionDir
    }

    // The notes are saved: the report and prompt now stand for this brief; the prompt goes on the clipboard.
    Connections {
        target: reviewModel
        function onSaved(report: string, prompt: string): void {
            App.briefReviewed(report, prompt)
            App.copyPrompt()
            win.close()
        }
    }

    Shortcut { sequence: "Escape"; enabled: !reviewModel.saving; onActivated: win.close() }
    Shortcut { sequence: "Ctrl+Return"; enabled: reviewModel.loaded && !reviewModel.saving; onActivated: reviewModel.save() }

    // Top: title, counts, the sorting switch.
    Column {
        id: header
        objectName: "top"
        x: win.margin
        y: win.margin
        width: win.width - 2 * win.margin
        spacing: 12

        Item {
            width: header.width
            height: Math.max(heading.height, stats.height)
            Column {
                id: heading
                width: parent.width - stats.width - 22
                spacing: 4
                Text {
                    text: qsTr("Check your notes")
                    textFormat: Text.PlainText
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 22
                    font.weight: Font.Bold
                }
                Text {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: qsTr("Optional. Remove anything that isn't feedback and fix words the transcript got wrong. Then copy the prompt for your AI assistant.")
                    textFormat: Text.PlainText
                    color: Theme.secondary
                    font.family: Theme.bodyFamily
                    font.pixelSize: 13
                }
            }
            Row {
                id: stats
                objectName: "stats"
                anchors.right: parent.right
                spacing: 18
                Repeater {
                    model: [
                        { value: String(reviewModel.activeCount), caption: reviewModel.activeCount === 1 ? qsTr("Note") : qsTr("Notes"), tint: Theme.ink },
                        { value: String(reviewModel.flaggedCount), caption: qsTr("Flagged"), tint: reviewModel.flaggedCount > 0 ? Theme.flag : Theme.secondary },
                        { value: reviewModel.duration, caption: qsTr("Length"), tint: Theme.secondary }
                    ]
                    Column {
                        id: stat
                        required property var modelData
                        spacing: 0
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: stat.modelData.value
                            textFormat: Text.PlainText
                            color: stat.modelData.tint
                            font.family: Theme.displayFamily
                            font.weight: Theme.displayWeight
                            font.pixelSize: 30
                        }
                        LabelText {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: stat.modelData.caption
                            font.pixelSize: 9
                        }
                    }
                }
            }
        }

        Item {
            width: header.width
            height: 24
            SettingsRow.ToggleSwitch {
                id: sortSwitch
                objectName: "sortSwitch"
                anchors.verticalCenter: parent.verticalCenter
                label: qsTr("Sort notes into types")
                checked: Prefs.sortNotesIntoTypes
                onToggled: Prefs.sortNotesIntoTypes = !Prefs.sortNotesIntoTypes
            }
            Text {
                anchors { left: sortSwitch.right; leftMargin: 10; verticalCenter: parent.verticalCenter }
                text: qsTr("Sort notes into types (Bug, Idea, Question, Works well)")
                textFormat: Text.PlainText
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 13
            }
            Text {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                visible: Prefs.sortNotesIntoTypes && reviewModel.suggesting
                text: qsTr("Sorting on this computer\u2026")
                textFormat: Text.PlainText
                color: Theme.secondary
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }
        }

        Item {
            objectName: "suggestionNote"
            visible: Prefs.sortNotesIntoTypes && reviewModel.suggestionCount > 0
            width: header.width
            height: visible ? 28 : 0
            Text {
                anchors { left: parent.left; right: acceptAll.left; rightMargin: 12; verticalCenter: parent.verticalCenter }
                text: qsTr("Suggested a type for %n note(s), on this computer. Tap a suggested type to keep it, or choose your own: your choice always wins.", "", reviewModel.suggestionCount)
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                maximumLineCount: 2
                elide: Text.ElideRight
                color: Theme.secondary
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }
            SettingsRow.ActionButton {
                id: acceptAll
                objectName: "acceptAll"
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                height: 26
                text: qsTr("Keep all suggestions")
                onClicked: reviewModel.acceptAllSuggestions()
            }
        }
    }

    Rectangle {
        id: topLine
        anchors { left: parent.left; right: parent.right; top: header.bottom; topMargin: 12 }
        height: 1
        color: Theme.hairline
    }

    // The notes.
    ListView {
        id: list
        objectName: "notes"
        // The margin is here because a ListView sets its delegates' x itself.
        anchors { left: parent.left; leftMargin: win.margin; right: parent.right; top: topLine.bottom; bottom: footerBar.top }
        clip: true
        spacing: 12
        topMargin: 14
        bottomMargin: 14
        boundsBehavior: Flickable.StopAtBounds
        model: reviewModel

        delegate: Rectangle {
            id: card

            required property int index
            required property int noteNumber
            required property string timeText
            required property string text
            required property string kind
            required property string kindSource
            required property bool removed
            required property string suggestedKind
            required property url thumbnail
            required property int shotCount
            required property bool flagged
            required property var shots
            required property string shotBadge

            property int shotIndex: 0
            readonly property int safeShotIndex: shots.length > 0 ? Math.max(0, Math.min(shotIndex, shots.length - 1)) : 0
            readonly property url currentShotUrl: shots.length > 0 ? shots[safeShotIndex].url : thumbnail
            readonly property string currentShotBadge: shots.length > 0 ? shots[safeShotIndex].badge : shotBadge
            onShotsChanged: shotIndex = 0

            width: list.width - win.margin
            height: Math.max(pictureColumn.implicitHeight, details.height) + 24
            radius: 10
            color: Theme.faint
            border.width: 1
            border.color: Theme.hairline

            // What this brief's pictures for the note look like (with < 1 / N > switcher when there are multiple).
            Column {
                id: pictureColumn
                x: 12
                y: 12
                width: 180
                spacing: 6

                Rectangle {
                    id: picture
                    width: 180
                    height: 112
                    radius: 6
                    clip: true
                    color: Qt.alpha(Theme.ink, 0.06)
                    border.width: 1
                    border.color: Theme.hairline
                    opacity: card.removed ? 0.45 : 1
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Open screenshot for note %1").arg(card.noteNumber)
                    Accessible.onPressAction: if (card.currentShotUrl.toString() !== "") reviewModel.openShot(card.currentShotUrl)
                    Image {
                        anchors.fill: parent
                        source: card.currentShotUrl
                        asynchronous: true
                        fillMode: Image.PreserveAspectFit
                        sourceSize.width: 360
                        visible: status === Image.Ready
                    }
                    Rectangle {
                        objectName: "shotBadge"
                        visible: card.currentShotBadge !== "" && card.currentShotUrl.toString() !== ""
                        x: 6
                        y: 6
                        width: badgeText.implicitWidth + 10
                        height: badgeText.implicitHeight + 4
                        radius: 4
                        color: Qt.rgba(0.08, 0.08, 0.09, 0.8)
                        Text {
                            id: badgeText
                            anchors.centerIn: parent
                            text: card.currentShotBadge
                            textFormat: Text.PlainText
                            color: "#FFFFFF"
                            font.family: Theme.labelFamily
                            font.pixelSize: 8
                            font.weight: Font.Bold
                        }
                    }
                    LabelText {
                        anchors.centerIn: parent
                        visible: card.currentShotUrl.toString() === ""
                        text: qsTr("No picture")
                        font.pixelSize: 9
                    }
                    MouseArea {
                        anchors.fill: parent
                        enabled: card.currentShotUrl.toString() !== ""
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: reviewModel.openShot(card.currentShotUrl)
                    }
                }

                Item {
                    id: shotSwitcher
                    objectName: "shotSwitcher"
                    visible: card.shots.length > 1
                    width: 180
                    height: visible ? 22 : 0

                    Rectangle {
                        id: prevShotBtn
                        objectName: "prevShot"
                        anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                        width: 28
                        height: 22
                        radius: 5
                        color: prevArea.containsMouse ? Qt.alpha(Theme.ink, 0.14) : Theme.base
                        border.width: 1
                        border.color: Theme.hairline
                        activeFocusOnTab: true
                        Keys.onSpacePressed: card.shotIndex = (card.safeShotIndex - 1 + card.shots.length) % card.shots.length
                        Keys.onReturnPressed: card.shotIndex = (card.safeShotIndex - 1 + card.shots.length) % card.shots.length
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Previous screenshot")
                        Accessible.onPressAction: card.shotIndex = (card.safeShotIndex - 1 + card.shots.length) % card.shots.length
                        Text {
                            anchors.centerIn: parent
                            text: "\u2039"
                            textFormat: Text.PlainText
                            color: Theme.ink
                            font.family: Theme.bodyFamily
                            font.pixelSize: 14
                        }
                        MouseArea {
                            id: prevArea
                            anchors.fill: parent
                            hoverEnabled: true
                            onClicked: card.shotIndex = (card.safeShotIndex - 1 + card.shots.length) % card.shots.length
                        }
                    }
                    LabelText {
                        id: shotCounter
                        objectName: "shotCounter"
                        anchors.centerIn: parent
                        text: qsTr("%1 / %2").arg(card.safeShotIndex + 1).arg(card.shots.length)
                        font.pixelSize: 10
                        font.weight: Font.Bold
                    }
                    Rectangle {
                        id: nextShotBtn
                        objectName: "nextShot"
                        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                        width: 28
                        height: 22
                        radius: 5
                        color: nextArea.containsMouse ? Qt.alpha(Theme.ink, 0.14) : Theme.base
                        border.width: 1
                        border.color: Theme.hairline
                        activeFocusOnTab: true
                        Keys.onSpacePressed: card.shotIndex = (card.safeShotIndex + 1) % card.shots.length
                        Keys.onReturnPressed: card.shotIndex = (card.safeShotIndex + 1) % card.shots.length
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Next screenshot")
                        Accessible.onPressAction: card.shotIndex = (card.safeShotIndex + 1) % card.shots.length
                        Text {
                            anchors.centerIn: parent
                            text: "\u203A"
                            textFormat: Text.PlainText
                            color: Theme.ink
                            font.family: Theme.bodyFamily
                            font.pixelSize: 14
                        }
                        MouseArea {
                            id: nextArea
                            anchors.fill: parent
                            hoverEnabled: true
                            onClicked: card.shotIndex = (card.safeShotIndex + 1) % card.shots.length
                        }
                    }
                }
            }

            Column {
                id: details
                x: 204
                y: 12
                width: card.width - 216
                spacing: 8

                Item {
                    width: parent.width
                    height: 30
                    Row {
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: String(card.noteNumber)
                            textFormat: Text.PlainText
                            color: Theme.ink
                            font.family: Theme.displayFamily
                            font.weight: Theme.displayWeight
                            font.pixelSize: 24
                        }
                        LabelText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: card.timeText
                            font.weight: Font.Bold
                        }
                        Row {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: card.flagged
                            spacing: 3
                            FlagGlyph { anchors.verticalCenter: parent.verticalCenter; size: 9 }
                            LabelText {
                                text: qsTr("Flagged")
                                color: Theme.flag
                                font.pixelSize: 9
                                font.weight: Font.Bold
                            }
                        }
                        LabelText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: card.shotCount === 1 ? qsTr("1 picture") : qsTr("%1 pictures").arg(card.shotCount)
                            font.pixelSize: 9
                            opacity: 0.8
                        }
                    }
                    SettingsRow.ActionButton {
                        objectName: "removeButton"
                        anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                        height: 26
                        enabled: !reviewModel.saving
                        text: card.removed ? qsTr("Restore") : qsTr("Remove")
                        onClicked: card.removed ? reviewModel.restore(card.index) : reviewModel.setRemoved(card.index, true)
                    }
                }

                // What was said: edit it in place. The model hears about it as the user types.
                Rectangle {
                    width: parent.width
                    height: Math.max(40, edit.contentHeight + 16)
                    radius: 8
                    color: Theme.base
                    border.width: 1
                    border.color: edit.activeFocus ? Qt.alpha(Theme.ink, 0.6) : Theme.hairline
                    opacity: card.removed ? 0.45 : 1
                    TextEdit {
                        id: edit
                        x: 10
                        y: 8
                        width: parent.width - 20
                        wrapMode: TextEdit.Wrap
                        selectByMouse: true
                        readOnly: card.removed || reviewModel.saving
                        text: card.text
                        textFormat: TextEdit.PlainText
                        color: Theme.ink
                        selectionColor: Qt.alpha(Theme.screen, 0.45)
                        selectedTextColor: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 13
                        onTextChanged: if (activeFocus) reviewModel.setText(card.index, text)
                        Accessible.name: qsTr("What you said in note %1").arg(card.noteNumber)
                    }
                    Text {
                        x: 10
                        y: 8
                        width: parent.width - 20
                        visible: edit.text === "" && !edit.activeFocus
                        text: qsTr("Flagged without speaking \u2014 add a note (optional)")
                        textFormat: Text.PlainText
                        color: Theme.secondary
                        font.family: Theme.bodyFamily
                        font.pixelSize: 13
                    }
                }

                // Type chips (only when sorting is on): the picked one is outlined; a suggested one carries its label
                // and is kept with a tap.
                Row {
                    objectName: "kindRow"
                    visible: Prefs.sortNotesIntoTypes
                    spacing: 6
                    enabled: !card.removed && !reviewModel.saving
                    opacity: card.removed ? 0.45 : 1
                    Repeater {
                        model: win.kinds
                        SettingsRow.Choice {
                            id: chip
                            required property var modelData
                            title: modelData.title
                            selected: card.kind === modelData.value
                            suggested: card.kind === "" && card.suggestedKind === modelData.value
                            onPicked: {
                                if (chip.suggested)
                                    reviewModel.acceptSuggestion(card.index)
                                else
                                    reviewModel.setKind(card.index, chip.selected ? "" : modelData.value)
                            }
                        }
                    }
                    LabelText {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: card.kind !== "" && card.kindSource === "model"
                        text: qsTr("Suggested")
                        color: Theme.screen
                        font.pixelSize: 9
                        font.weight: Font.Bold
                    }
                }
            }
        }

        // Nothing to list: loading failed, or the recording had no notes.
        Text {
            objectName: "emptyNote"
            visible: list.count === 0
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: win.margin }
            wrapMode: Text.WordWrap
            text: reviewModel.error !== "" ? reviewModel.error
                  : reviewModel.loaded ? qsTr("No notes were found in this recording. Was the microphone on? You can also press %1 while recording to flag moments.").arg(App.flagShortcut)
                  : qsTr("There is nothing to check yet.")
            textFormat: Text.PlainText
            color: Theme.secondary
            font.family: Theme.bodyFamily
            font.pixelSize: 13
        }
    }

    // A thin scroll bar for the list.
    Rectangle {
        visible: list.contentHeight > list.height + 1
        x: list.x + list.width - width - 3
        y: list.y + 3 + list.visibleArea.yPosition * (list.height - 6)
        width: 6
        height: Math.max(24, list.visibleArea.heightRatio * (list.height - 6))
        radius: 3
        color: Qt.alpha(Theme.ink, 0.28)
    }

    // Bottom: the "show this every time" switch, what went wrong, and the buttons.
    Item {
        id: footerBar
        objectName: "footer"
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: 64
        Rectangle {
            anchors { left: parent.left; right: parent.right; top: parent.top }
            height: 1
            color: Theme.hairline
        }

        SettingsRow.CheckBox {
            anchors { left: parent.left; leftMargin: win.margin; verticalCenter: parent.verticalCenter }
            text: qsTr("Show this after every recording")
            checked: Prefs.reviewAfterRecording
            onToggled: Prefs.reviewAfterRecording = !Prefs.reviewAfterRecording
        }
        Row {
            anchors { right: parent.right; rightMargin: win.margin; verticalCenter: parent.verticalCenter }
            spacing: 10
            Text {
                objectName: "saveError"
                anchors.verticalCenter: parent.verticalCenter
                visible: reviewModel.loaded && reviewModel.error !== ""
                width: visible ? Math.min(implicitWidth, 300) : 0
                text: reviewModel.error
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                maximumLineCount: 3
                elide: Text.ElideRight
                color: Theme.rec
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }
            SettingsRow.ActionButton {
                text: qsTr("Open Folder")
                enabled: win.sessionDir !== ""
                onClicked: Qt.openUrlExternally(SetupCheck.urlOf(win.sessionDir))
            }
            SettingsRow.ActionButton {
                objectName: "skipButton"
                text: qsTr("Skip")
                enabled: !reviewModel.saving
                onClicked: win.close()
            }
            SettingsRow.ActionButton {
                objectName: "saveButton"
                primary: true
                enabled: reviewModel.loaded && !reviewModel.saving
                text: reviewModel.saving ? qsTr("Saving\u2026") : qsTr("Save & Copy AI Prompt")
                onClicked: reviewModel.save()
            }
        }
    }
}
