import QtQuick
import QtQuick.Dialogs
import ReelBrief

// One setting, the way Setup and Settings show it: a title and a plain sentence on the left, its control on the right
// (or under the text when `stacked`). The control is whatever is put inside the row.
//
// The controls of Setup, Settings, Check Your Notes and the recording prompt live here too, as inline components,
// so every window looks and behaves the same: SettingsRow.ToggleSwitch, .ActionButton, .Choice, .CheckBox,
// .FolderField, .HintBox, .CheckLine.
Item {
    id: row

    property string title
    property string description
    // The control goes under the text and takes the full width, for wide things like a list or a folder.
    property bool stacked: false
    default property alias control: slot.data

    implicitWidth: 400
    implicitHeight: stacked ? texts.height + (slot.height > 0 ? 8 + slot.height : 0) : Math.max(texts.height, slot.height)

    Column {
        id: texts
        width: row.stacked ? row.width : row.width - slot.width - (slot.width > 0 ? 16 : 0)
        spacing: 2
        Text {
            width: parent.width
            visible: row.title !== ""
            text: row.title
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 13
        }
        Text {
            width: parent.width
            visible: row.description !== ""
            text: row.description
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            color: Theme.secondary
            font.family: Theme.bodyFamily
            font.pixelSize: 11
        }
    }
    Item {
        id: slot
        x: row.stacked ? 0 : row.width - width
        y: row.stacked ? texts.height + 8 : (row.implicitHeight - height) / 2
        width: row.stacked ? row.width : childrenRect.width
        height: childrenRect.height
    }

    // --- Controls -------------------------------------------------------------------------------------------------

    // On/off, like the sound switches of the panel. Space toggles when it has focus.
    component ToggleSwitch: Item {
        id: sw

        property bool checked: false
        property string label
        signal toggled()

        implicitWidth: 34
        implicitHeight: 20
        width: implicitWidth
        height: implicitHeight

        activeFocusOnTab: true
        Keys.onSpacePressed: sw.toggled()
        Rectangle {
            anchors { fill: parent; margins: -3 }
            radius: 13
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(Theme.ink, 0.6)
            visible: sw.activeFocus
        }

        Accessible.role: Accessible.CheckBox
        Accessible.name: sw.label
        Accessible.checked: sw.checked
        Accessible.onToggleAction: sw.toggled()
        Accessible.onPressAction: sw.toggled()

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: sw.checked ? Theme.ink : Qt.alpha(Theme.ink, 0.18)
            Rectangle {
                x: sw.checked ? parent.width - width - 3 : 3
                anchors.verticalCenter: parent.verticalCenter
                width: 14; height: 14; radius: 7
                color: sw.checked ? Theme.base : Qt.alpha(Theme.ink, 0.55)
            }
        }
        MouseArea {
            anchors.fill: parent
            onClicked: sw.toggled()
        }
    }

    // A small box with a label, for "Don't ask next time".
    component CheckBox: Item {
        id: box

        property string text
        property bool checked: false
        signal toggled()

        implicitWidth: boxLabel.x + boxLabel.implicitWidth
        implicitHeight: 20

        activeFocusOnTab: true
        Keys.onSpacePressed: box.toggled()
        Rectangle {
            anchors { fill: parent; margins: -3 }
            radius: 7
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(Theme.ink, 0.6)
            visible: box.activeFocus
        }

        Accessible.role: Accessible.CheckBox
        Accessible.name: box.text
        Accessible.checked: box.checked
        Accessible.onToggleAction: box.toggled()
        Accessible.onPressAction: box.toggled()

        Rectangle {
            id: mark
            anchors.verticalCenter: parent.verticalCenter
            width: 16; height: 16; radius: 4
            color: box.checked ? Theme.ink : "transparent"
            border.width: 1.5
            border.color: box.checked ? Theme.ink : Qt.alpha(Theme.ink, 0.45)
            Text {
                anchors.centerIn: parent
                visible: box.checked
                text: "\u2713"
                textFormat: Text.PlainText
                color: Theme.base
                font.family: Theme.bodyFamily
                font.pixelSize: 11
                font.weight: Font.Bold
            }
        }
        Text {
            id: boxLabel
            x: mark.width + 8
            anchors.verticalCenter: parent.verticalCenter
            text: box.text
            textFormat: Text.PlainText
            color: Theme.secondary
            font.family: Theme.bodyFamily
            font.pixelSize: 12
        }
        MouseArea {
            anchors.fill: parent
            onClicked: box.toggled()
        }
    }

    // A push button. `primary` is the dark graphite key of the panel (the one thing to do); the others are quiet.
    component ActionButton: Rectangle {
        id: btn

        property string text
        property bool primary: false
        signal clicked()

        implicitWidth: btnLabel.implicitWidth + 28
        implicitHeight: 30
        radius: 8
        color: primary ? Qt.tint(Theme.graphiteRaised, Qt.rgba(1, 1, 1, btnMouse.containsMouse ? 0.12 : 0.03))
                       : btnMouse.containsMouse ? Qt.alpha(Theme.ink, 0.1) : Theme.faint
        border.width: 1
        border.color: primary ? Qt.alpha(Theme.ink, 0.0) : Theme.hairline
        opacity: enabled ? 1 : 0.4

        activeFocusOnTab: true
        Keys.onSpacePressed: if (btn.enabled) btn.clicked()
        Keys.onReturnPressed: if (btn.enabled) btn.clicked()
        Keys.onEnterPressed: if (btn.enabled) btn.clicked()
        Rectangle {
            anchors { fill: parent; margins: -3 }
            radius: btn.radius + 3
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(Theme.ink, 0.6)
            visible: btn.activeFocus
        }

        Accessible.role: Accessible.Button
        Accessible.name: btn.text
        Accessible.onPressAction: if (btn.enabled) btn.clicked()

        Text {
            id: btnLabel
            anchors.centerIn: parent
            text: btn.text
            textFormat: Text.PlainText
            color: btn.primary ? Theme.textOnGraphite : Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 12
            font.weight: btn.primary ? Font.Bold : Font.Medium
        }
        MouseArea {
            id: btnMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: btn.enabled
            onClicked: btn.clicked()
        }
    }

    // One of a few choices (Low / Medium / High, Bug / Idea / ...). The picked one has a strong outline, like the
    // mode cards. `suggested` outlines a choice nobody has picked yet in colour, with "(suggested)" after it.
    component Choice: Rectangle {
        id: choice

        property string title
        property string caption
        property bool selected: false
        property bool suggested: false
        signal picked()

        implicitWidth: Math.max(choiceTitle.implicitWidth, choiceCaption.implicitWidth) + 20
        implicitHeight: caption !== "" ? 44 : 28
        radius: 8
        color: selected ? Qt.alpha(Theme.ink, 0.09) : Theme.faint
        border.width: selected ? 2 : 1
        border.color: selected ? Theme.ink : suggested ? Theme.screen : Qt.alpha(Theme.ink, 0.12)
        opacity: enabled ? 1 : 0.4

        activeFocusOnTab: true
        Keys.onSpacePressed: if (choice.enabled) choice.picked()
        Rectangle {
            anchors { fill: parent; margins: -3 }
            radius: choice.radius + 3
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(Theme.ink, 0.6)
            visible: choice.activeFocus
        }

        Accessible.role: Accessible.RadioButton
        Accessible.name: choice.suggested ? qsTr("%1 (suggested)").arg(choice.title) : choice.title
        Accessible.description: choice.caption
        Accessible.checked: choice.selected
        Accessible.onPressAction: if (choice.enabled) choice.picked()

        Column {
            anchors.centerIn: parent
            spacing: 1
            Text {
                id: choiceTitle
                anchors.horizontalCenter: parent.horizontalCenter
                text: choice.suggested ? qsTr("%1 (suggested)").arg(choice.title) : choice.title
                textFormat: Text.PlainText
                color: choice.suggested ? Theme.screen : Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 12
                font.weight: choice.selected ? Font.Bold : Font.Medium
            }
            Text {
                id: choiceCaption
                anchors.horizontalCenter: parent.horizontalCenter
                visible: choice.caption !== ""
                text: choice.caption
                textFormat: Text.PlainText
                color: Theme.secondary
                font.family: Theme.bodyFamily
                font.pixelSize: 10
            }
        }
        MouseArea {
            anchors.fill: parent
            enabled: choice.enabled
            onClicked: choice.picked()
        }
    }

    // A folder: where it is, and a button that opens the system's folder chooser. chosen(path) when the user picked one.
    component FolderField: Item {
        id: field

        property string path
        property string dialogTitle
        signal chosen(string folder)

        implicitWidth: 300
        implicitHeight: 30

        Rectangle {
            anchors { left: parent.left; right: change.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
            height: parent.height
            radius: 8
            color: Theme.faint
            border.width: 1
            border.color: Theme.hairline
            Text {
                anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                verticalAlignment: Text.AlignVCenter
                text: SetupCheck.displayPath(field.path)
                textFormat: Text.PlainText
                elide: Text.ElideMiddle
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 12
            }
        }
        ActionButton {
            id: change
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            text: qsTr("Change\u2026")
            onClicked: dialog.open()
        }
        FolderDialog {
            id: dialog
            title: field.dialogTitle
            currentFolder: SetupCheck.urlOf(field.path)
            onAccepted: field.chosen(SetupCheck.pathOf(dialog.selectedFolder))
        }
    }

    // What to do about something that is missing: a command or a sentence the user can select and copy.
    component HintBox: Rectangle {
        id: hintBox

        property string text

        implicitWidth: 300
        implicitHeight: Math.max(hintEdit.height, copyButton.height) + 16
        radius: 8
        color: Theme.faint
        border.width: 1
        border.color: Theme.hairline

        TextEdit {
            id: hintEdit
            x: 10
            y: 8
            width: hintBox.width - copyButton.width - 30
            readOnly: true
            selectByMouse: true
            wrapMode: TextEdit.Wrap
            text: hintBox.text
            textFormat: TextEdit.PlainText
            color: Theme.ink
            selectionColor: Qt.alpha(Theme.screen, 0.45)
            selectedTextColor: Theme.ink
            font.family: Theme.labelFamily
            font.pixelSize: 11
        }
        ActionButton {
            id: copyButton
            anchors { right: parent.right; rightMargin: 8; top: parent.top; topMargin: 8 }
            height: 24
            text: qsTr("Copy")
            onClicked: {
                hintEdit.selectAll()
                hintEdit.copy()
                hintEdit.deselect()
            }
        }
    }

    // A one-line status that folds what is fine: a dot (green with a tick when fine, orange when something needs doing),
    // a title, a short detail, and whatever is put inside (a button) at the right.
    component CheckLine: Item {
        id: line

        property string title
        property string detail
        property bool ok: false
        default property alias action: actionSlot.data

        implicitWidth: 400
        implicitHeight: Math.max(22, actionSlot.height)

        Rectangle {
            id: dot
            anchors.verticalCenter: parent.verticalCenter
            width: 16; height: 16; radius: 8
            color: line.ok ? Theme.ready : Theme.flag
            Text {
                anchors.centerIn: parent
                text: line.ok ? "\u2713" : "!"
                textFormat: Text.PlainText
                color: Theme.graphite
                font.family: Theme.bodyFamily
                font.pixelSize: 10
                font.weight: Font.Bold
            }
        }
        Text {
            id: lineTitle
            anchors { left: dot.right; leftMargin: 8; verticalCenter: parent.verticalCenter }
            text: line.title
            textFormat: Text.PlainText
            color: Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 13
            font.weight: Font.Medium
        }
        Text {
            anchors {
                left: lineTitle.right; leftMargin: 8
                right: actionSlot.left; rightMargin: actionSlot.width > 0 ? 8 : 0
                verticalCenter: parent.verticalCenter
            }
            text: line.detail
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.secondary
            font.family: Theme.bodyFamily
            font.pixelSize: 12
        }
        Item {
            id: actionSlot
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            width: childrenRect.width
            height: childrenRect.height
        }
    }

    // A short list to pick one entry from (a language, an app). `options` is [{value, label}]; `current` is the value
    // that is picked now. Up/Down move the pick while it has focus; picked(value) is what the user chose.
    component ListPicker: Rectangle {
        id: picker

        property var options: []
        property string current
        signal picked(string value)

        function indexOfCurrent(): int {
            for (let i = 0; i < picker.options.length; ++i) {
                if (picker.options[i].value === picker.current)
                    return i
            }
            return -1
        }
        function step(by: int): void {
            const next = Math.max(0, Math.min(picker.options.length - 1, picker.indexOfCurrent() + by))
            if (picker.options.length > 0)
                picker.picked(picker.options[next].value)
        }

        implicitWidth: 300
        implicitHeight: 160
        radius: 8
        color: Theme.faint
        border.width: 1
        border.color: Theme.hairline
        clip: true

        activeFocusOnTab: true
        Keys.onUpPressed: picker.step(-1)
        Keys.onDownPressed: picker.step(1)
        Rectangle {
            anchors { fill: parent; margins: -3 }
            radius: picker.radius + 3
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(Theme.ink, 0.6)
            visible: picker.activeFocus
        }

        // The row under the pointer (-1: none).
        property int hoverIndex: -1

        ListView {
            id: list
            anchors { fill: parent; margins: 4 }
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: picker.options
            currentIndex: picker.indexOfCurrent()
            onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
            Component.onCompleted: if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)

            // The row under the pointer (children of a list live in its content, so it scrolls with the rows).
            Rectangle {
                visible: picker.hoverIndex >= 0 && picker.hoverIndex !== list.currentIndex
                y: picker.hoverIndex * 28
                width: list.width - 8
                height: 28
                radius: 6
                color: Theme.faint
            }

            delegate: Rectangle {
                id: entry
                required property var modelData
                width: ListView.view.width - 8
                height: 28
                radius: 6
                color: ListView.isCurrentItem ? Qt.alpha(Theme.ink, 0.1) : "transparent"
                Accessible.role: Accessible.RadioButton
                Accessible.name: entry.modelData.label
                Accessible.checked: ListView.isCurrentItem
                Text {
                    anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                    verticalAlignment: Text.AlignVCenter
                    text: entry.modelData.label
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 12
                    font.weight: entry.ListView.isCurrentItem ? Font.Bold : Font.Normal
                }
            }
        }
        // Click and hover for every row at once; the wheel and the keys still reach the list.
        MouseArea {
            anchors.fill: list
            hoverEnabled: true
            function rowAt(x: real, y: real): int {
                return list.indexAt(x + list.contentX, y + list.contentY)
            }
            onPositionChanged: mouse => picker.hoverIndex = rowAt(mouse.x, mouse.y)
            onExited: picker.hoverIndex = -1
            onClicked: mouse => {
                const row = rowAt(mouse.x, mouse.y)
                if (row >= 0 && row < picker.options.length)
                    picker.picked(picker.options[row].value)
            }
        }
        // A thin scroll bar when the list is longer than the box.
        Rectangle {
            visible: list.contentHeight > list.height + 1
            x: picker.width - width - 2
            y: 4 + list.visibleArea.yPosition * (picker.height - 8)
            width: 4
            height: Math.max(20, list.visibleArea.heightRatio * (picker.height - 8))
            radius: 2
            color: Qt.alpha(Theme.ink, 0.3)
        }
    }
}
