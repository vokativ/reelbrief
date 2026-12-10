pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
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
        Text {
            anchors { left: parent.left; verticalCenter: parent.verticalCenter }
            text: qsTr("Screen or Device")
            textFormat: Text.PlainText
            color: Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 11
            font.weight: Font.Bold
        }
        Text {
            id: refreshLabel
            objectName: "refreshSources"
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            text: App.scanning ? qsTr("Scanning…") : qsTr("Refresh")
            color: App.scanning ? Theme.secondary : Theme.accent
            font.family: Theme.bodyFamily
            font.pixelSize: 11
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
            // The second line: what to do about a phone that is not ready, else a screen's size.
            readonly property string second: modelData.hint !== "" ? modelData.hint : modelData.detail
            objectName: "source:" + modelData.id
            width: picker.width
            height: row.second !== "" ? 38 : 26
            radius: 7
            // The Mac's source row: the chosen one has a light accent fill and a tick at the right.
            color: chosen ? Qt.alpha(Theme.accent, 0.10)
                          : (rowArea.containsMouse && usable && !App.locked ? Theme.faint : "transparent")
            border.width: 1
            border.color: chosen ? Qt.alpha(Theme.accent, 0.5) : "transparent"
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
            Accessible.description: row.second
            Accessible.checked: chosen
            Accessible.onPressAction: if (row.usable && !App.locked) App.selectSource(row.modelData.id)

            // A small drawing of what it is (a monitor or a phone), the title, and a tick when chosen.
            Item {
                id: glyph
                x: 10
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
                anchors { left: glyph.right; leftMargin: 8; right: parent.right; rightMargin: 30 }
                y: row.second !== "" ? 5 : Math.round((row.height - height) / 2)
                text: row.modelData.title
                elide: Text.ElideRight
                textFormat: Text.PlainText
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 12
                font.weight: Font.Normal
            }
            Shape {
                visible: row.chosen
                x: row.width - 22
                y: Math.round((row.height - 10) / 2)
                antialiasing: true
                ShapePath {
                    fillColor: "transparent"
                    strokeColor: Theme.accent
                    strokeWidth: 1.8
                    capStyle: ShapePath.RoundCap
                    joinStyle: ShapePath.RoundJoin
                    PathSvg { path: "M1 5.2 L4 8.2 L10 1.4" }
                }
            }
            Text {
                visible: row.second !== ""
                anchors { left: title.left; right: title.right }
                y: 21
                text: row.second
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
