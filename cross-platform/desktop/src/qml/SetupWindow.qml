pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// "Welcome to ReelBrief": what the app does, and everything it needs before the first recording: a microphone,
// the speech and video tools, where things are saved, the shortcuts, optionally a phone and click logging.
// The window is as tall as its content and scrolls only when the screen is too short; then a "More below" button
// sits over a fade at the bottom. What is fine folds to one line; explanations show only while something needs doing.
// Done sets Prefs.hasCompletedOnboarding. A normal window: the title bar has the close button, Esc closes too.
Window {
    id: win

    readonly property bool onWindows: Qt.platform.os === "windows"
    readonly property int margin: 24
    readonly property int maxHeight: Math.max(360, (Screen.desktopAvailableHeight > 0 ? Screen.desktopAvailableHeight : 800) - 80)
    readonly property bool scrollable: flick.contentHeight > flick.height + 1
    // Everything the first recording needs is in place.
    readonly property bool allReady: !SetupCheck.checking && SetupCheck.error === "" && SetupCheck.ready
                                     && SetupCheck.microphonePresent && SetupCheck.microphoneAccess === 0
    // Windows has not been asked yet whether ReelBrief may use the microphone (and nobody is answering right now). A
    // missing microphone is reported before that, so this one implies there is one.
    readonly property bool microphoneToAllow: SetupCheck.microphoneAccess === 4 && !SetupCheck.microphoneAsking

    // As tall as the content (or the screen allows); height, minimum and maximum all follow this one value, so none
    // of them depends on another.
    readonly property int wantedHeight: Math.min(content.height + 2 * margin, maxHeight)
    width: 520
    height: wantedHeight
    minimumWidth: width
    maximumWidth: width
    minimumHeight: wantedHeight
    maximumHeight: wantedHeight
    visible: false
    color: Theme.base
    flags: Qt.Dialog
    title: qsTr("Welcome to ReelBrief")

    // The user may have flipped the switch in Windows Settings and come back.
    onActiveChanged: if (active) SetupCheck.refreshMicrophone()

    onVisibleChanged: {
        if (visible) {
            SetupCheck.refresh()
            doneButton.forceActiveFocus()
        } else if (App.rehearsalState !== "idle") {
            App.endShortcutTest()
        }
    }

    Shortcut { sequence: "Escape"; onActivated: win.close() }

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: content.height + 2 * win.margin
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: win.scrollable

        Column {
            id: content
            objectName: "content"
            x: win.margin
            y: win.margin
            width: flick.width - 2 * win.margin
            spacing: 14

            // 1. Header: what this is.
            Item {
                width: content.width
                height: 48
                Rectangle {
                    id: mark
                    width: 48; height: 48; radius: 12
                    gradient: Gradient {
                        GradientStop { position: 0; color: Theme.graphiteRaised }
                        GradientStop { position: 1; color: Theme.graphite }
                    }
                    Rectangle { anchors.centerIn: parent; width: 16; height: 16; radius: 8; color: Theme.rec }
                }
                Column {
                    anchors { left: mark.right; leftMargin: 14; verticalCenter: parent.verticalCenter }
                    spacing: 2
                    Text {
                        text: qsTr("Welcome to ReelBrief")
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 20
                        font.weight: Font.Bold
                    }
                    Text {
                        text: qsTr("Show and tell for your screen.\nPrivate and free on your computer.")
                        textFormat: Text.PlainText
                        color: Theme.secondary
                        font.family: Theme.bodyFamily
                        font.pixelSize: 12
                    }
                }
            }

            Text {
                width: content.width
                wrapMode: Text.WordWrap
                text: qsTr("Talk while you use your screen. ReelBrief turns what you say, and every moment you flag, into notes with pictures, and one prompt you can paste into your AI assistant.")
                textFormat: Text.PlainText
                color: Theme.ink
                font.family: Theme.bodyFamily
                font.pixelSize: 13
            }

            // Three steps, like the Mac app's story cards.
            Row {
                width: content.width
                spacing: 8
                Repeater {
                    model: [
                        { title: qsTr("1. Talk, don't type"), detail: qsTr("Press %1. Speak as you click.").arg(App.recordShortcut) },
                        { title: qsTr("2. Flag problems"), detail: qsTr("Press %1 or say \u201Cflag this\u201D. Notes & pictures are automatic.").arg(App.flagShortcut) },
                        { title: qsTr("3. Paste or save"), detail: qsTr("Check your notes, then copy one AI prompt.") }
                    ]
                    Rectangle {
                        id: step
                        required property var modelData
                        width: (content.width - 16) / 3
                        height: stepColumn.height + 20
                        radius: 10
                        color: Theme.faint
                        border.width: 1
                        border.color: Theme.hairline
                        Column {
                            id: stepColumn
                            x: 10
                            y: 10
                            width: step.width - 20
                            spacing: 4
                            Text {
                                width: parent.width
                                text: step.modelData.title
                                textFormat: Text.PlainText
                                wrapMode: Text.WordWrap
                                color: Theme.ink
                                font.family: Theme.bodyFamily
                                font.pixelSize: 12
                                font.weight: Font.Bold
                            }
                            Text {
                                width: parent.width
                                text: step.modelData.detail
                                textFormat: Text.PlainText
                                wrapMode: Text.WordWrap
                                color: Theme.secondary
                                font.family: Theme.bodyFamily
                                font.pixelSize: 11
                            }
                        }
                    }
                }
            }

            // The privacy line, said plainly (same as the panel's footer).
            Row {
                spacing: 6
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
                    text: qsTr("Recorded & processed on this computer \u00B7 Nothing is uploaded")
                    font.pixelSize: 9
                    font.letterSpacing: 0.3
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // 2. Microphone
            Column {
                width: content.width
                spacing: 8
                SettingsRow.CheckLine {
                    objectName: "microphoneLine"
                    width: parent.width
                    ok: SetupCheck.microphonePresent && SetupCheck.microphoneAccess === 0
                    title: qsTr("Microphone")
                    detail: SetupCheck.microphoneAsking ? qsTr("Waiting for Windows\u2026")
                            : SetupCheck.microphoneBlocked ? qsTr("Access is off")
                            : SetupCheck.microphoneAccess === 4 ? qsTr("Needs your permission")
                            : !SetupCheck.microphonePresent ? qsTr("None found")
                            : SetupCheck.microphoneName
                    SettingsRow.ActionButton {
                        objectName: "allowMicrophone"
                        primary: true
                        visible: win.microphoneToAllow
                        width: visible ? implicitWidth : 0
                        text: qsTr("Allow microphone")
                        onClicked: SetupCheck.requestMicrophone()
                    }
                    SettingsRow.ActionButton {
                        objectName: "cancelMicrophoneRequest"
                        visible: SetupCheck.microphoneAsking
                        width: visible ? implicitWidth : 0
                        text: qsTr("Cancel")
                        onClicked: App.cancelMicrophoneRequest()
                    }
                    SettingsRow.ActionButton {
                        objectName: "openMicrophoneSettings"
                        visible: SetupCheck.microphoneBlocked && SetupCheck.microphoneSettingsAvailable
                        width: visible ? implicitWidth : 0
                        text: qsTr("Open Settings")
                        onClicked: SetupCheck.openMicrophoneSettings()
                    }
                }
                // Windows has the microphone off for this app (or for every app): a recording would fail.
                Text {
                    objectName: "microphoneBlocked"
                    visible: SetupCheck.microphoneBlocked
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: SetupCheck.microphoneProblem
                    textFormat: Text.PlainText
                    color: Theme.flag
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                    font.weight: Font.Medium
                }
                Text {
                    objectName: "microphoneNote"
                    visible: !SetupCheck.microphonePresent && !SetupCheck.microphoneBlocked && SetupCheck.microphoneAccess !== 4
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: qsTr("ReelBrief needs a microphone to hear what you say. Plug one in or turn one on and this page updates by itself. Without one you can still flag moments, but there are no spoken notes.")
                    textFormat: Text.PlainText
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                }
                // First use: Windows has not been asked yet. Allow microphone asks it now.
                Text {
                    objectName: "microphoneAsk"
                    visible: win.microphoneToAllow
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: qsTr("Windows decides who may use the microphone, and ReelBrief has not asked yet. Allow microphone asks now; if Windows does not show its question, ReelBrief opens Settings, where you turn ReelBrief on.")
                    textFormat: Text.PlainText
                    color: Theme.secondary
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // 3. Speech and tools, from `reelbrief-cli doctor --json`.
            Column {
                id: tools
                objectName: "tools"
                width: content.width
                spacing: 8
                LabelText { text: qsTr("Speech & tools") }
                Text {
                    visible: SetupCheck.checking
                    width: parent.width
                    text: qsTr("Checking the speech and video tools\u2026")
                    textFormat: Text.PlainText
                    color: Theme.secondary
                    font.family: Theme.bodyFamily
                    font.pixelSize: 12
                }
                // The check could not be done at all (the engine is missing, it crashed, it was too slow).
                Column {
                    visible: !SetupCheck.checking && SetupCheck.error !== ""
                    width: parent.width
                    spacing: 8
                    SettingsRow.CheckLine {
                        width: parent.width
                        ok: false
                        title: qsTr("Speech and video tools")
                        detail: qsTr("Not checked")
                        SettingsRow.ActionButton {
                            text: qsTr("Check again")
                            onClicked: SetupCheck.refresh()
                        }
                    }
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: SetupCheck.error
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                    }
                }
                // Fine: one line.
                SettingsRow.CheckLine {
                    objectName: "toolsReady"
                    visible: !SetupCheck.checking && SetupCheck.error === "" && SetupCheck.ready
                    width: parent.width
                    ok: true
                    title: qsTr("Speech and video tools")
                    detail: SetupCheck.backendName !== "" ? qsTr("Ready \u00B7 %1").arg(SetupCheck.backendName) : qsTr("Ready")
                }
                // Something is missing: what, and what to do about it.
                Column {
                    objectName: "toolsMissing"
                    visible: !SetupCheck.checking && SetupCheck.error === "" && !SetupCheck.ready
                    width: parent.width
                    spacing: 8
                    SettingsRow.CheckLine {
                        width: parent.width
                        ok: false
                        title: qsTr("Speech and video tools")
                        detail: qsTr("Something is missing")
                        SettingsRow.ActionButton {
                            text: qsTr("Check again")
                            enabled: SetupCheck.downloadPercent < 0
                            onClicked: SetupCheck.refresh()
                        }
                    }
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: qsTr("Spoken notes need speech recognition. You can skip it and choose Video in the panel.")
                        textFormat: Text.PlainText
                        color: Theme.secondary
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                    }
                    Repeater {
                        model: SetupCheck.problems
                        Column {
                            id: problem
                            required property var modelData
                            readonly property bool offerDownload: modelData.name === "voiceModel" && SetupCheck.canDownloadVoice
                            width: tools.width
                            spacing: 4
                            Text {
                                width: parent.width
                                text: problem.modelData.label
                                textFormat: Text.PlainText
                                color: Theme.ink
                                font.family: Theme.bodyFamily
                                font.pixelSize: 12
                                font.weight: Font.Bold
                            }
                            SettingsRow.HintBox {
                                visible: !problem.offerDownload
                                width: parent.width
                                text: problem.modelData.hint !== "" ? problem.modelData.hint : qsTr("Not found.")
                            }
                            Text {
                                visible: problem.offerDownload
                                width: parent.width
                                wrapMode: Text.WordWrap
                                text: qsTr("Download the English speech file from Hugging Face once (148 MB). ReelBrief uses it to turn your voice into notes and subtitles on this computer. Your recordings stay here.")
                                color: Theme.ink
                                font.family: Theme.bodyFamily
                                font.pixelSize: 12
                            }
                            SettingsRow.ActionButton {
                                objectName: "downloadVoice"
                                visible: problem.offerDownload
                                primary: true
                                text: SetupCheck.downloadPercent >= 0
                                      ? qsTr("Cancel download (%1%)").arg(SetupCheck.downloadPercent)
                                      : SetupCheck.downloadError !== "" ? qsTr("Try again") : qsTr("Download English speech file")
                                onClicked: {
                                    if (SetupCheck.downloadPercent >= 0)
                                        SetupCheck.cancelDownload()
                                    else
                                        SetupCheck.downloadVoice()
                                }
                            }
                            Text {
                                visible: problem.offerDownload && SetupCheck.downloadError !== ""
                                width: parent.width
                                wrapMode: Text.WordWrap
                                text: SetupCheck.downloadError
                                color: Theme.ink
                                font.family: Theme.bodyFamily
                                font.pixelSize: 12
                            }
                        }
                    }
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // 4. Where things are saved.
            Column {
                width: content.width
                spacing: 12
                LabelText { text: qsTr("Where things are saved") }
                SettingsRow {
                    width: parent.width
                    stacked: true
                    title: qsTr("Notes are saved to")
                    description: qsTr("Used for every recording until you change it. Tip: pick your project folder so your AI assistant finds the brief.")
                    SettingsRow.FolderField {
                        objectName: "saveFolder"
                        width: parent.width
                        path: App.saveFolder
                        dialogTitle: qsTr("Choose where notes are saved")
                        onChosen: folder => App.saveFolder = folder
                    }
                }
                SettingsRow {
                    width: parent.width
                    stacked: true
                    title: qsTr("Videos are saved to")
                    description: qsTr("Used when you record just a video, and for kept videos.")
                    SettingsRow.FolderField {
                        objectName: "videosFolder"
                        width: parent.width
                        path: App.videosFolder
                        dialogTitle: qsTr("Choose where videos are saved")
                        onChosen: folder => App.videosFolder = folder
                    }
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // 5. Shortcuts.
            Column {
                width: content.width
                spacing: 8
                LabelText { text: qsTr("Shortcuts") }
                Row {
                    spacing: 12
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: recordKeys.width + 16
                        height: 34
                        radius: 8
                        color: Theme.graphite
                        Row {
                            id: recordKeys
                            anchors.centerIn: parent
                            spacing: 4
                            Repeater {
                                model: App.recordKeys
                                Keycap {
                                    required property string modelData
                                    text: modelData
                                }
                            }
                        }
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: App.recordShortcutStatus !== ""
                              ? qsTr("Start and stop recording (%1)").arg(App.recordShortcutStatus)
                              : qsTr("Start and stop recording")
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 13
                    }
                }
                Row {
                    spacing: 12
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: flagKeys.width + 16
                        height: 34
                        radius: 8
                        color: Theme.graphite
                        Row {
                            id: flagKeys
                            anchors.centerIn: parent
                            spacing: 4
                            Repeater {
                                model: App.flagKeys
                                Keycap {
                                    required property string modelData
                                    text: modelData
                                }
                            }
                        }
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: App.flagShortcutStatus !== ""
                              ? qsTr("Flag a problem (while recording) (%1)").arg(App.flagShortcutStatus)
                              : qsTr("Flag a problem (while recording)")
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 13
                    }
                }
                // Another app owns a key, or the keys could not be registered.
                Text {
                    objectName: "hotkeyProblem"
                    visible: App.hotkeyProblem !== ""
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: App.hotkeyProblem
                    textFormat: Text.PlainText
                    color: Theme.flag
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                    font.weight: Font.Medium
                }
                // Linux: guided desktop shortcut setup + safe rehearsal + fallback commands.
                Column {
                    objectName: "linuxShortcuts"
                    visible: !win.onWindows
                    width: parent.width
                    spacing: 8
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: qsTr("Your desktop controls shortcuts that work while another app is open. You can choose different keys or keep using the buttons.")
                        textFormat: Text.PlainText
                        color: Theme.ink
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                    }
                    Row {
                        spacing: 8
                        SettingsRow.ActionButton {
                            objectName: "setupShortcutsButton"
                            primary: true
                            visible: App.portalShortcutsAvailable
                            text: App.portalShortcutsState === "ready" && App.portalShortcutsVersion >= 2
                                  ? qsTr("Change shortcuts") : qsTr("Set up shortcuts")
                            onClicked: {
                                if (App.portalShortcutsState === "ready" && App.portalShortcutsVersion >= 2)
                                    App.configurePortalShortcuts()
                                else
                                    App.setupPortalShortcuts()
                            }
                        }
                        SettingsRow.ActionButton {
                            objectName: "testShortcutsButton"
                            enabled: !App.locked
                            text: App.rehearsalState === "idle" ? qsTr("Test shortcuts") : qsTr("End test")
                            onClicked: {
                                if (App.rehearsalState === "idle")
                                    App.startShortcutTest()
                                else
                                    App.endShortcutTest()
                            }
                        }
                        SettingsRow.ActionButton {
                            objectName: "skipShortcutsButton"
                            visible: App.portalShortcutsAvailable && App.portalShortcutsState !== "declined" && App.portalShortcutsState !== "manual"
                            text: qsTr("Skip")
                            onClicked: App.declinePortalShortcuts()
                        }
                    }
                    Rectangle {
                        objectName: "shortcutTestCard"
                        visible: App.rehearsalState !== "idle"
                        width: parent.width
                        height: rehearsalCol.implicitHeight + 16
                        radius: 8
                        color: Theme.faint
                        border.width: 1
                        border.color: App.rehearsalDuplicateWarning !== "" ? Theme.orange : Theme.hairline
                        Column {
                            id: rehearsalCol
                            x: 10
                            y: 8
                            width: parent.width - 20
                            spacing: 6
                            Text {
                                width: parent.width
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                                text: App.rehearsalState === "timedOut"
                                      ? qsTr("Test ended \u2014 press Done before starting a recording.")
                                      : qsTr("Switch to another app and press Record, Flag, then Stop. Nothing is recorded.")
                                color: Theme.ink
                                font.family: Theme.bodyFamily
                                font.pixelSize: 11
                                font.weight: Font.Medium
                            }
                            Row {
                                spacing: 14
                                Text {
                                    textFormat: Text.PlainText
                                    text: (App.rehearsalRecordSeen ? "\u2713 " : "\u25CB ") + qsTr("Record")
                                    color: App.rehearsalRecordSeen ? Theme.green : Theme.secondary
                                    font.family: Theme.bodyFamily
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    text: (App.rehearsalFlagSeen ? "\u2713 " : "\u25CB ") + qsTr("Flag")
                                    color: App.rehearsalFlagSeen ? Theme.green : Theme.secondary
                                    font.family: Theme.bodyFamily
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                }
                                Text {
                                    textFormat: Text.PlainText
                                    text: (App.rehearsalStopSeen ? "\u2713 " : "\u25CB ") + qsTr("Stop")
                                    color: App.rehearsalStopSeen ? Theme.green : Theme.secondary
                                    font.family: Theme.bodyFamily
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                }
                            }
                            Text {
                                visible: App.rehearsalMessage !== ""
                                width: parent.width
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                                text: App.rehearsalMessage
                                color: Theme.secondary
                                font.family: Theme.bodyFamily
                                font.pixelSize: 10
                            }
                            Text {
                                visible: App.rehearsalDuplicateWarning !== ""
                                width: parent.width
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                                text: App.rehearsalDuplicateWarning
                                color: Theme.orange
                                font.family: Theme.bodyFamily
                                font.pixelSize: 10
                                font.weight: Font.Medium
                            }
                            Row {
                                spacing: 8
                                SettingsRow.ActionButton {
                                    primary: App.rehearsalState === "passed"
                                    text: qsTr("Done")
                                    onClicked: App.endShortcutTest()
                                }
                                SettingsRow.ActionButton {
                                    text: qsTr("Try again")
                                    onClicked: App.startShortcutTest()
                                }
                            }
                        }
                    }
                    SettingsRow.HintBox {
                        width: parent.width
                        text: App.shortcutsBindingHint
                    }
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: qsTr("The first starts and stops a recording, the second flags a moment.")
                        textFormat: Text.PlainText
                        color: Theme.secondary
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                    }
                }
            }

            // Windows hides tray icons in the ^ overflow menu until they are dragged out; this says how.
            Rectangle {
                visible: win.onWindows
                width: content.width
                height: 1
                color: Theme.hairline
            }
            SettingsRow {
                objectName: "keepInView"
                visible: win.onWindows
                width: content.width
                title: qsTr("Keep ReelBrief in view")
                description: qsTr("ReelBrief lives in the system tray. Drag its icon from the ^ menu onto the taskbar.")
            }

            Rectangle {
                visible: phone.visible
                width: content.width
                height: 1
                color: Theme.hairline
            }

            // 6. Phone recording (optional).
            Column {
                id: phone
                objectName: "phone"
                visible: !SetupCheck.checking && SetupCheck.error === ""
                width: content.width
                spacing: 8
                LabelText { text: qsTr("Phone recording (optional)") }
                SettingsRow.CheckLine {
                    width: parent.width
                    ok: SetupCheck.androidReady
                    title: qsTr("Android phone")
                    detail: SetupCheck.androidReady ? qsTr("Ready") : qsTr("Not set up")
                }
                Text {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: SetupCheck.androidReady
                          ? qsTr("Turn on USB debugging on the phone, plug it in, and choose it in the ReelBrief panel.")
                          : (SetupCheck.canDownloadAndroidTools
                             ? qsTr("Download the Android phone helper (scrcpy + adb, ~%1 MB) once from GitHub. Checked before use; recordings stay on this computer.").arg(SetupCheck.androidDownloadApproxMB)
                             : qsTr("Install adb to connect to the phone and read its logs, and scrcpy to record its screen. Turn on USB debugging, plug in the phone and choose it in the panel."))
                    textFormat: Text.PlainText
                    color: SetupCheck.androidReady ? Theme.secondary : Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                }
                SettingsRow.ActionButton {
                    objectName: "downloadAndroidTools"
                    visible: !SetupCheck.androidReady && SetupCheck.canDownloadAndroidTools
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
                    objectName: "androidDownloadError"
                    visible: !SetupCheck.androidReady && SetupCheck.canDownloadAndroidTools && SetupCheck.androidDownloadError !== ""
                    width: parent.width
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    text: SetupCheck.androidDownloadError
                    color: Theme.flag
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                }
                Repeater {
                    model: (SetupCheck.androidReady || SetupCheck.canDownloadAndroidTools) ? [] : SetupCheck.phoneItems
                    Column {
                        id: phoneItem
                        required property var modelData
                        visible: !modelData.found
                        width: phone.width
                        spacing: 4
                        Text {
                            width: parent.width
                            text: phoneItem.modelData.label
                            textFormat: Text.PlainText
                            color: Theme.ink
                            font.family: Theme.bodyFamily
                            font.pixelSize: 12
                            font.weight: Font.Bold
                        }
                        SettingsRow.HintBox {
                            width: parent.width
                            text: phoneItem.modelData.hint !== "" ? phoneItem.modelData.hint : qsTr("Not found.")
                        }
                    }
                }
            }

            Rectangle {
                visible: App.canLogClicks
                width: content.width
                height: 1
                color: Theme.hairline
            }

            // 7. Advanced: click logging (Windows only).
            Column {
                objectName: "advanced"
                visible: App.canLogClicks
                width: content.width
                spacing: 8
                LabelText { text: qsTr("Advanced") }
                SettingsRow {
                    width: parent.width
                    title: qsTr("Add my clicks as steps")
                    description: qsTr("Off by default. Writes down when and where you click and which app and window was in front, so your AI can repeat your steps. Never records typing or what is in text fields.")
                    SettingsRow.ToggleSwitch {
                        label: qsTr("Add my clicks as steps")
                        checked: Prefs.logClicks
                        onToggled: Prefs.logClicks = !Prefs.logClicks
                    }
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // 8. Done.
            Item {
                width: content.width
                height: doneButton.height
                SettingsRow.ActionButton {
                    id: doneButton
                    objectName: "doneButton"
                    anchors.right: parent.right
                    primary: true
                    text: win.allReady ? qsTr("Done \u2014 Ready to Record") : qsTr("I'll Finish Later")
                    onClicked: {
                        win.close()
                        App.completeSetup()
                    }
                }
            }
        }
    }

    // A thin scroll bar, only when the content is taller than the screen allows. Drag it or use the wheel.
    Rectangle {
        visible: win.scrollable
        x: win.width - width - 3
        y: 3 + flick.visibleArea.yPosition * (win.height - 6)
        width: 6
        height: Math.max(24, flick.visibleArea.heightRatio * (win.height - 6))
        radius: 3
        color: Qt.alpha(Theme.ink, scrollTrack.pressed || scrollTrack.containsMouse ? 0.45 : 0.28)
    }
    MouseArea {
        id: scrollTrack
        visible: win.scrollable
        x: win.width - 14
        width: 14
        height: win.height
        hoverEnabled: true
        function seek(position: real): void {
            const ratio = Math.max(0, Math.min(1, position / height))
            flick.contentY = ratio * (flick.contentHeight - flick.height)
        }
        onPressed: mouse => seek(mouse.y)
        onPositionChanged: mouse => { if (pressed) seek(mouse.y) }
    }

    // "More below": over a fade at the bottom while there is more to see.
    Item {
        id: more
        objectName: "moreBelow"
        visible: win.scrollable && flick.contentY < flick.contentHeight - flick.height - 4
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: 72
        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                GradientStop { position: 0; color: Qt.alpha(Theme.base, 0) }
                GradientStop { position: 1; color: Theme.base }
            }
        }
        SettingsRow.ActionButton {
            anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 12 }
            text: qsTr("More below \u2193")
            onClicked: {
                pageScroll.to = Math.min(flick.contentHeight - flick.height, flick.contentY + flick.height * 0.8)
                pageScroll.restart()
            }
        }
    }
    NumberAnimation {
        id: pageScroll
        target: flick
        property: "contentY"
        duration: Desktop.reducedMotion ? 0 : 220
        easing.type: Easing.OutQuad
    }
}
