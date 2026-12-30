pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// Guided Android connection sheet (USB, Wi-Fi pairing, Already paired).
// Pure QtQuick (no QtQuick.Controls dependency) matching the rest of the desktop UI.
// Security: pairing codes are cleared on submit, cancel, hide, and close, and are passed to
// Controller::pairAndroidWifi once without ever being stored or echoed back.
Window {
    id: win

    readonly property int margin: 20
    property int activeTab: 0 // 0 = USB, 1 = Wi-Fi (Pair), 2 = Already paired

    function clearSensitive(): void {
        pairCodeInput.text = ""
    }

    function submitPair(): void {
        const code = pairCodeInput.text
        pairCodeInput.text = ""
        App.pairAndroidWifi(pairEndpointInput.text, code)
    }

    function submitConnect(): void {
        App.connectAndroidWifi(connectEndpointInput.text)
    }

    component SheetButton: Rectangle {
        id: btn
        property string text
        property bool primary: false
        property bool enabledState: true
        signal clicked()
        height: 30
        radius: 8
        opacity: enabledState ? 1 : 0.45
        color: primary ? (btnArea.containsMouse && enabledState ? Qt.darker(Theme.accent, 1.12) : Theme.accent)
                       : Qt.alpha(Theme.ink, btnArea.containsMouse && enabledState ? 0.14 : 0.08)
        activeFocusOnTab: enabledState
        Keys.onSpacePressed: if (btn.enabledState) btn.clicked()
        Keys.onReturnPressed: if (btn.enabledState) btn.clicked()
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
        Accessible.onPressAction: if (btn.enabledState) btn.clicked()
        Text {
            anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            text: btn.text
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: btn.primary ? "#FFFFFF" : Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 11
            font.weight: Font.DemiBold
        }
        MouseArea {
            id: btnArea
            anchors.fill: parent
            hoverEnabled: true
            enabled: btn.enabledState
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: btn.clicked()
        }
    }

    component FieldBox: Rectangle {
        id: box
        property alias text: input.text
        property alias placeholderText: placeholder.text
        property alias echoMode: input.echoMode
        property alias maximumLength: input.maximumLength
        property alias inputMethodHints: input.inputMethodHints
        property alias inputObjectName: input.objectName
        property bool enabledState: true
        signal accepted()
        width: parent ? parent.width : 300
        height: 32
        radius: 7
        color: Theme.faint
        border.width: 1
        border.color: input.activeFocus ? Theme.accent : Theme.hairline
        Text {
            id: placeholder
            anchors { left: parent.left; right: parent.right; leftMargin: 10; rightMargin: 10; verticalCenter: parent.verticalCenter }
            visible: input.text.length === 0
            textFormat: Text.PlainText
            color: Theme.secondary
            font.family: Theme.bodyFamily
            font.pixelSize: 12
        }
        TextInput {
            id: input
            anchors { left: parent.left; right: parent.right; leftMargin: 10; rightMargin: 10; verticalCenter: parent.verticalCenter }
            enabled: box.enabledState
            color: Theme.ink
            selectionColor: Qt.alpha(Theme.accent, 0.35)
            selectedTextColor: Theme.ink
            clip: true
            font.family: Theme.bodyFamily
            font.pixelSize: 12
            onAccepted: box.accepted()
        }
    }

    component TabButton: Rectangle {
        id: tab
        property string text
        property int tabIndex: 0
        readonly property bool selected: win.activeTab === tabIndex
        height: 28
        radius: 7
        color: selected ? Qt.alpha(Theme.accent, 0.14) : (tabArea.containsMouse ? Theme.faint : "transparent")
        border.width: 1
        border.color: selected ? Qt.alpha(Theme.accent, 0.55) : "transparent"
        activeFocusOnTab: true
        Keys.onSpacePressed: win.activeTab = tab.tabIndex
        Keys.onReturnPressed: win.activeTab = tab.tabIndex
        Accessible.role: Accessible.PageTab
        Accessible.name: tab.text
        Accessible.checked: selected
        Accessible.onPressAction: win.activeTab = tab.tabIndex
        Text {
            anchors.centerIn: parent
            text: tab.text
            textFormat: Text.PlainText
            color: tab.selected ? Theme.accent : Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 11
            font.weight: tab.selected ? Font.Bold : Font.Medium
        }
        MouseArea {
            id: tabArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: win.activeTab = tab.tabIndex
        }
    }

    width: 440
    height: Math.max(410, content.implicitHeight + 2 * margin)
    minimumWidth: width
    maximumWidth: width
    visible: false
    color: Theme.base
    flags: Qt.Dialog
    title: qsTr("Connect Android phone")

    onVisibleChanged: {
        if (visible) {
            if (!SetupCheck.checking)
                SetupCheck.refresh()
        } else {
            clearSensitive()
            App.cancelAndroidWifiAction()
        }
    }
    onClosing: {
        clearSensitive()
        App.cancelAndroidWifiAction()
    }

    Shortcut {
        sequence: "Escape"
        onActivated: win.close()
    }

    Column {
        id: content
        objectName: "androidConnectContent"
        x: win.margin
        y: win.margin
        width: win.width - 2 * win.margin
        spacing: 12

        Text {
            width: content.width
            text: qsTr("Connect Android phone")
            textFormat: Text.PlainText
            color: Theme.ink
            font.family: Theme.bodyFamily
            font.pixelSize: 17
            font.weight: Font.Bold
        }

        Rectangle {
            width: content.width
            height: trustText.implicitHeight + 14
            radius: 8
            color: Qt.alpha(Theme.orange, 0.12)
            border.width: 1
            border.color: Qt.alpha(Theme.orange, 0.3)
            Text {
                id: trustText
                x: 10
                y: 7
                width: parent.width - 20
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("Debugging gives this computer access to your phone, including logs. Only connect on a computer and network you trust.")
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }
        }

        Rectangle {
            objectName: "androidHelperBox"
            visible: SetupCheck.canDownloadAndroidTools && !SetupCheck.checking && SetupCheck.error === "" && !SetupCheck.androidReady
            width: content.width
            height: helperCol.implicitHeight + 16
            radius: 8
            color: Qt.alpha(Theme.accent, 0.08)
            border.width: 1
            border.color: Qt.alpha(Theme.accent, 0.32)
            Column {
                id: helperCol
                x: 10
                y: 8
                width: parent.width - 20
                spacing: 6
                Text {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    text: qsTr("Phone recording needs the Android helper (scrcpy + adb, ~%1 MB). Download it once from GitHub — checked before use.").arg(SetupCheck.androidDownloadApproxMB)
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                }
                SheetButton {
                    objectName: "downloadAndroidHelperSheetButton"
                    width: 190
                    primary: true
                    text: SetupCheck.androidDownloadPercent >= 0
                          ? qsTr("Cancel download (%1%)").arg(SetupCheck.androidDownloadPercent)
                          : SetupCheck.androidDownloadError !== "" ? qsTr("Try again") : qsTr("Download Android helper")
                    onClicked: {
                        if (SetupCheck.androidDownloadPercent >= 0)
                            SetupCheck.cancelAndroidDownload()
                        else
                            SetupCheck.downloadAndroidTools()
                    }
                }
                Text {
                    visible: SetupCheck.androidDownloadError !== ""
                    width: parent.width
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    text: SetupCheck.androidDownloadError
                    color: Theme.red
                    font.family: Theme.bodyFamily
                    font.pixelSize: 10
                }
            }
        }

        Row {
            width: content.width
            spacing: 6
            TabButton {
                objectName: "tabUsb"
                width: (content.width - 12) / 3
                text: qsTr("USB")
                tabIndex: 0
            }
            TabButton {
                objectName: "tabWifi"
                width: (content.width - 12) / 3
                text: qsTr("Wi-Fi (Pair)")
                tabIndex: 1
            }
            TabButton {
                objectName: "tabPaired"
                width: (content.width - 12) / 3
                text: qsTr("Already paired")
                tabIndex: 2
            }
        }

        // --- USB tab -------------------------------------------------------------------------
        Column {
            visible: win.activeTab === 0
            width: content.width
            spacing: 8
            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("1. Unlock your phone and open Settings > Developer options.\n   (If hidden, tap Build number seven times in About phone.)")
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }
            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("2. Turn on USB debugging and connect with a data cable.")
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }
            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("3. Approve the debugging prompt on your phone, then press Refresh devices.")
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }
            Text {
                visible: Qt.platform.os !== "windows"
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("If Linux reports \"no permissions\", add your user to the plugdev group or install Android udev rules, then log out and back in.")
                color: Theme.secondary
                font.family: Theme.bodyFamily
                font.pixelSize: 10
            }
            Text {
                visible: Qt.platform.os === "windows"
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("If the phone doesn't appear on Windows, try another USB data cable, unlock the phone, or check for your phone maker's USB driver.")
                color: Theme.secondary
                font.family: Theme.bodyFamily
                font.pixelSize: 10
            }
            SheetButton {
                width: 140
                text: qsTr("Refresh devices")
                onClicked: App.refreshSources()
            }
        }

        // --- Wi-Fi (Pair) tab ----------------------------------------------------------------
        Column {
            visible: win.activeTab === 1
            width: content.width
            spacing: 8

            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("Android 11+: Put both devices on the same trusted Wi-Fi. Open Wireless debugging > Pair device with pairing code, and keep that dialog open.")
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }

            Item {
                width: parent.width
                height: 16
                Text {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    text: qsTr("Discovered pairing addresses")
                    textFormat: Text.PlainText
                    color: Theme.secondary
                    font.family: Theme.bodyFamily
                    font.pixelSize: 10
                    font.weight: Font.Bold
                }
                Text {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    text: App.androidMdnsDiscovering ? qsTr("Scanning…") : qsTr("Scan again")
                    textFormat: Text.PlainText
                    color: App.androidMdnsDiscovering ? Theme.secondary : Theme.accent
                    font.family: Theme.bodyFamily
                    font.pixelSize: 10
                    font.underline: !App.androidMdnsDiscovering
                    MouseArea {
                        anchors { fill: parent; margins: -4 }
                        enabled: !App.androidMdnsDiscovering
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: App.refreshAndroidWifiDiscovery()
                    }
                }
            }

            Repeater {
                model: App.androidPairingServices
                Rectangle {
                    id: svcRow
                    required property var modelData
                    width: content.width
                    height: 28
                    radius: 6
                    color: svcArea.containsMouse ? Theme.faint : Qt.alpha(Theme.ink, 0.04)
                    border.width: 1
                    border.color: Theme.hairline
                    Text {
                        anchors { left: parent.left; leftMargin: 8; right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
                        text: svcRow.modelData.endpoint + "  (" + svcRow.modelData.instance + ")"
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                    }
                    MouseArea {
                        id: svcArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: pairEndpointInput.text = svcRow.modelData.endpoint
                    }
                }
            }

            Text {
                width: parent.width
                text: qsTr("Pairing address and port")
                textFormat: Text.PlainText
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
                font.weight: Font.Medium
            }
            FieldBox {
                id: pairEndpointInput
                inputObjectName: "pairEndpointInput"
                placeholderText: qsTr("192.168.1.25:37123")
                enabledState: !App.androidWifiBusy
                onAccepted: if (!App.androidWifiBusy) win.submitPair()
            }

            Text {
                width: parent.width
                text: qsTr("6-digit pairing code")
                textFormat: Text.PlainText
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
                font.weight: Font.Medium
            }
            FieldBox {
                id: pairCodeInput
                inputObjectName: "pairCodeInput"
                placeholderText: qsTr("000000")
                echoMode: TextInput.Password
                maximumLength: 6
                inputMethodHints: Qt.ImhDigitsOnly | Qt.ImhNoPredictiveText | Qt.ImhSensitiveData
                enabledState: !App.androidWifiBusy
                onAccepted: if (!App.androidWifiBusy) win.submitPair()
            }

            Row {
                spacing: 8
                SheetButton {
                    objectName: "pairButton"
                    width: 110
                    primary: true
                    text: App.androidWifiBusy ? qsTr("Pairing…") : qsTr("Pair")
                    enabledState: !App.androidWifiBusy
                    onClicked: win.submitPair()
                }
                SheetButton {
                    visible: App.androidWifiBusy
                    width: 90
                    text: qsTr("Cancel")
                    onClicked: {
                        win.clearSensitive()
                        App.cancelAndroidWifiAction()
                    }
                }
            }
        }

        // --- Already paired tab --------------------------------------------------------------
        Column {
            visible: win.activeTab === 2
            width: content.width
            spacing: 8

            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("Go back one screen on your phone. Enter the IP address and port on the main Wireless debugging page (not the pairing port).")
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
            }

            Item {
                width: parent.width
                height: 16
                Text {
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    text: qsTr("Discovered connection addresses")
                    textFormat: Text.PlainText
                    color: Theme.secondary
                    font.family: Theme.bodyFamily
                    font.pixelSize: 10
                    font.weight: Font.Bold
                }
                Text {
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    text: App.androidMdnsDiscovering ? qsTr("Scanning…") : qsTr("Scan again")
                    textFormat: Text.PlainText
                    color: App.androidMdnsDiscovering ? Theme.secondary : Theme.accent
                    font.family: Theme.bodyFamily
                    font.pixelSize: 10
                    font.underline: !App.androidMdnsDiscovering
                    MouseArea {
                        anchors { fill: parent; margins: -4 }
                        enabled: !App.androidMdnsDiscovering
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: App.refreshAndroidWifiDiscovery()
                    }
                }
            }

            Repeater {
                model: App.androidConnectServices
                Rectangle {
                    id: connRow
                    required property var modelData
                    width: content.width
                    height: 28
                    radius: 6
                    color: connArea.containsMouse ? Theme.faint : Qt.alpha(Theme.ink, 0.04)
                    border.width: 1
                    border.color: Theme.hairline
                    Text {
                        anchors { left: parent.left; leftMargin: 8; right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
                        text: connRow.modelData.endpoint + "  (" + connRow.modelData.instance + ")"
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                    }
                    MouseArea {
                        id: connArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: connectEndpointInput.text = connRow.modelData.endpoint
                    }
                }
            }

            Text {
                width: parent.width
                text: qsTr("Connection address and port")
                textFormat: Text.PlainText
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 11
                font.weight: Font.Medium
            }
            FieldBox {
                id: connectEndpointInput
                inputObjectName: "connectEndpointInput"
                placeholderText: qsTr("192.168.1.25:41234")
                enabledState: !App.androidWifiBusy
                onAccepted: if (!App.androidWifiBusy) win.submitConnect()
            }

            Row {
                spacing: 8
                SheetButton {
                    objectName: "connectButton"
                    width: 110
                    primary: true
                    text: App.androidWifiBusy ? qsTr("Connecting…") : qsTr("Connect")
                    enabledState: !App.androidWifiBusy
                    onClicked: win.submitConnect()
                }
                SheetButton {
                    width: 130
                    text: qsTr("Refresh devices")
                    onClicked: App.refreshSources()
                }
            }

            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                text: qsTr("To remove this computer permanently, open Wireless debugging > Paired devices on your phone and tap Forget.")
                color: Theme.secondary
                font.family: Theme.bodyFamily
                font.pixelSize: 10
            }
        }

        // --- Status footer -------------------------------------------------------------------
        Rectangle { width: content.width; height: 1; color: Theme.hairline }
        Text {
            objectName: "androidWifiStatusText"
            width: content.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: App.androidWifiStatus !== "" ? App.androidWifiStatus : App.androidMdnsNote
            visible: text !== ""
            color: App.androidWifiError ? Theme.red : Theme.secondary
            font.family: Theme.bodyFamily
            font.pixelSize: 11
        }
    }
}
