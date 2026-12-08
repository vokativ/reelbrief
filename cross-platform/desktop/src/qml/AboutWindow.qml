import QtQuick
import ReelBrief

// The About dialog of the tray menu: name, version, who owns the code, the licence, and links to the
// licence texts. A normal window (it has a title bar and can be moved), light/dark like the panel.
// Tray hands in the version and the places to open: a file on this computer when the licence files
// shipped with the app are found, otherwise the page on GitHub.
Window {
    id: win

    required property string version
    required property url licenseUrl
    required property url noticeUrl
    required property url repoUrl

    readonly property int margin: 18

    width: 340
    height: content.implicitHeight + 2 * margin
    minimumWidth: width
    maximumWidth: width
    minimumHeight: height
    maximumHeight: height
    visible: false
    color: Theme.base
    flags: Qt.Dialog
    title: qsTr("About ReelBrief")

    Shortcut { sequence: "Escape"; onActivated: win.close() }

    Column {
        id: content
        objectName: "content"
        x: win.margin
        y: win.margin
        width: parent.width - 2 * win.margin
        spacing: 12

        // Header: the same mark as the panel, the name, the version.
        Item {
            width: content.width
            height: 40
            Rectangle {
                id: mark
                width: 40; height: 40; radius: 10
                gradient: Gradient {
                    GradientStop { position: 0; color: Theme.graphiteRaised }
                    GradientStop { position: 1; color: Theme.graphite }
                }
                Rectangle { anchors.centerIn: parent; width: 14; height: 14; radius: 7; color: Theme.rec }
            }
            Text {
                id: nameLabel
                anchors { left: mark.right; leftMargin: 12; top: parent.top; topMargin: 1 }
                text: "ReelBrief"
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 18
                font.weight: Font.Bold
            }
            LabelText {
                objectName: "version"
                anchors { left: nameLabel.left; bottom: parent.bottom; bottomMargin: 1 }
                text: qsTr("Version %1").arg(win.version)
                font.pixelSize: 10
            }
        }

        Rectangle { width: content.width; height: 1; color: Theme.hairline }

        Column {
            width: content.width
            spacing: 3
            Text {
                objectName: "copyright"
                text: "Copyright © 2026 Nemanja Grujicic"
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 12
            }
            Text {
                objectName: "license"
                text: qsTr("Apache License 2.0")
                color: Theme.secondary
                font.family: Theme.bodyFamily
                font.pixelSize: 12
            }
        }

        Rectangle { width: content.width; height: 1; color: Theme.hairline }

        Column {
            width: content.width
            spacing: 2
            MenuRow {
                objectName: "licenseRow"
                width: parent.width
                title: qsTr("License")
                hint: "LICENSE"
                onTriggered: Qt.openUrlExternally(win.licenseUrl)
            }
            MenuRow {
                objectName: "noticeRow"
                width: parent.width
                title: qsTr("Notice")
                hint: "NOTICE"
                onTriggered: Qt.openUrlExternally(win.noticeUrl)
            }
            MenuRow {
                objectName: "sourceRow"
                width: parent.width
                title: "github.com/vokativ/reelbrief"
                hint: qsTr("Source")
                onTriggered: Qt.openUrlExternally(win.repoUrl)
            }
        }
    }
}
