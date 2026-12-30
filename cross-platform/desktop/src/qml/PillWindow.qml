pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// The recording pill, laid out like the Mac one: dot + `REC · DESKTOP` over a big condensed timer;
// then a column with the `PRESS Ctrl ⇧ 8` key caps directly above the FLAG button (both exactly as
// wide as the column); then the round Stop key. Always dark, whatever the desktop theme.
//
// Every element has a fixed size, so nothing moves while the numbers change: the timer lives in a
// fixed box with fixed-width digits, the flag count is a badge that floats over the corner of the
// FLAG button, the Stop key is a fixed circle. Placement (layer-shell or a frameless always-on-top
// window) is applied from C++ by Platform::configurePill.
Window {
    id: win

    // Room around the pill for its soft shadow.
    readonly property int pad: 14
    readonly property int flagColumnWidth: Math.max(Math.ceil(keyHint.implicitWidth), 72)

    width: capsule.width + 2 * pad
    height: capsule.height + 2 * pad
    visible: false
    color: "transparent"
    title: qsTr("ReelBrief recording")

    // Soft shadow: stacked translucent rounded rects (no effect pipeline, works with every renderer).
    Repeater {
        model: 7
        Rectangle {
            required property int index
            readonly property real grow: (index + 1) * 1.4
            x: capsule.x - grow
            y: capsule.y + 4 - grow
            width: capsule.width + 2 * grow
            height: capsule.height + 2 * grow
            radius: capsule.radius + grow
            color: Qt.rgba(0, 0, 0, 0.05)
        }
    }

    // The thin highlight on the top edge makes it read as a physical object: the capsule is drawn as
    // an outer rim (white 22% fading to 4%, blended onto graphite) with the graphite gradient inset by 1 px.
    Rectangle {
        id: capsule
        objectName: "capsule"
        x: win.pad
        y: win.pad
        implicitWidth: Math.ceil(18 + (App.processing ? processingContent.implicitWidth + 8 : content.implicitWidth) + 10)
        implicitHeight: Math.max(52, (App.processing ? processingContent.implicitHeight : content.implicitHeight) + 20)
        width: implicitWidth
        height: implicitHeight
        radius: 24
        gradient: Gradient {
            GradientStop { position: 0; color: Qt.tint(Theme.graphiteRaised, Qt.rgba(1, 1, 1, 0.22)) }
            GradientStop { position: 1; color: Qt.tint(Theme.graphite, Qt.rgba(1, 1, 1, 0.04)) }
        }

        Accessible.role: Accessible.StaticText
        Accessible.name: App.processing
            ? (App.processingTotalSteps > 1
                ? qsTr("Step %1 of %2: %3. %4").arg(App.processingStep).arg(App.processingTotalSteps).arg(App.processingTitle).arg(App.processingDetail)
                : qsTr("%1. %2").arg(App.processingTitle).arg(App.processingDetail))
            : qsTr("Recording %1, %2 flags").arg(App.elapsed).arg(App.flags)

        Rectangle {
            anchors { fill: parent; margins: 1 }
            radius: capsule.radius - 1
            gradient: Gradient {
                GradientStop { position: 0; color: Theme.graphiteRaised }
                GradientStop { position: 1; color: Theme.graphite }
            }
        }

        // 4-step segmented processing state after Stop (matches macOS ProcessingProgress HUD).
        Row {
            id: processingContent
            objectName: "processingContent"
            visible: App.processing
            x: 18
            anchors.verticalCenter: parent.verticalCenter
            spacing: 12

            Item {
                id: progressDotBox
                width: 14
                height: 14
                anchors.verticalCenter: parent.verticalCenter
                property bool pulse: true
                Timer {
                    interval: 700
                    repeat: true
                    running: win.visible && App.processing && !Desktop.reducedMotion
                    onTriggered: progressDotBox.pulse = !progressDotBox.pulse
                    onRunningChanged: if (!running) progressDotBox.pulse = true
                }
                Rectangle {
                    anchors.centerIn: parent
                    width: 12; height: 12; radius: 6
                    color: "transparent"
                    border.width: 2
                    border.color: Qt.alpha(Theme.flag, progressDotBox.pulse ? 0.95 : 0.45)
                    Behavior on border.color { enabled: !Desktop.reducedMotion; ColorAnimation { duration: 600 } }
                }
                Rectangle {
                    anchors.centerIn: parent
                    width: 5; height: 5; radius: 2.5
                    color: Theme.flag
                }
            }

            Column {
                spacing: 3
                Row {
                    spacing: 10
                    LabelText {
                        id: processingStepLabel
                        objectName: "processingStepLabel"
                        anchors.verticalCenter: parent.verticalCenter
                        text: App.processingTotalSteps > 1
                            ? qsTr("Step %1 of %2").arg(App.processingStep).arg(App.processingTotalSteps)
                            : qsTr("Working")
                        color: Theme.textOnGraphiteDim
                        font.pixelSize: 9
                        font.weight: Font.Bold
                    }
                    Row {
                        visible: App.processingTotalSteps > 1
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 4
                        Repeater {
                            model: App.processingTotalSteps
                            Rectangle {
                                required property int index
                                readonly property int stepNum: index + 1
                                width: 18
                                height: 4
                                radius: 2
                                color: stepNum <= App.processingStep ? Theme.flag : Qt.rgba(1, 1, 1, 0.18)
                                opacity: stepNum === App.processingStep && !Desktop.reducedMotion
                                    ? (progressDotBox.pulse ? 1.0 : 0.6) : 1.0
                            }
                        }
                    }
                }
                Text {
                    id: processingTitleText
                    objectName: "processingTitle"
                    width: Math.max(210, implicitWidth)
                    text: App.processingTitle
                    textFormat: Text.PlainText
                    color: Theme.textOnGraphite
                    font.family: Theme.bodyFamily
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                }
                Text {
                    id: processingDetailText
                    objectName: "processingDetail"
                    visible: App.processingDetail !== ""
                    width: Math.max(210, implicitWidth)
                    text: App.processingDetail
                    textFormat: Text.PlainText
                    color: Theme.textOnGraphiteDim
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                }
            }
        }

        Row {
            id: content
            objectName: "content"
            visible: !App.processing
            x: 18
            anchors.verticalCenter: parent.verticalCenter
            spacing: 14

            // Live dot + big condensed timer: the one thing that matters while recording.
            Row {
                id: readout
                spacing: 10
                anchors.verticalCenter: parent.verticalCenter

                Item {
                    id: dotBox
                    width: 10
                    height: 10
                    anchors.verticalCenter: parent.verticalCenter
                    property bool on: true
                    Timer {
                        interval: 900
                        repeat: true
                        running: win.visible && !Desktop.reducedMotion
                        onTriggered: dotBox.on = !dotBox.on
                        onRunningChanged: if (!running) dotBox.on = true
                    }
                    Rectangle {
                        anchors.centerIn: parent
                        width: 18; height: 18; radius: 9
                        color: Qt.alpha(Theme.rec, 0.22)
                        opacity: dotBox.on ? 1 : 0.2
                        Behavior on opacity { enabled: !Desktop.reducedMotion; NumberAnimation { duration: 900; easing.type: Easing.InOutQuad } }
                    }
                    Rectangle {
                        anchors.fill: parent
                        radius: 5
                        color: Theme.rec
                        opacity: dotBox.on ? 1 : 0.45
                        Behavior on opacity { enabled: !Desktop.reducedMotion; NumberAnimation { duration: 900; easing.type: Easing.InOutQuad } }
                    }
                }

                Column {
                    spacing: -3
                    // The label is as wide as `REC · DESKTOP` whatever the source is (a phone's or an app's name is cut
                    // short), so the pill never changes size from one recording to the next.
                    LabelText {
                        id: scopeWidth
                        visible: false
                        text: qsTr("REC · %1").arg("Desktop")
                        font.pixelSize: 9
                    }
                    LabelText {
                        id: scope
                        width: Math.ceil(scopeWidth.implicitWidth)
                        elide: Text.ElideRight
                        text: qsTr("REC · %1").arg(App.sourceLabel)
                        color: Theme.textOnGraphiteDim
                        font.pixelSize: 9
                    }
                    TimerReadout {
                        objectName: "timer"
                        text: App.elapsed
                        pixelSize: 28
                        boxWidth: Math.ceil(scopeWidth.implicitWidth)
                    }
                }
            }

            // One unit: the key caps and the button share exactly one width, so their edges line up
            // and both are centred on the same axis.
            Column {
                id: flagColumn
                objectName: "flagColumn"
                spacing: 7
                anchors.verticalCenter: parent.verticalCenter
                // Flags belong to the notes: in Video mode the key is dimmed and does nothing.
                opacity: App.flagsAvailable ? 1 : 0.35

                Item {
                    objectName: "keyHintBox"
                    width: win.flagColumnWidth
                    height: 22
                    Accessible.role: Accessible.StaticText
                    Accessible.name: qsTr("Press %1 to flag").arg(App.flagShortcut)
                    Row {
                        id: keyHint
                        objectName: "keyHint"
                        anchors.centerIn: parent
                        spacing: 4
                        LabelText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: qsTr("Press")
                            color: Qt.rgba(1, 1, 1, 0.6)
                            font.pixelSize: 9
                            font.weight: Font.Bold
                            rightPadding: 2
                        }
                        Repeater {
                            model: App.flagKeys
                            Keycap {
                                required property string modelData
                                text: modelData
                                lit: App.keysLit
                            }
                        }
                    }
                }

                Rectangle {
                    id: flagKey
                    objectName: "flagKey"
                    width: win.flagColumnWidth
                    height: 30
                    radius: 15
                    color: App.flagPulse ? Theme.flag : Qt.alpha(Theme.flag, 0.16)
                    border.width: 1
                    border.color: Qt.alpha(Theme.flag, 0.55)
                    // Scale never changes the layout; it only makes the key bounce.
                    scale: flagArea.pressed ? 0.94 : (App.flagPulse && !Desktop.reducedMotion ? 1.05 : 1)
                    Behavior on scale { enabled: !Desktop.reducedMotion; NumberAnimation { duration: 140; easing.type: Easing.OutBack } }

                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Flag")
                    Accessible.onPressAction: App.flagClick()

                    Row {
                        anchors.centerIn: parent
                        spacing: 6
                        FlagGlyph {
                            anchors.verticalCenter: parent.verticalCenter
                            size: 11
                            color: App.flagPulse ? Theme.graphite : Theme.flag
                        }
                        LabelText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: qsTr("Flag")
                            color: App.flagPulse ? Theme.graphite : Theme.flag
                            font.pixelSize: 11
                            font.weight: Font.Bold
                        }
                    }
                    // Fires when the button goes down, not when it is released.
                    MouseArea { id: flagArea; anchors.fill: parent; enabled: App.flagsAvailable; onPressed: App.flagClick() }

                    // The count is a badge, so the button never changes size.
                    Rectangle {
                        id: badge
                        objectName: "badge"
                        visible: App.flags > 0
                        width: 24
                        height: 18
                        radius: 9
                        x: flagKey.width - width + 6
                        y: -7
                        color: Theme.flag
                        border.width: 2
                        border.color: Theme.graphite
                        Accessible.ignored: true
                        Text {
                            anchors.centerIn: parent
                            width: parent.width - 6
                            horizontalAlignment: Text.AlignHCenter
                            text: App.flags > 99 ? "99+" : String(App.flags)
                            textFormat: Text.PlainText
                            color: Theme.graphite
                            font.family: Theme.labelFamily
                            font.weight: Font.ExtraBold
                            font.pixelSize: 10
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 7
                        }
                    }
                }
            }

            // Round Stop key.
            Rectangle {
                id: stopKey
                objectName: "stopKey"
                width: 32
                height: 32
                radius: 16
                anchors.verticalCenter: parent.verticalCenter
                color: Theme.graphiteRaised
                border.width: 1
                border.color: Qt.rgba(1, 1, 1, 0.14)
                scale: stopArea.pressed ? 0.94 : 1
                Behavior on scale { enabled: !Desktop.reducedMotion; NumberAnimation { duration: 80 } }

                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Stop recording")
                Accessible.onPressAction: App.toggle()

                Rectangle { anchors.centerIn: parent; width: 11; height: 11; radius: 3; color: Theme.rec }
                MouseArea { id: stopArea; anchors.fill: parent; onClicked: App.toggle() }
            }
        }
    }
}
