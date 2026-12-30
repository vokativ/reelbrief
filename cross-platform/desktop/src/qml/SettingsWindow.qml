pragma ComponentBehavior: Bound
import QtQuick
import ReelBrief

// Settings: every choice of Prefs in the Mac app's words, plus the two folders and a way back to Setup.
// Each switch writes through at once (Prefs saves by itself), so there is no Save button. A normal window with the
// system's close button; Esc closes it too. As tall as its content, a thin scroll bar when the screen is too short.
Window {
    id: win

    readonly property int margin: 22
    readonly property int maxHeight: Math.max(360, (Screen.desktopAvailableHeight > 0 ? Screen.desktopAvailableHeight : 800) - 80)
    readonly property bool scrollable: flick.contentHeight > flick.height + 1
    // [{value, label}] for the pickers. The languages the speech engine knows, as BCP-47 codes.
    readonly property var languages: [
        { value: "", label: qsTr("Automatic") },
        { value: "ar-SA", label: "Arabic" },
        { value: "bg-BG", label: "Bulgarian" },
        { value: "ca-ES", label: "Catalan" },
        { value: "zh-CN", label: "Chinese" },
        { value: "hr-HR", label: "Croatian" },
        { value: "cs-CZ", label: "Czech" },
        { value: "da-DK", label: "Danish" },
        { value: "nl-NL", label: "Dutch" },
        { value: "en", label: "English" },
        { value: "fi-FI", label: "Finnish" },
        { value: "fr-FR", label: "French" },
        { value: "de-DE", label: "German" },
        { value: "el-GR", label: "Greek" },
        { value: "he-IL", label: "Hebrew" },
        { value: "hi-IN", label: "Hindi" },
        { value: "hu-HU", label: "Hungarian" },
        { value: "id-ID", label: "Indonesian" },
        { value: "it-IT", label: "Italian" },
        { value: "ja-JP", label: "Japanese" },
        { value: "ko-KR", label: "Korean" },
        { value: "nb-NO", label: "Norwegian" },
        { value: "pl-PL", label: "Polish" },
        { value: "pt-PT", label: "Portuguese" },
        { value: "pt-BR", label: "Portuguese (Brazil)" },
        { value: "ro-RO", label: "Romanian" },
        { value: "ru-RU", label: "Russian" },
        { value: "sr-RS", label: "Serbian" },
        { value: "sk-SK", label: "Slovak" },
        { value: "sl-SI", label: "Slovenian" },
        { value: "es-ES", label: "Spanish" },
        { value: "sv-SE", label: "Swedish" },
        { value: "th-TH", label: "Thai" },
        { value: "tr-TR", label: "Turkish" },
        { value: "uk-UA", label: "Ukrainian" },
        { value: "vi-VN", label: "Vietnamese" }
    ]
    // The list above, plus the language in the settings file when it is none of them (set by hand or by an older version).
    readonly property var languageOptions: {
        const code = Prefs.speechLanguage
        for (let i = 0; i < languages.length; ++i) {
            if (languages[i].value === code)
                return languages
        }
        return [{ value: code, label: code }].concat(languages)
    }
    readonly property var sensitivities: [
        { value: "low", title: qsTr("Low"), caption: qsTr("Big changes"),
          example: qsTr("Only big changes, like a new page or window. A menu opening doesn't count.") },
        { value: "medium", title: qsTr("Medium"), caption: qsTr("+ Menus"),
          example: qsTr("Big changes, plus menus and popups opening.") },
        { value: "high", title: qsTr("High"), caption: qsTr("Very fine"),
          example: qsTr("Even very small changes, like an icon or a few letters. Most pictures.") }
    ]
    // Running apps with windows, for "Only this app" (Windows). Read again each time the window opens.
    property var apps: []
    readonly property var appOptions: {
        const options = [{ value: "", label: qsTr("Whole screen") }]
        let known = Prefs.onlyAppId === ""
        for (let i = 0; i < apps.length; ++i) {
            known = known || apps[i].path === Prefs.onlyAppId
            options.push({ value: apps[i].path, label: qsTr("Only %1").arg(apps[i].name) })
        }
        // The chosen app is not running now: keep it in the list, so the pick does not vanish.
        if (!known)
            options.splice(1, 0, { value: Prefs.onlyAppId, label: qsTr("Only %1").arg(Prefs.onlyAppName !== "" ? Prefs.onlyAppName : Prefs.onlyAppId) })
        return options
    }

    function refreshApps(): void {
        apps = AppWindows.supported ? AppWindows.list() : []
    }

    // The window is as tall as its content (or the screen allows); minimum, maximum and height all follow this one
    // value, so none of them depends on another.
    readonly property int wantedHeight: Math.min(content.height + 2 * margin, maxHeight)
    width: 440
    height: wantedHeight
    minimumWidth: width
    maximumWidth: width
    minimumHeight: wantedHeight
    maximumHeight: wantedHeight
    visible: false
    color: Theme.base
    flags: Qt.Dialog
    title: qsTr("ReelBrief Settings")

    onVisibleChanged: {
        if (visible) {
            refreshApps()
            SetupCheck.refresh()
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
            spacing: 12

            // Recording in progress: say that most changes wait.
            Rectangle {
                objectName: "recordingNote"
                visible: App.recording
                width: content.width
                height: recordingText.height + 20
                radius: 8
                color: Qt.alpha(Theme.rec, 0.08)
                border.width: 1
                border.color: Qt.alpha(Theme.rec, 0.25)
                Rectangle { x: 10; y: 14; width: 8; height: 8; radius: 4; color: Theme.rec }
                Text {
                    id: recordingText
                    x: 26
                    y: 10
                    width: parent.width - 36
                    wrapMode: Text.WordWrap
                    text: qsTr("Recording in progress. Most changes take effect from your next recording.")
                    textFormat: Text.PlainText
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                    font.weight: Font.Medium
                }
            }

            // Each time you record
            LabelText { text: qsTr("Each time you record") }
            SettingsRow {
                width: content.width
                title: qsTr("Ask which mode to use")
                description: qsTr("Shows Brief / Brief + Video / Video before recording starts.")
                SettingsRow.ToggleSwitch {
                    objectName: "askSwitch"
                    label: qsTr("Ask which mode to use")
                    checked: Prefs.askBeforeRecording
                    onToggled: Prefs.askBeforeRecording = !Prefs.askBeforeRecording
                }
            }
            SettingsRow {
                width: content.width
                title: qsTr("Play sounds")
                description: qsTr("When recording starts and stops, when you flag, and when the brief is ready.")
                SettingsRow.ToggleSwitch {
                    objectName: "soundsSwitch"
                    label: qsTr("Play sounds")
                    checked: Prefs.soundsEnabled
                    onToggled: Prefs.soundsEnabled = !Prefs.soundsEnabled
                }
            }
            SettingsRow {
                objectName: "pillVisibilityRow"
                width: content.width
                title: qsTr("Recording pill in video")
                description: Desktop.pillCaptureDetail
                Text {
                    text: Desktop.pillCaptureStatus
                    textFormat: Text.PlainText
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                }
            }
            SettingsRow {
                objectName: "hidePillRow"
                visible: Qt.platform.os !== "windows"
                width: content.width
                title: qsTr("Hide pill while recording")
                description: App.canHidePill
                             ? (App.hidePillFlagWarning !== "" ? App.hidePillFlagWarning
                                : qsTr("Keeps the recording pill off screen. Launching ReelBrief again always opens the panel with a Stop button."))
                             : App.hidePillBlocker
                SettingsRow.ToggleSwitch {
                    objectName: "hidePillSwitch"
                    label: qsTr("Hide pill while recording")
                    checked: Prefs.hidePillWhileRecording && App.canHidePill
                    onToggled: if (App.canHidePill) Prefs.hidePillWhileRecording = !Prefs.hidePillWhileRecording
                }
            }
            SettingsRow {
                objectName: "shortcutsRow"
                visible: Qt.platform.os !== "windows"
                stacked: true
                width: content.width
                title: qsTr("Shortcuts")
                description: qsTr("Record: %1%2 \u00B7 Flag: %3%4")
                             .arg(App.recordShortcut)
                             .arg(App.recordShortcutVerified ? qsTr(" (tested)") : "")
                             .arg(App.flagShortcut)
                             .arg(App.flagShortcutVerified ? qsTr(" (tested)") : "")
                Row {
                    spacing: 8
                    SettingsRow.ActionButton {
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
                        visible: App.portalShortcutsAvailable
                        text: App.portalShortcutsState === "ready" && App.portalShortcutsVersion >= 2
                              ? qsTr("Change\u2026") : qsTr("Set up\u2026")
                        onClicked: {
                            if (App.portalShortcutsState === "ready" && App.portalShortcutsVersion >= 2)
                                App.configurePortalShortcuts()
                            else
                                App.setupPortalShortcuts()
                        }
                    }
                }
            }
            Rectangle {
                visible: Qt.platform.os !== "windows" && App.rehearsalState !== "idle"
                width: content.width
                height: settingsRehearsalCol.implicitHeight + 14
                radius: 8
                color: Theme.faint
                border.width: 1
                border.color: App.rehearsalDuplicateWarning !== "" ? Theme.orange : Theme.hairline
                Column {
                    id: settingsRehearsalCol
                    x: 10
                    y: 7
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
                        spacing: 12
                        Text {
                            textFormat: Text.PlainText
                            text: (App.rehearsalRecordSeen ? "\u2713 " : "\u25CB ") + qsTr("Record")
                            color: App.rehearsalRecordSeen ? Theme.green : Theme.secondary
                            font.family: Theme.bodyFamily
                            font.pixelSize: 11
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: (App.rehearsalFlagSeen ? "\u2713 " : "\u25CB ") + qsTr("Flag")
                            color: App.rehearsalFlagSeen ? Theme.green : Theme.secondary
                            font.family: Theme.bodyFamily
                            font.pixelSize: 11
                        }
                        Text {
                            textFormat: Text.PlainText
                            text: (App.rehearsalStopSeen ? "\u2713 " : "\u25CB ") + qsTr("Stop")
                            color: App.rehearsalStopSeen ? Theme.green : Theme.secondary
                            font.family: Theme.bodyFamily
                            font.pixelSize: 11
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

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // The brief
            LabelText { text: qsTr("Your brief") }
            SettingsRow {
                width: content.width
                title: qsTr("Check notes after each recording")
                description: qsTr("Opens a window where you can fix words, delete a note, or mark bugs and ideas before copying the AI prompt.")
                SettingsRow.ToggleSwitch {
                    objectName: "reviewSwitch"
                    label: qsTr("Check notes after each recording")
                    checked: Prefs.reviewAfterRecording
                    onToggled: Prefs.reviewAfterRecording = !Prefs.reviewAfterRecording
                }
            }
            SettingsRow {
                width: content.width
                title: qsTr("Sort notes into types")
                description: qsTr("Marks each note as a Bug, Idea, Question or Works well in the brief and the AI prompt. ReelBrief suggests a type; you decide.")
                SettingsRow.ToggleSwitch {
                    objectName: "sortSwitch"
                    label: qsTr("Sort notes into types")
                    checked: Prefs.sortNotesIntoTypes
                    onToggled: Prefs.sortNotesIntoTypes = !Prefs.sortNotesIntoTypes
                }
            }
            SettingsRow {
                width: content.width
                title: qsTr("Save subtitles with videos")
                description: qsTr("When your voice is recognised, a subtitle file (.srt) is saved next to the video \u2014 for video players and YouTube, or as a starting point for your AI.")
                SettingsRow.ToggleSwitch {
                    objectName: "subtitlesSwitch"
                    label: qsTr("Save subtitles with videos")
                    checked: Prefs.saveSubtitles
                    onToggled: Prefs.saveSubtitles = !Prefs.saveSubtitles
                }
            }
            // The built-in speech model (Windows package) understands English only: say so instead of offering more.
            SettingsRow {
                objectName: "languageFixed"
                visible: SetupCheck.voiceModelEnglishOnly
                width: content.width
                title: qsTr("Language you speak")
                description: qsTr("The built-in speech model understands English.")
                Text {
                    text: qsTr("English")
                    textFormat: Text.PlainText
                    color: Theme.ink
                    font.family: Theme.bodyFamily
                    font.pixelSize: 13
                    font.weight: Font.Medium
                }
            }
            SettingsRow {
                visible: !SetupCheck.voiceModelEnglishOnly
                width: content.width
                stacked: true
                title: qsTr("Language you speak")
                description: qsTr("Automatic works out the language from your voice.")
                SettingsRow.ListPicker {
                    objectName: "languagePicker"
                    width: parent.width
                    options: win.languageOptions
                    current: Prefs.speechLanguage
                    onPicked: value => Prefs.speechLanguage = value
                }
            }
            SettingsRow {
                width: content.width
                stacked: true
                title: qsTr("How closely to look for changes")
                description: qsTr("When the screen changes while you talk, your brief shows it before and after. How small a change should count?")
                Column {
                    width: parent.width
                    spacing: 8
                    Row {
                        spacing: 8
                        Repeater {
                            model: win.sensitivities
                            SettingsRow.Choice {
                                required property var modelData
                                width: (content.width - 16) / 3
                                title: modelData.title
                                caption: modelData.caption
                                selected: Prefs.sensitivity === modelData.value
                                onPicked: Prefs.sensitivity = modelData.value
                            }
                        }
                    }
                    Text {
                        objectName: "sensitivityExample"
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: {
                            for (let i = 0; i < win.sensitivities.length; ++i) {
                                if (win.sensitivities[i].value === Prefs.sensitivity)
                                    return win.sensitivities[i].example
                            }
                            return ""
                        }
                        textFormat: Text.PlainText
                        color: Theme.secondary
                        font.family: Theme.bodyFamily
                        font.pixelSize: 11
                    }
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // Folders
            LabelText { text: qsTr("Folders") }
            SettingsRow {
                width: content.width
                stacked: true
                title: qsTr("Notes are saved to")
                description: qsTr("Used for every recording until you change it.")
                SettingsRow.FolderField {
                    objectName: "saveFolder"
                    width: parent.width
                    path: App.saveFolder
                    dialogTitle: qsTr("Choose where notes are saved")
                    onChosen: folder => App.saveFolder = folder
                }
            }
            SettingsRow {
                width: content.width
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

            // Advanced (Windows): clicks, and recording just one app.
            Rectangle {
                visible: advanced.visible
                width: content.width
                height: 1
                color: Theme.hairline
            }
            Column {
                id: advanced
                objectName: "advanced"
                visible: App.canLogClicks || AppWindows.supported
                width: content.width
                spacing: 12
                LabelText { text: qsTr("Advanced") }
                SettingsRow {
                    visible: App.canLogClicks
                    width: parent.width
                    title: qsTr("Add my clicks as steps")
                    description: qsTr("Off by default. Writes down when and where you click and which app and window was in front, so your AI can repeat your steps. Never records typing or what is in text fields.")
                    SettingsRow.ToggleSwitch {
                        objectName: "clicksSwitch"
                        label: qsTr("Add my clicks as steps")
                        checked: Prefs.logClicks
                        onToggled: Prefs.logClicks = !Prefs.logClicks
                    }
                }
                SettingsRow {
                    visible: App.canLogClicks && Prefs.logClicks
                    width: parent.width
                    title: qsTr("Name the buttons I click")
                    description: qsTr("Turns \u201Cclicked at (812, 440)\u201D into \u201Cclicked the Save button\u201D. The names come from the accessibility information Windows keeps for each app, so a few apps may not give any.")
                    SettingsRow.ToggleSwitch {
                        objectName: "namesSwitch"
                        label: qsTr("Name the buttons I click")
                        checked: Prefs.nameClicks
                        onToggled: Prefs.nameClicks = !Prefs.nameClicks
                    }
                }
                SettingsRow {
                    visible: AppWindows.supported
                    width: parent.width
                    stacked: true
                    title: qsTr("What to record")
                    description: Prefs.onlyAppId === ""
                                 ? qsTr("Everything on the screen is recorded. Or pick one app: only its windows are recorded, and other apps and notifications stay out.")
                                 : qsTr("Only this app's windows are recorded. Other apps and notifications stay out of the video and pictures.")
                    Column {
                        width: parent.width
                        spacing: 8
                        SettingsRow.ListPicker {
                            objectName: "appPicker"
                            width: parent.width
                            options: win.appOptions
                            current: Prefs.onlyAppId
                            onPicked: value => {
                                let name = ""
                                for (let i = 0; i < win.apps.length; ++i) {
                                    if (win.apps[i].path === value)
                                        name = win.apps[i].name
                                }
                                // The app that was chosen before and is not running now keeps its name.
                                if (value !== "" && name === "" && value === Prefs.onlyAppId)
                                    name = Prefs.onlyAppName
                                Prefs.onlyAppName = name
                                Prefs.onlyAppId = value
                            }
                        }
                        SettingsRow.ActionButton {
                            text: qsTr("Refresh the list")
                            onClicked: win.refreshApps()
                        }
                    }
                }
            }

            Rectangle { width: content.width; height: 1; color: Theme.hairline }

            // Setup again
            SettingsRow {
                width: content.width
                title: qsTr("Welcome & Setup")
                description: qsTr("Check the microphone, the speech tools, the folders and the shortcuts.")
                SettingsRow.ActionButton {
                    objectName: "openSetup"
                    text: qsTr("Open Setup\u2026")
                    onClicked: App.showSetup()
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
}
