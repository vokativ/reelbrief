pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Dialogs
import ReelBrief

// "Save to": the folder the notes go in (Video mode: the folder the video goes in), with a menu: the projects used
// lately (Prefs.recentProjects), "Choose Folder…" (a folder dialog) and the default folder. The menu is drawn in
// `overlay` (an item of the panel that covers the whole window), so it can reach over what is below this row.
// Locked while recording or while the notes are being made, like the Mac's Change… button.
Item {
    id: picker
    objectName: "projectPicker"

    // The panel's full-window item the menu is drawn in.
    property Item overlay: null
    property bool open: false
    // The folder dialog (made the first time it is needed).
    property var dialog: null
    // True while something of this picker is on screen that takes the focus away from the panel: the panel must not
    // close then.
    readonly property bool busy: open || (dialog !== null && dialog.visible)
    readonly property bool video: App.mode === 2
    readonly property string folder: video ? App.videosFolder : App.saveFolder
    readonly property bool editable: !App.locked && !App.processing
    readonly property int rowHeight: 30

    function folderName(path) {
        const parts = path.replace(/\\/g, "/").split("/").filter(p => p !== "")
        return parts.length > 0 ? parts[parts.length - 1] : path
    }
    function parentPath(path) {
        const parts = path.replace(/\\/g, "/").split("/").filter(p => p !== "")
        parts.pop()
        return parts.join("/")
    }
    function samePath(a, b) {
        return a.replace(/\\/g, "/").replace(/\/+$/, "").toLowerCase() === b.replace(/\\/g, "/").replace(/\/+$/, "").toLowerCase()
    }
    function choose(path) {
        open = false
        if (video)
            App.videosFolder = path
        else
            App.saveFolder = path
    }
    function chooseFolder() {
        open = false
        if (!dialog)
            dialog = dialogComponent.createObject(picker)
        const here = folder.replace(/\\/g, "/")
        dialog.currentFolder = (here.startsWith("/") ? "file://" : "file:///") + here
        dialog.open()
    }

    Component {
        id: dialogComponent
        FolderDialog {
            title: picker.video ? qsTr("Choose Where to Save Videos") : qsTr("Choose Where to Save")
            onAccepted: {
                if (picker.video)
                    App.useVideosFolder(selectedFolder)
                else
                    App.useSaveFolder(selectedFolder)
            }
        }
    }

    implicitWidth: 304
    implicitHeight: rowHeight + 4 + 28

    // The field: "SAVE TO", a folder, its name and a chevron.
    LabelText {
        id: caption
        anchors { left: parent.left; verticalCenter: field.verticalCenter }
        text: qsTr("Save to")
        font.pixelSize: 9
        opacity: picker.editable ? 1 : 0.5
    }
    Rectangle {
        id: field
        objectName: "projectField"
        x: 52
        width: picker.width - x
        height: picker.rowHeight
        radius: 8
        color: fieldArea.containsMouse && picker.editable ? Theme.hairline : Theme.faint
        border.width: 1
        border.color: picker.open ? Theme.accent : Qt.alpha(Theme.ink, 0.18)
        opacity: picker.editable ? 1 : 0.5

        activeFocusOnTab: picker.editable
        Keys.onSpacePressed: if (picker.editable) picker.open = !picker.open
        Keys.onReturnPressed: if (picker.editable) picker.open = !picker.open
        Rectangle {
            anchors { fill: parent; margins: -3 }
            radius: field.radius + 3
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(Theme.ink, 0.6)
            visible: field.activeFocus
        }

        Accessible.role: Accessible.Button
        Accessible.name: qsTr("Save to %1").arg(picker.folderName(picker.folder))
        Accessible.description: picker.folder
        Accessible.onPressAction: if (picker.editable) picker.open = !picker.open

        // A small folder.
        Item {
            id: folderGlyph
            x: 10
            anchors.verticalCenter: parent.verticalCenter
            width: 16; height: 12
            Rectangle { x: 0; y: 0; width: 7; height: 4; radius: 1.5; color: Theme.folder }
            Rectangle { x: 0; y: 2; width: 16; height: 10; radius: 2; color: Theme.folder }
        }
        Text {
            id: nameLabel
            objectName: "projectName"
            anchors { left: folderGlyph.right; leftMargin: 8; right: chevron.left; rightMargin: 6; verticalCenter: parent.verticalCenter }
            text: picker.folderName(picker.folder)
            elide: Text.ElideMiddle
            textFormat: Text.PlainText
            color: Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 12
            font.weight: Font.DemiBold
        }
        // A chevron that points down, drawn with two strokes.
        Item {
            id: chevron
            anchors { right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
            width: 10; height: 6
            rotation: picker.open ? 180 : 0
            Rectangle { x: 0; y: 1; width: 6.4; height: 1.5; radius: 0.75; rotation: 40; transformOrigin: Item.Left; color: Theme.secondary }
            Rectangle { x: 5; y: 5; width: 6.4; height: 1.5; radius: 0.75; rotation: -40; transformOrigin: Item.Left; color: Theme.secondary }
        }
        MouseArea {
            id: fieldArea
            anchors.fill: parent
            hoverEnabled: true
            enabled: picker.editable
            onClicked: picker.open = !picker.open
        }
    }
    // Where it goes, said plainly (two lines at most; the room is always reserved).
    Text {
        id: explanation
        objectName: "projectNote"
        y: picker.rowHeight + 4
        width: picker.width
        height: 28
        wrapMode: Text.WordWrap
        maximumLineCount: 2
        elide: Text.ElideRight
        text: picker.video ? qsTr("Videos are saved here until you change it.")
                           : qsTr("Every brief goes in a “feedback” folder here, until you change it. Pick your project folder so your AI finds it.")
        color: Theme.secondary
        font.family: Theme.bodyFamily
        font.pixelSize: 10
    }

    // Closes the menu when the recording starts or the notes begin.
    onEditableChanged: if (!editable) open = false

    // The menu, in the panel's overlay: a click anywhere else closes it.
    MouseArea {
        parent: picker.overlay
        z: 0
        width: picker.overlay ? picker.overlay.width : 0
        height: picker.overlay ? picker.overlay.height : 0
        visible: picker.open
        enabled: picker.open
        onClicked: picker.open = false
    }
    Rectangle {
        id: menu
        objectName: "projectMenu"
        parent: picker.overlay
        z: 1
        visible: picker.open
        readonly property point origin: picker.open && picker.overlay ? picker.mapToItem(picker.overlay, field.x, picker.rowHeight + 4) : Qt.point(0, 0)
        x: origin.x
        y: origin.y
        width: field.width
        height: menuColumn.implicitHeight + 12
        radius: 10
        color: Theme.base
        border.width: 1
        border.color: Theme.hairline

        // Soft shadow: stacked translucent rounded rects, like the pill.
        Repeater {
            model: 4
            Rectangle {
                required property int index
                readonly property real grow: (index + 1) * 1.2
                z: -1
                x: -grow
                y: 3 - grow
                width: menu.width + 2 * grow
                height: menu.height + 2 * grow
                radius: menu.radius + grow
                color: Qt.rgba(0, 0, 0, 0.05)
            }
        }

        Column {
            id: menuColumn
            x: 6
            y: 6
            width: menu.width - 12
            spacing: 0

            Repeater {
                model: Array.from(Prefs.recentProjects).slice(0, 6)
                Rectangle {
                    id: recent
                    objectName: "recent:" + modelData
                    required property string modelData
                    readonly property bool current: !picker.video && picker.samePath(modelData, App.saveFolder)
                    visible: !picker.video
                    width: menuColumn.width
                    height: picker.video ? 0 : 38
                    radius: 6
                    color: recentArea.containsMouse ? Theme.faint : "transparent"
                    Accessible.role: Accessible.Button
                    Accessible.name: picker.folderName(modelData)
                    Accessible.description: modelData
                    Accessible.onPressAction: picker.choose(recent.modelData)
                    Rectangle {
                        x: 8; y: 15; width: 7; height: 7; radius: 3.5
                        color: Theme.accent
                        visible: recent.current
                    }
                    Text {
                        x: 24
                        y: 5
                        width: parent.width - 32
                        text: picker.folderName(recent.modelData)
                        elide: Text.ElideMiddle
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 12
                        font.weight: recent.current ? Font.DemiBold : Font.Normal
                    }
                    Text {
                        x: 24
                        y: 22
                        width: parent.width - 32
                        text: picker.parentPath(recent.modelData)
                        elide: Text.ElideMiddle
                        textFormat: Text.PlainText
                        color: Theme.secondary
                        font.family: Theme.bodyFamily
                        font.pixelSize: 10
                    }
                    MouseArea {
                        id: recentArea
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: picker.choose(recent.modelData)
                    }
                }
            }
            Rectangle {
                visible: !picker.video && Prefs.recentProjects.length > 0
                width: menuColumn.width
                height: visible ? 9 : 0
                color: "transparent"
                Rectangle { anchors.verticalCenter: parent.verticalCenter; width: parent.width; height: 1; color: Theme.hairline }
            }
            MenuRow {
                objectName: "chooseFolder"
                width: menuColumn.width
                title: qsTr("Choose Folder…")
                onTriggered: picker.chooseFolder()
            }
            MenuRow {
                objectName: "defaultFolder"
                width: menuColumn.width
                title: qsTr("Use Default Folder")
                hint: picker.video ? qsTr("Videos/ReelBrief") : qsTr("Documents/ReelBrief")
                onTriggered: picker.choose("")
            }
        }
    }
}
