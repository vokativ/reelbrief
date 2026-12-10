pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// "Screen or Device", like the Mac popover's section: one row per thing that can be recorded (the screens, then
// every Android phone found by adb), a Refresh link, and a plain hint while no phone is shown. One row is chosen;
// the choice is locked while recording. A phone that is not ready (USB debugging not allowed yet) is dimmed and
// says what to do. The scan runs when the panel opens and on Refresh, and never blocks.
Column {
    id: picker
    objectName: "sourcePicker"
    spacing: 4

    Item {
        width: picker.width
        height: 16
        LabelText {
            anchors { left: parent.left; verticalCenter: parent.verticalCenter }
            text: qsTr("Screen or Device")
            font.pixelSize: 9
        }
        Text {
            id: refreshLabel
            objectName: "refreshSources"
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            text: App.scanning ? qsTr("Scanning…") : qsTr("Refresh")
            color: refreshArea.containsMouse && refreshArea.enabled ? Theme.ink : Theme.secondary
            font.family: Theme.bodyFamily
            font.pixelSize: 10
            font.underline: refreshArea.containsMouse && refreshArea.enabled
            opacity: App.locked ? 0.35 : 1
            Accessible.role: Accessible.Button
            Accessible.name: refreshLabel.text
            Accessible.onPressAction: if (refreshArea.enabled) App.refreshSources()
            MouseArea {
                id: refreshArea
                anchors { fill: parent; margins: -4 }
                enabled: !App.scanning && !App.locked
                hoverEnabled: true
                onClicked: App.refreshSources()
            }
        }
    }

    Repeater {
        model: App.sources
        Rectangle {
            id: row
            required property var modelData
            readonly property bool chosen: App.selectedSource === modelData.id
            readonly property bool usable: modelData.ready === true
            objectName: "source:" + modelData.id
            width: picker.width
            height: modelData.hint !== "" ? 38 : 26
            radius: 7
            color: chosen ? Qt.tint(Theme.base, Qt.alpha(Theme.ink, 0.09))
                          : (rowArea.containsMouse && usable && !App.locked ? Theme.faint : "transparent")
            border.width: chosen ? 1.5 : 1
            border.color: chosen ? Theme.ink : Qt.alpha(Theme.ink, 0.12)
            // Locked: the chosen one stays readable, the others fade. Not ready: dimmed, and it cannot be chosen.
            opacity: !usable ? 0.55 : (App.locked ? (chosen ? 0.75 : 0.35) : 1)

            activeFocusOnTab: usable && !App.locked
            Keys.onSpacePressed: if (row.usable && !App.locked) App.selectSource(row.modelData.id)
            Keys.onReturnPressed: if (row.usable && !App.locked) App.selectSource(row.modelData.id)
            Rectangle {
                anchors { fill: parent; margins: -3 }
                radius: row.radius + 3
                color: "transparent"
                border.width: 2
                border.color: Qt.alpha(Theme.ink, 0.6)
                visible: row.activeFocus
            }

            Accessible.role: Accessible.RadioButton
            Accessible.name: modelData.title
            Accessible.description: modelData.hint
            Accessible.checked: chosen
            Accessible.onPressAction: if (row.usable && !App.locked) App.selectSource(row.modelData.id)

            // A radio dot, then a small drawing of what it is (a monitor or a phone).
            Rectangle {
                id: dot
                x: 8
                y: 7
                width: 12; height: 12; radius: 6
                color: "transparent"
                border.width: 1.5
                border.color: row.chosen ? Theme.ink : Qt.alpha(Theme.ink, 0.4)
                Rectangle {
                    anchors.centerIn: parent
                    width: 6; height: 6; radius: 3
                    color: Theme.ink
                    visible: row.chosen
                }
            }
            Item {
                id: glyph
                x: 28
                y: 5
                width: 16; height: 16
                Rectangle {
                    visible: row.modelData.kind === "screen"
                    x: 1; y: 2; width: 14; height: 9; radius: 2
                    color: "transparent"
                    border.width: 1.5
                    border.color: Theme.ink
                }
                Rectangle {
                    visible: row.modelData.kind === "screen"
                    x: 5; y: 13; width: 6; height: 1.5; radius: 0.75
                    color: Theme.ink
                }
                Rectangle {
                    visible: row.modelData.kind === "phone"
                    x: 4; y: 0; width: 8; height: 15; radius: 2
                    color: "transparent"
                    border.width: 1.5
                    border.color: Theme.ink
                }
            }
            Text {
                id: title
                anchors { left: glyph.right; leftMargin: 8; right: parent.right; rightMargin: 8 }
                y: row.modelData.hint !== "" ? 5 : Math.round((row.height - height) / 2)
                text: row.modelData.title
                elide: Text.ElideRight
                textFormat: Text.PlainText
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 12
                font.weight: row.chosen ? Font.DemiBold : Font.Normal
            }
            Text {
                visible: row.modelData.hint !== ""
                anchors { left: title.left; right: title.right }
                y: 21
                text: row.modelData.hint
                elide: Text.ElideRight
                textFormat: Text.PlainText
                color: Theme.secondary
                font.family: Theme.bodyFamily
                font.pixelSize: 10
            }
            MouseArea {
                id: rowArea
                anchors.fill: parent
                hoverEnabled: true
                enabled: row.usable && !App.locked
                onClicked: App.selectSource(row.modelData.id)
            }
        }
    }

    Text {
        objectName: "phoneHint"
        visible: App.phoneHint !== ""
        width: picker.width
        topPadding: 2
        wrapMode: Text.WordWrap
        maximumLineCount: 3
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: App.phoneHint
        color: Theme.secondary
        font.family: Theme.bodyFamily
        font.pixelSize: 10
    }
    Text {
        objectName: "phoneSoundNote"
        visible: App.phoneSelected
        width: picker.width
        topPadding: 2
        wrapMode: Text.WordWrap
        maximumLineCount: 3
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: qsTr("A phone records no sound of its own. The Microphone switch records your voice on this computer.")
        color: Theme.secondary
        font.family: Theme.bodyFamily
        font.pixelSize: 10
    }
}
