// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Layouts

// Projection — output display, fade defaults, multi-output.
// Output display + Projection mode are wired to OutputService.
//
// There is no Resolution row. SettingsService.outputResolution still
// persists, but nothing renders at it: the projection always uses the
// display's native geometry. A control that changed nothing read as broken,
// so it stays out of the UI until render-time scaling exists (issue #18).
Item {
    id: root

    property bool clearOnIdle: false

    // ── Multi-output helpers ────────────────────────────────────────────
    // Every output that owns a window and is not the audience projector.
    // NDI is excluded because it renders to a network stream, not a display,
    // and is configured on its own settings page; primary is excluded
    // because the Output section at the top of this page already owns it.
    //
    // Bound straight to OutputService.outputs — a Q_PROPERTY with a NOTIFY —
    // so every row re-reads on any registry change without a bump counter.
    // Safe here (and not in Main.qml, where the same binding would rebuild
    // live output windows) because rebuilding a settings row costs nothing.
    readonly property var _extraOutputs: {
        const list = OutputService.outputs
        let out = []
        for (let i = 0; i < list.length; i++) {
            const b = list[i]
            if (b.id === "primary" || b.role === "ndi") continue
            out.push(b)
        }
        return out
    }

    readonly property int _screenCount: OutputService.screens.length

    // ── Transition helpers ──────────────────────────────────────────────
    // Outputs that render the audience view and so run transitions: the
    // projector, NDI (its headless scene reads the "ndi" entry in either
    // output mode), and any extra output mirroring the audience. Stage
    // monitors show the presenter view, which has no transitions.
    readonly property var _transitionOutputs: {
        const list = OutputService.outputs
        let out = []
        for (let i = 0; i < list.length; i++) {
            const b = list[i]
            if (b.id !== "primary" && b.role !== "ndi" && b.contentMode !== "mirror") continue
            const label = b.id === "primary" ? qsTr("Projector")
                        : b.id === "ndi"     ? qsTr("NDI")
                        : (b.displayName || b.id)
            out.push({ label: label, value: b.id })
        }
        return out
    }
    property string _transitionOutput: "primary"
    // An output removed (or switched to the stage view) while it is picked
    // would leave every row reading defaults and every edit going nowhere.
    on_TransitionOutputsChanged: {
        if (!_transitionOutputs.some(function(o) { return o.value === _transitionOutput }))
            _transitionOutput = "primary"
    }

    readonly property var _transitionTypes: {
        const all = [
            { label: qsTr("Cut"),                value: "cut" },
            { label: qsTr("Crossfade"),          value: "crossfade" },
            { label: qsTr("Fade through black"), value: "fadeBlack" },
        ]
        const fade = [
            { label: qsTr("Cut"),  value: "cut" },
            { label: qsTr("Fade"), value: "crossfade" },
        ]
        return [
            { type: "lyrics",    label: qsTr("Lyrics"),
              description: qsTr("Moving between song slides and songs"), styles: all },
            { type: "scripture", label: qsTr("Scripture"),
              description: qsTr("Moving between verses and passages"), styles: all },
            { type: "media",     label: qsTr("Media"),
              description: qsTr("Pictures, videos and presentations"), styles: all },
            { type: "logo",      label: qsTr("Logo"),
              description: qsTr("Showing and hiding the logo"), styles: all },
            { type: "clear",     label: qsTr("Clear"),
              description: qsTr("Clearing the screen and bringing content back"), styles: fade },
        ]
    }

    readonly property var _clearScopes: [
        { label: qsTr("Text only"),  value: "text" },
        { label: qsTr("Everything"), value: "all" },
    ]

    // Combobox shows its value as-is, so the pickers below hold labels and
    // these map them to and from the stored values.
    function _labelOf(opts, v) {
        for (let i = 0; i < opts.length; i++) if (opts[i].value === v) return opts[i].label
        return opts.length > 0 ? opts[0].label : ""
    }
    function _valueOf(opts, label) {
        for (let i = 0; i < opts.length; i++) if (opts[i].label === label) return opts[i].value
        return ""
    }
    function _labels(opts) { return opts.map(function(o) { return o.label }) }

    readonly property var _durationOptions: [
        { label: qsTr("Instant"),             value: "0" },
        { label: qsTr("Fast (150 ms)"),       value: "150" },
        { label: qsTr("Normal (280 ms)"),     value: "280" },
        { label: qsTr("Slow (500 ms)"),       value: "500" },
        { label: qsTr("Very slow (1000 ms)"), value: "1000" },
    ]
    // Snap a stored duration onto the nearest preset at or above it, so a
    // value set some other way still shows a choice.
    function _durationPreset(ms) {
        if (ms <= 0)   return "0"
        if (ms <= 150) return "150"
        if (ms <= 280) return "280"
        if (ms <= 500) return "500"
        return "1000"
    }

    // label, not name: two TVs of the same model share a name, and label
    // numbers them left to right (ScreenMatch.h). The pickers below match
    // the chosen text back to a screen, so it has to be unique.
    function _screenLabel(i) {
        const list = OutputService.screens
        if (i < 0 || i >= list.length) return qsTr("Not assigned")
        const s = list[i]
        return (s.label || s.name) + (s.isPrimary ? qsTr(" (primary)") : "")
    }

    // "Not assigned" is a real, selectable choice, not just an empty state:
    // it parks an output without deleting it, so a stage monitor used only
    // at Christmas keeps its theme pins and transition tuning through the
    // rest of the year.
    readonly property var _screenOptions: {
        let out = [{ label: qsTr("Not assigned"), value: "-1" }]
        const list = OutputService.screens
        for (let i = 0; i < list.length; i++) {
            out.push({ label: (list[i].label || list[i].name) + (list[i].isPrimary ? qsTr(" (primary)") : ""),
                       value: String(i) })
        }
        return out
    }


    // Local error banner for the Fonts subsection at the bottom. Lives at
    // the root so the section header / Flickable can both reach it; the
    // 5s auto-clear matches the Themes tab's pattern so feedback is
    // transient but visible.
    property string _fontError: ""
    Timer {
        id: fontErrorClearTimer
        interval: 5000
        onTriggered: root._fontError = ""
    }

    Flickable {
        anchors.fill: parent
        contentHeight: layout.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: layout
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Theme.space.xl
            anchors.rightMargin: Theme.space.xl
            anchors.topMargin: Theme.space.xxxl
            spacing: 0

            // ── OUTPUT ───────────────────────────────────────────────────
            SettingsSectionHeader { title: qsTr("Output"); first: true }

            SettingRow {
                title: qsTr("Output display")
                description: qsTr("Which screen receives projection output")
                Combobox {
                    width: 240
                    searchable: false
                    options: OutputService.screens.map(function(s) {
                        return (s.label || s.name) + (s.isPrimary ? qsTr(" (primary)") : "")
                    })
                    value: {
                        const s = OutputService.screens[OutputService.selectedScreenIndex]
                        return s ? ((s.label || s.name) + (s.isPrimary ? qsTr(" (primary)") : "")) : ""
                    }
                    onValueSelected: function(v) {
                        for (let i = 0; i < OutputService.screens.length; i++) {
                            const s = OutputService.screens[i]
                            const label = (s.label || s.name) + (s.isPrimary ? qsTr(" (primary)") : "")
                            if (label === v) {
                                OutputService.selectedScreenIndex = i
                                return
                            }
                        }
                    }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            SettingRow {
                title: qsTr("Projection mode")
                description: qsTr("Windowed shows output in a movable preview window")
                Combobox {
                    width: 180
                    searchable: false
                    options: [qsTr("Fullscreen"), qsTr("Windowed")]
                    value: OutputService.projectionMode === OutputService.Windowed
                        ? qsTr("Windowed")
                        : qsTr("Fullscreen")
                    onValueSelected: function(v) {
                        OutputService.projectionMode = (v === qsTr("Windowed"))
                            ? OutputService.Windowed
                            : OutputService.Fullscreen
                    }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            // Taskbar / Alt-Tab presence for the projection window. Off routes
            // it through Qt.Tool so a fixed projector stops showing up in the
            // switcher — at the cost of the single-screen "click the taskbar
            // entry to surface it" route, hence the honest subtitle.
            SettingRow {
                title: qsTr("Show projection in Alt-Tab")
                description: qsTr("Also gives the projection a taskbar button; off hides it from both")
                ToggleSwitch {
                    value: SettingsService.projectionInAltTab
                    onToggled: SettingsService.projectionInAltTab = !SettingsService.projectionInAltTab }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            // Picks between the two arrangements for an output that shares
            // the console's display: the corner preview on top (off) and the
            // EasyWorship 7 style full-size output stacked directly under the
            // console (on). Applies with one display, or with several when the
            // output display above is the console's own screen. Not dimmed on
            // a desk where the output has its own screen: an operator
            // configuring this there is usually preparing for a one-monitor
            // venue. The subtitle explains the way back, the part people get
            // stuck on.
            SettingRow {
                title: qsTr("Same screen as the console: show output behind it")
                description: qsTr("The output fills the screen behind the console and shows wherever the console does not cover it. Click the output to bring it to the front. Click it again or press Esc to go back to the console. Off shows a small preview in the corner instead.")
                ToggleSwitch {
                    value: SettingsService.projectionBehindConsole
                    onToggled: SettingsService.projectionBehindConsole = !SettingsService.projectionBehindConsole }
            }

            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            // The live dock beside open dialogs (LiveControlsDock.qml). Lives
            // under Output because it is about keeping control of what the
            // audience sees, not about how the console looks. Flipping it
            // while this dialog is open shows or hides the dock right here,
            // which doubles as a preview of what the setting does.
            SettingRow {
                title: qsTr("Keep live controls beside dialogs")
                description: qsTr("Change slides or switch scripture while an editor or Settings is open")
                ToggleSwitch {
                    value: SettingsService.liveControlsOverDialogs
                    onToggled: SettingsService.liveControlsOverDialogs = !SettingsService.liveControlsOverDialogs }
            }

            // ── TRANSITIONS ──────────────────────────────────────────────
            // One style and duration per content type, per output. Every
            // picker's value reads OutputService.outputs first so it re-reads
            // on outputsChanged. Before that dependency the pickers bound to
            // plain function calls and kept showing the old choice after a
            // pick, which made the setting look broken.
            SettingsSectionHeader { title: qsTr("Transitions") }

            // Reduce Motion (Appearance) turns every transition into a cut.
            // Say so here, where the operator is wondering why their pick
            // isn't showing.
            Rectangle {
                visible: SettingsService.reduceMotion
                Layout.fillWidth: true
                Layout.preferredHeight: reduceMotionText.implicitHeight + 2 * Theme.space.sm
                color: Theme.color.brandSubtle
                border.color: Theme.color.brand
                border.width: 1
                Text {
                    id: reduceMotionText
                    anchors.fill: parent
                    anchors.margins: Theme.space.sm
                    verticalAlignment: Text.AlignVCenter
                    wrapMode: Text.WordWrap
                    text: qsTr("Reduce motion is on in Appearance, so every transition is a cut until you turn it off.")
                    color: Theme.color.textPrimary
                    font.family: Theme.font.family
                    font.pixelSize: Theme.font.smallSize
                }
            }

            SettingRow {
                visible: root._transitionOutputs.length > 1
                title: qsTr("Output")
                description: qsTr("Each output keeps its own transitions")
                Combobox {
                    width: 220
                    searchable: false
                    options: root._labels(root._transitionOutputs)
                    value: root._labelOf(root._transitionOutputs, root._transitionOutput)
                    onValueSelected: function(v) {
                        root._transitionOutput = root._valueOf(root._transitionOutputs, v)
                    }
                }
            }

            Repeater {
                model: root._transitionTypes
                delegate: ColumnLayout {
                    id: typeRow
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 0

                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

                    SettingRow {
                        title: typeRow.modelData.label
                        description: typeRow.modelData.description
                        Combobox {
                            width: 170
                            searchable: false
                            options: root._labels(typeRow.modelData.styles)
                            value: {
                                OutputService.outputs  // dep
                                const s = OutputService.transitionStyleFor(root._transitionOutput,
                                                                           typeRow.modelData.type)
                                // Clear only offers Cut and Fade.
                                return root._labelOf(typeRow.modelData.styles,
                                    (typeRow.modelData.type === "clear" && s === "fadeBlack") ? "crossfade" : s)
                            }
                            onValueSelected: function(v) {
                                OutputService.setTransitionStyleFor(root._transitionOutput, typeRow.modelData.type,
                                                                    root._valueOf(typeRow.modelData.styles, v))
                            }
                        }
                        Combobox {
                            width: 170
                            searchable: false
                            options: root._labels(root._durationOptions)
                            enabled: {
                                OutputService.outputs  // dep
                                return OutputService.transitionStyleFor(root._transitionOutput,
                                                                        typeRow.modelData.type) !== "cut"
                            }
                            opacity: enabled ? 1 : 0.5
                            value: {
                                OutputService.outputs  // dep
                                return root._labelOf(root._durationOptions, root._durationPreset(
                                    OutputService.transitionDurationFor(root._transitionOutput,
                                                                        typeRow.modelData.type)))
                            }
                            onValueSelected: function(v) {
                                OutputService.setTransitionDurationFor(root._transitionOutput, typeRow.modelData.type,
                                                                       parseInt(root._valueOf(root._durationOptions, v)))
                            }
                        }
                    }
                }
            }

            // What Clear takes off the picked output. Sits under the Clear
            // fade above it since both answer "what does Clear do here".
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }
            SettingRow {
                title: qsTr("Clear hides")
                description: qsTr("Everything also takes off backgrounds, pictures and lower third bars, so an NDI feed clears to nothing")
                Combobox {
                    width: 170
                    searchable: false
                    options: root._labels(root._clearScopes)
                    value: {
                        OutputService.outputs  // dep
                        return root._labelOf(root._clearScopes, OutputService.clearScope(root._transitionOutput))
                    }
                    onValueSelected: function(v) {
                        OutputService.setClearScope(root._transitionOutput, root._valueOf(root._clearScopes, v))
                    }
                }
            }

            // ── MULTIPLE OUTPUTS ─────────────────────────────────────────
            // Was a set of disabled mockups labelled "v1.1 preview". The
            // registry behind them (OutputService) was always real; what was
            // missing was a per-output DISPLAY assignment, so no second
            // window had anywhere to go. Now that each OutputBinding carries
            // its own screen, enabled flag and content mode, these rows drive
            // the registry directly and Main.qml instantiates a window per
            // enabled row.
            SettingsSectionHeader { title: qsTr("Multiple Outputs") }

            // Single-display machines can still configure outputs — an
            // operator sets the church up on a laptop midweek — they just
            // cannot USE them, so say so once here rather than leaving every
            // row to look broken.
            Rectangle {
                visible: root._screenCount <= 1
                Layout.fillWidth: true
                Layout.preferredHeight: 40
                radius: 0
                color: Theme.color.brandSubtle
                border.color: Theme.color.brand
                border.width: 1

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.space.md
                    anchors.rightMargin: Theme.space.md
                    spacing: Theme.space.sm

                    AppIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: "info"
                        color: Theme.color.brand
                        size: Theme.icon.sm
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - Theme.icon.sm - Theme.space.sm * 2
                        text: qsTr("Only one display is connected. Extra outputs show as a small corner preview until a second screen is plugged in.")
                        color: Theme.color.textSecondary
                        elide: Text.ElideRight
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.smallSize
                    }
                }
            }

            // Primary — listed for completeness so this section answers
            // "what is Crater driving right now?" in one place, but not
            // editable here: its screen and window mode are the Output
            // section at the top of this page, and duplicating those
            // controls would give the operator two places to change one
            // thing.
            Item {
                Layout.fillWidth: true
                Layout.topMargin: Theme.space.md
                Layout.preferredHeight: Math.max(primaryIdentity.implicitHeight, primaryScreenLabel.implicitHeight)
                                        + Theme.space.sm * 2

                Row {
                    id: primaryIdentity
                    anchors.left: parent.left
                    anchors.right: primaryScreenLabel.left
                    anchors.rightMargin: Theme.space.lg
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.space.md

                    AppIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: "monitor"
                        color: Theme.color.brand
                        size: Theme.icon.md
                    }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - Theme.icon.md - parent.spacing
                        spacing: 2
                        Text {
                            width: parent.width
                            wrapMode: Text.WordWrap
                            text: qsTr("Primary Output")
                            color: Theme.color.textPrimary
                            font.family: Theme.font.family
                            font.pixelSize: Theme.font.bodySize
                            font.weight: Theme.font.weightMedium
                        }
                        Text {
                            width: parent.width
                            wrapMode: Text.WordWrap
                            text: qsTr("Audience screen, configured under Output above")
                            color: Theme.color.textTertiary
                            font.family: Theme.font.family
                            font.pixelSize: Theme.font.smallSize
                        }
                    }
                }

                Text {
                    id: primaryScreenLabel
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    text: root._screenLabel(OutputService.selectedScreenIndex)
                    color: Theme.color.textSecondary
                    font.family: Theme.font.family
                    font.pixelSize: Theme.font.smallSize
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            // ── One row per extra output ─────────────────────────────────
            Repeater {
                model: root._extraOutputs

                delegate: Item {
                    id: outRow
                    Layout.fillWidth: true
                    // Height follows the content: the identity column wraps
                    // beside the controls, plus the warning line when shown.
                    Layout.preferredHeight: Theme.space.sm
                                            + Math.max(outIdentity.implicitHeight, outControls.implicitHeight)
                                            + (outRow._warning.length > 0
                                               ? Theme.space.sm + outWarning.implicitHeight : 0)
                                            + Theme.space.sm + 1

                    readonly property string _id: modelData.id
                    readonly property bool   _isStageMode: modelData.contentMode === "stage"
                    // Built-ins cannot be unregistered (OutputService refuses),
                    // so the row must not offer it.
                    readonly property bool   _removable: modelData.id !== "stage"

                    // One warning line, most-actionable first. Order matters:
                    // an output on the console screen is a worse problem than
                    // an unassigned one, because the unassigned output is
                    // simply dark whereas the console one covers the controls.
                    readonly property string _warning: {
                        if (!modelData.enabled) return ""
                        const idx = modelData.screenIndex
                        if (idx < 0) {
                            return modelData.screenName.length > 0
                                ? qsTr("Display \"%1\" is not connected — this output is dark until it returns.")
                                      .arg(modelData.screenName)
                                : qsTr("No display assigned. Pick one for this output to appear.")
                        }
                        const screens = OutputService.screens
                        if (idx < screens.length && screens[idx].isPrimary
                            && root._screenCount > 1) {
                            return qsTr("This is the screen the console is on. The output will stay behind the console rather than cover it.")
                        }
                        if (OutputService.screenIsContested(modelData.id, idx)) {
                            return qsTr("Another output is already using this display.")
                        }
                        return ""
                    }

                    Row {
                        id: outIdentity
                        anchors.left: parent.left
                        anchors.right: outControls.left
                        anchors.rightMargin: Theme.space.lg
                        anchors.top: parent.top
                        anchors.topMargin: Theme.space.sm
                        spacing: Theme.space.md

                        AppIcon {
                            anchors.verticalCenter: outName.verticalCenter
                            name: outRow._isStageMode ? "tv" : "monitor"
                            color: modelData.enabled ? Theme.color.textSecondary
                                                     : Theme.color.textTertiary
                            size: Theme.icon.md
                        }

                        Column {
                            id: outName
                            spacing: 2
                            width: parent.width - Theme.icon.md - Theme.space.md

                            // Editable in place rather than behind a rename
                            // dialog: a second modal opened from inside the
                            // settings modal would replace it (AppState holds
                            // one activeModal), closing the page the operator
                            // is working on.
                            TextInput {
                                id: nameInput
                                width: parent.width
                                clip: true
                                text: modelData.displayName
                                color: Theme.color.textPrimary
                                font.family: Theme.font.family
                                font.pixelSize: Theme.font.bodySize
                                font.weight: Theme.font.weightMedium
                                selectByMouse: true
                                onEditingFinished: OutputService.setDisplayName(outRow._id, text)
                                HoverHandler { cursorShape: Qt.IBeamCursor }
                            }
                            Text {
                                width: parent.width
                                wrapMode: Text.WordWrap
                                text: outRow._isStageMode
                                        ? qsTr("Presenter view: live text, speaker notes, what is next")
                                        : qsTr("Mirrors the audience render, with its own theme and transition")
                                color: Theme.color.textTertiary
                                font.family: Theme.font.family
                                font.pixelSize: Theme.font.smallSize
                            }
                        }
                    }

                    Row {
                        id: outControls
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: Theme.space.sm
                        spacing: Theme.space.sm

                        SegmentedControl {
                            anchors.verticalCenter: screenPicker.verticalCenter
                            width: 130
                            height: 28
                            options: [
                                { value: "mirror", label: qsTr("Mirror") },
                                { value: "stage",  label: qsTr("Stage")  }
                            ]
                            current: modelData.contentMode
                            onChanged: function(v) { OutputService.setContentMode(outRow._id, v) }
                        }

                        Combobox {
                            id: screenPicker
                            width: 200
                            searchable: false
                            options: root._screenOptions
                            value: root._screenLabel(modelData.screenIndex)
                            onValueSelected: function(v) {
                                const n = parseInt(v, 10)
                                OutputService.setScreenIndexFor(outRow._id, isNaN(n) ? -1 : n)
                            }
                        }

                        ToggleSwitch {
                            anchors.verticalCenter: screenPicker.verticalCenter
                            value: modelData.enabled
                            onToggled: OutputService.setOutputEnabled(outRow._id, !modelData.enabled)
                        }

                        Rectangle {
                            anchors.verticalCenter: screenPicker.verticalCenter
                            visible: outRow._removable
                            width: 28; height: 28
                            radius: 0
                            // live / liveSubtle is the app-wide destructive
                            // pair (see MenuRow) -- there is no separate
                            // danger token.
                            color: removeMa.containsMouse ? Theme.color.liveSubtle : "transparent"
                            Behavior on color { ColorAnimation { duration: Theme.motion.instant } }

                            AppIcon {
                                anchors.centerIn: parent
                                name: "trash"
                                color: removeMa.containsMouse ? Theme.color.live
                                                              : Theme.color.textTertiary
                                size: Theme.icon.sm
                            }
                            MouseArea {
                                id: removeMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: OutputService.unregisterOutput(outRow._id)
                            }
                        }
                    }

                    Row {
                        id: outWarning
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: Theme.space.sm
                        spacing: Theme.space.sm
                        visible: outRow._warning.length > 0

                        AppIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            name: "info"
                            color: Theme.color.warning
                            size: Theme.icon.sm
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - Theme.icon.sm - Theme.space.sm
                            text: outRow._warning
                            color: Theme.color.textTertiary
                            elide: Text.ElideRight
                            font.family: Theme.font.family
                            font.pixelSize: Theme.font.smallSize
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: 1
                        color: Theme.color.borderSubtle
                    }
                }
            }

            // ── Add output ───────────────────────────────────────────────
            // Registers immediately with a generated name and no display,
            // rather than asking for a name first: AppState holds a single
            // activeModal, so a naming dialog opened from here would replace
            // the settings page the operator is standing on. The new row
            // arrives with its name editable in place and no screen assigned,
            // so nothing appears anywhere until they choose one.
            Item {
                Layout.fillWidth: true
                Layout.topMargin: Theme.space.md
                Layout.preferredHeight: 36

                Row {
                    id: addRow
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.space.sm

                    AppIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: "plus"
                        color: Theme.color.brand
                        size: Theme.icon.sm
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: qsTr("Add output")
                        color: Theme.color.brand
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.smallSize
                        font.weight: Theme.font.weightMedium
                    }
                }

                MouseArea {
                    anchors.left: addRow.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: addRow.width
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        OutputService.registerOutput(
                            "projection",
                            qsTr("Output %1").arg(root._extraOutputs.length + 2))
                    }
                }
            }

            // ── STAGE DISPLAY ────────────────────────────────────────────
            // What every output set to Stage shows. One set for all of
            // them, stored in SettingsService.stageDisplay.
            SettingsSectionHeader { title: qsTr("Stage Display") }

            // What it looks like with the current settings and whatever is
            // live. Laid out at a real screen size and scaled down.
            Rectangle {
                Layout.preferredWidth: 384
                Layout.preferredHeight: 216
                Layout.bottomMargin: Theme.space.md
                color: "#08090c"
                border.color: Theme.color.borderStrong
                border.width: 1
                clip: true
                StageScene {
                    width: 1280
                    height: 720
                    transformOrigin: Item.TopLeft
                    scale: (parent.width - 2) / 1280
                    x: 1
                    y: 1
                }
            }

            Repeater {
                model: [
                    { key: "showNext", title: qsTr("Show what is next"),
                      description: qsTr("The next slide's first lines, or the next item in the schedule") },
                    { key: "showNotes", title: qsTr("Show speaker notes"),
                      description: qsTr("A presentation slide's notes, below the live words") },
                    { key: "showClock", title: qsTr("Show the clock"),
                      description: qsTr("The time of day, top right") },
                    { key: "showTimer", title: qsTr("Show the timer"),
                      description: qsTr("The service timer or countdown, started from Stage in the top bar") },
                    { key: "showAudience", title: qsTr("Show what the audience sees"),
                      description: qsTr("A countdown or message on the audience screen, as a tag at the top") }
                ]
                delegate: ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    SettingRow {
                        title: modelData.title
                        description: modelData.description
                        ToggleSwitch {
                            value: SettingsService.stageDisplay[modelData.key] !== false
                            onToggled: SettingsService.setStageDisplayValue(
                                           modelData.key, !(SettingsService.stageDisplay[modelData.key] !== false))
                        }
                    }
                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }
                }
            }

            SettingRow {
                title: qsTr("Text size")
                description: qsTr("The live words still shrink to fit a long slide")
                SegmentedControl {
                    width: 280
                    height: 28
                    options: [
                        { value: 85,  label: qsTr("Smaller") },
                        { value: 100, label: qsTr("Default") },
                        { value: 120, label: qsTr("Larger") },
                        { value: 140, label: qsTr("Largest") }
                    ]
                    current: SettingsService.stageDisplay.textScale
                    onChanged: function(v) { SettingsService.setStageDisplayValue("textScale", v) }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            SettingRow {
                title: qsTr("Clock")
                description: qsTr("Automatic follows this computer's time format")
                SegmentedControl {
                    width: 280
                    height: 28
                    options: [
                        { value: "auto", label: qsTr("Automatic") },
                        { value: "12h",  label: qsTr("12-hour") },
                        { value: "24h",  label: qsTr("24-hour") }
                    ]
                    current: SettingsService.stageDisplay.clockFormat
                    onChanged: function(v) { SettingsService.setStageDisplayValue("clockFormat", v) }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            SettingRow {
                title: qsTr("Countdown warning")
                description: qsTr("The timer turns amber this long before zero")
                SegmentedControl {
                    width: 280
                    height: 28
                    options: [
                        { value: 0, label: qsTr("Off") },
                        { value: 1, label: qsTr("1 min") },
                        { value: 2, label: qsTr("2 min") },
                        { value: 5, label: qsTr("5 min") }
                    ]
                    current: SettingsService.stageDisplay.warnMinutes
                    onChanged: function(v) { SettingsService.setStageDisplayValue("warnMinutes", v) }
                }
            }

            // ── DEFAULTS ─────────────────────────────────────────────────
            SettingsSectionHeader { title: qsTr("Defaults") }

            // Only sets the logo's state at launch (Main.qml). After that the
            // Logo button and Ctrl+L own it, so the copy says exactly that.
            SettingRow {
                title: qsTr("Show logo when Crater opens")
                description: qsTr("Start with the logo on. The Logo button turns it on and off after that.")
                ToggleSwitch {
                    value: SettingsService.showLogoByDefault
                    onToggled: SettingsService.showLogoByDefault = !SettingsService.showLogoByDefault }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

            SettingRow {
                title: qsTr("Clear output when idle")
                description: qsTr("Blank text after a period of inactivity")
                Row {
                    spacing: Theme.space.md

                    Badge {
                        anchors.verticalCenter: parent.verticalCenter
                        text: qsTr("Soon")
                        background: Theme.color.overlay
                        foreground: Theme.color.textTertiary
                    }
                    ToggleSwitch {
                        anchors.verticalCenter: parent.verticalCenter
                        value: root.clearOnIdle
                        opacity: 0.45
                        enabled: false
                        onToggled: { }
                    }
                }
            }

            // ── FONTS ────────────────────────────────────────────────────
            // Manage operator-imported fonts (ARCHITECTURE.md §10.5).
            // Lives in the Projection section because fonts are part of
            // what the projection output renders — moving the management
            // here keeps every output-appearance lever in one tab.
            //
            // Lists everything registered through FontService.importFontFile
            // (the button below OR a previously imported theme bundle).
            // Removing a font unregisters it from QFontDatabase and deletes
            // the on-disk file; themes that referenced it fall back to a
            // system substitute on their next render. System / QRC fonts
            // (Funnel Sans, Lucide, Arial, Calibri, …) aren't listed —
            // they're outside this service's scope by design.
            SettingsSectionHeader { title: qsTr("Fonts") }

            SettingRow {
                title: qsTr("Manage fonts available to themes")
                description: qsTr("Imported fonts are available in every theme's font picker "
                                  + "and can be bundled into exported themes.")

                GhostButton {
                    id: importFontButton
                    text: qsTr("Import font…")
                    iconName: "type"
                    onClicked: {
                        const path = FileDialogService.chooseOpenFile(
                            qsTr("Import Font"),
                            [qsTr("Font Files (*.ttf *.otf)"),
                             qsTr("All Files (*.*)")])
                        if (!path || path.length === 0) return

                        const font = FontService.importFontFile(path)
                        if (font.id === 0) {
                            root._fontError = FontService.lastError()
                                           || qsTr("Font import failed")
                            fontErrorClearTimer.restart()
                        }
                    }
                }
            }

            // Transient error banner for font import failures.
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: visible ? 36 : 0
                Layout.topMargin: visible ? Theme.space.sm : 0
                visible: root._fontError.length > 0
                radius: Theme.radius.md
                color: Theme.color.liveSubtle
                border.color: Theme.color.live
                border.width: 1

                Text {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: Theme.space.md
                    anchors.rightMargin: Theme.space.md
                    text: root._fontError
                    color: Theme.color.textPrimary
                    font.family: Theme.font.family
                    font.pixelSize: Theme.font.smallSize
                    elide: Text.ElideRight
                }
            }

            // Empty state when no operator-imported fonts exist yet.
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 120
                Layout.topMargin: Theme.space.md
                visible: (FontService.allFonts || []).length === 0

                Column {
                    anchors.centerIn: parent
                    spacing: Theme.space.sm

                    AppIcon {
                        anchors.horizontalCenter: parent.horizontalCenter
                        name: "type"
                        color: Theme.color.textTertiary
                        size: Theme.icon.lg
                    }
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: qsTr("No imported fonts yet")
                        color: Theme.color.textSecondary
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.bodySize
                    }
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: qsTr("Import a .ttf or .otf to make it available to themes")
                        color: Theme.color.textTertiary
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.smallSize
                    }
                }
            }

            // Imported-font rows. Family name rendered in its OWN font so a
            // failed registration shows in the fallback face — an honest
            // visual signal without a separate validity column.
            Repeater {
                model: FontService.allFonts || []
                delegate: Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 56

                    Rectangle {
                        anchors.fill: parent
                        anchors.bottomMargin: 1
                        color: rowMa.containsMouse ? Theme.color.overlay : "transparent"

                        Column {
                            anchors.left: parent.left
                            anchors.right: removeFontButton.left
                            anchors.rightMargin: Theme.space.md
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            ElidedText {
                                text: modelData.family
                                color: Theme.color.textPrimary
                                font.family: modelData.family
                                font.pixelSize: Theme.font.bodySize + 2
                                font.weight: Theme.font.weightMedium
                                width: parent.width
                            }
                            ElidedText {
                                // 8-char hash prefix uniquely identifies a
                                // row at our scale (hundreds of fonts at
                                // most) without hogging the line with a
                                // 64-char hex string.
                                text: qsTr("hash %1… · added %2")
                                    .arg(modelData.hash.substring(0, 8))
                                    .arg(Qt.formatDateTime(
                                        new Date(modelData.addedAt),
                                        "yyyy-MM-dd"))
                                color: Theme.color.textTertiary
                                font.family: Theme.font.monoFamily
                                font.pixelSize: Theme.font.smallSize - 1
                                width: parent.width
                            }
                        }

                        IconButton {
                            id: removeFontButton
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            iconName: "trash"
                            iconSize: Theme.icon.sm
                            onClicked: FontService.removeFont(modelData.id)
                        }

                        MouseArea {
                            id: rowMa
                            anchors.fill: parent
                            hoverEnabled: true
                            // Hover-only for the overlay tint; the trash
                            // button above captures clicks.
                        }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: 1
                            color: Theme.color.borderSubtle
                        }
                    }
                }
            }

            Item { Layout.fillWidth: true; Layout.preferredHeight: Theme.space.xl }
        }
    }
}
