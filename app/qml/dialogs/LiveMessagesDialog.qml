// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Layouts
import Crater

// Timers and messages for the audience screen (LiveMessages, drawn by
// LiveOverlayLayer). Opened from the top bar's Messages button or
// Ctrl+Shift+M.
//
// What to show is only sent when the operator presses Show, so switching tabs
// or typing never disturbs what is already up. The look (a Timers & messages
// theme) and the clock format change the overlay straight away: they are
// adjustments to what is on screen, and seeing them land is the point.
//
// The preview is a real LiveOverlayLayer fed from this dialog's fields, so it
// matches what Show will put up.
ModalShell {
    id: root

    dialogWidth: 780
    dialogHeight: 640
    title: qsTr("Timers and messages")

    // The tab being edited, independent of what is on screen. Set once on
    // open (below), not bound, so hiding the overlay does not switch tabs.
    property string pendingMode: "countdown"
    property string cdSubMode: "duration"    // "duration" | "until"
    property string cdEndMode: "hold"        // "hold" | "hide" | "message"

    readonly property var _modeOrder: ["countdown", "countup", "clock", "message"]

    // The preview's own clock, for the two tabs whose preview moves (a
    // countdown to a time of day and the clock). Gone with the dialog.
    property real now: Date.now()
    Timer {
        interval: 250
        repeat: true
        running: root.pendingMode === "clock"
                 || (root.pendingMode === "countdown" && root.cdSubMode === "until")
        onTriggered: root.now = Date.now()
    }

    readonly property int _durationSeconds: cdMinField.value * 60 + cdSecField.value

    readonly property string _previewText: {
        switch (pendingMode) {
        case "countdown":
            if (cdSubMode === "duration")
                return LiveMessages.formatDuration(_durationSeconds)
            return LiveMessages.formatDuration(Math.ceil(
                (LiveMessages.untilTarget(cdHourField.value, cdMinuteField.value, now) - now) / 1000))
        case "countup": return LiveMessages.formatDuration(0)
        case "clock":   return LiveMessages.clockText(now, LiveMessages.clock24h, LiveMessages.clockShowSeconds)
        case "message": return msgField.text.trim()
        }
        return ""
    }

    readonly property bool _canShow:
        pendingMode === "message"   ? msgField.text.trim().length > 0
      : pendingMode === "countdown" ? (cdSubMode === "until" || _durationSeconds > 0)
                                    : true

    function _show() {
        if (!_canShow) return
        switch (pendingMode) {
        case "countdown": {
            const endMessage = cdEndMode === "message" ? endMsgField.text : ""
            if (cdSubMode === "duration")
                LiveMessages.startCountdown(_durationSeconds, captionField.text, endMessage,
                                            cdEndMode)
            else
                LiveMessages.startCountdownUntil(cdHourField.value, cdMinuteField.value,
                                                 captionField.text, endMessage, cdEndMode)
            break
        }
        case "countup": LiveMessages.startCountup(cuCaptionField.text); break
        case "clock":   LiveMessages.showClock(); break
        case "message": LiveMessages.showMessage(msgField.text.trim()); break
        }
    }

    // ── Look: the Timers & messages theme ───────────────────────────────
    // The one the main screen wears (its pin, else the overlay default),
    // which is what the preview and the projector show. Picking one sets
    // the default and retires a main-screen pin, exactly as the Themes
    // tab's "Primary" does. Another output can pin its own from the tab.
    property int _themeRev: 0
    Connections {
        target: ThemeService
        function onDefaultsChanged()  { root._themeRev++ }
        function onAllThemesChanged() { root._themeRev++ }
    }
    Connections {
        target: OutputService
        function onOutputsChanged() { root._themeRev++ }
    }
    readonly property var _overlayThemes: {
        _themeRev  // dep
        return ThemeService.allThemes.filter(t => t.kind === "overlay")
    }
    readonly property var _currentTheme: {
        _themeRev  // dep
        return AppState.resolveItemTheme({ kind: "overlay" }, "primary")
    }
    // Combobox shows its value as text, so options carry a name each, made
    // unique (two themes may share a name) and mapped back to the id.
    readonly property var _themeOptions: {
        const seen = {}
        const out = []
        for (let i = 0; i < _overlayThemes.length; i++) {
            const t = _overlayThemes[i]
            let name = t.name
            seen[name] = (seen[name] || 0) + 1
            if (seen[name] > 1) name = t.name + " (" + seen[name] + ")"
            out.push({ label: name, value: name, id: t.id })
        }
        return out
    }
    readonly property string _currentThemeLabel: {
        for (let i = 0; i < _themeOptions.length; i++)
            if (_themeOptions[i].id === _currentTheme.id) return _themeOptions[i].label
        return ""
    }
    function _pickTheme(label) {
        for (let i = 0; i < _themeOptions.length; i++) {
            if (_themeOptions[i].label !== label) continue
            OutputService.setThemeIdFor("primary", "overlay", 0)
            ThemeService.setDefaultFor("overlay", _themeOptions[i].id)
            return
        }
    }
    function _editTheme(id) {
        AppState.closeModal()
        AppState.openThemeEditor(id, "overlay", true)
    }

    function _modeLabel(m) {
        switch (m) {
        case "countdown": return qsTr("Countdown")
        case "countup":   return qsTr("Count up")
        case "clock":     return qsTr("Clock")
        case "message":   return qsTr("Message")
        }
        return ""
    }

    // Put the caret in the first field of the tab, so the operator can type
    // straight away and Enter shows it. Deferred a tick so it lands after
    // the Loader has finished building the dialog (see NamingDialog).
    function _focusFirstField() {
        Qt.callLater(function() {
            if (root.pendingMode === "message")
                msgField.focusInput()
            else if (root.pendingMode === "countdown")
                (root.cdSubMode === "duration" ? cdMinField : cdHourField).focusInput()
        })
    }
    onPendingModeChanged: _focusFirstField()
    onCdSubModeChanged: _focusFirstField()

    Component.onCompleted: {
        // Reopening with something up starts from it.
        if (LiveMessages.active) pendingMode = LiveMessages.mode
        if (LiveMessages.active && LiveMessages.mode === "message")
            msgField.text = LiveMessages.message
        if (LiveMessages.active && LiveMessages.mode === "countup")
            cuCaptionField.text = LiveMessages.caption
        if (LiveMessages.active && LiveMessages.mode === "countdown") {
            captionField.text = LiveMessages.caption
            if (LiveMessages.countdownEndMode === "message") {
                root.cdEndMode = "message"
                endMsgField.text = LiveMessages.countdownEndMessage
            } else if (LiveMessages.countdownEndMode === "hide") {
                root.cdEndMode = "hide"
            }
        }
        _focusFirstField()
    }

    component FieldLabel: Text {
        color: Theme.color.textSecondary
        font.family: Theme.font.family
        font.pixelSize: Theme.font.smallSize
        font.weight: Theme.font.weightMedium
    }

    component Hint: Text {
        Layout.fillWidth: true
        color: Theme.color.textTertiary
        font.family: Theme.font.family
        font.pixelSize: Theme.font.smallSize
        wrapMode: Text.Wrap
    }

    // ── Content ─────────────────────────────────────────────────────────
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.space.lg
        spacing: Theme.space.lg

        SegmentedControl {
            Layout.fillWidth: true
            options: [
                { value: "countdown", label: root._modeLabel("countdown") },
                { value: "countup",   label: root._modeLabel("countup") },
                { value: "clock",     label: root._modeLabel("clock") },
                { value: "message",   label: root._modeLabel("message") }
            ]
            current: root.pendingMode
            onChanged: function(v) { root.pendingMode = v }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Theme.space.xl

            // ── Left: what to show, then where ──────────────────────────
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumWidth: 260
                spacing: Theme.space.md

                StackLayout {
                    Layout.fillWidth: true
                    currentIndex: Math.max(0, root._modeOrder.indexOf(root.pendingMode))

                    // ── Countdown ──
                    ColumnLayout {
                        spacing: Theme.space.md

                        SegmentedControl {
                            Layout.fillWidth: true
                            options: [
                                { value: "duration", label: qsTr("Duration") },
                                { value: "until",    label: qsTr("Until a time") }
                            ]
                            current: root.cdSubMode
                            onChanged: function(v) { root.cdSubMode = v }
                        }

                        RowLayout {
                            visible: root.cdSubMode === "duration"
                            spacing: Theme.space.sm
                            ColumnLayout {
                                spacing: 2
                                FieldLabel { text: qsTr("Minutes") }
                                DigitField {
                                    id: cdMinField
                                    initial: 5
                                    maxValue: 999
                                    onAccepted: root._show()
                                }
                            }
                            FieldLabel {
                                text: ":"
                                font.pixelSize: Theme.font.titleSize + 4
                                Layout.alignment: Qt.AlignBottom
                                Layout.bottomMargin: 8
                            }
                            ColumnLayout {
                                spacing: 2
                                FieldLabel { text: qsTr("Seconds") }
                                DigitField {
                                    id: cdSecField
                                    initial: 0
                                    maxValue: 59
                                    onAccepted: root._show()
                                }
                            }
                        }

                        ColumnLayout {
                            visible: root.cdSubMode === "until"
                            spacing: Theme.space.xs
                            RowLayout {
                                spacing: Theme.space.sm
                                ColumnLayout {
                                    spacing: 2
                                    FieldLabel { text: qsTr("Hour") }
                                    DigitField {
                                        id: cdHourField
                                        initial: 10
                                        maxValue: 23
                                        onAccepted: root._show()
                                    }
                                }
                                FieldLabel {
                                    text: ":"
                                    font.pixelSize: Theme.font.titleSize + 4
                                    Layout.alignment: Qt.AlignBottom
                                    Layout.bottomMargin: 8
                                }
                                ColumnLayout {
                                    spacing: 2
                                    FieldLabel { text: qsTr("Minute") }
                                    DigitField {
                                        id: cdMinuteField
                                        initial: 30
                                        maxValue: 59
                                        onAccepted: root._show()
                                    }
                                }
                            }
                            Hint {
                                text: qsTr("24-hour time. If it has already passed today, it counts to tomorrow.")
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            FieldLabel { text: qsTr("Caption (optional)") }
                            LineField {
                                id: captionField
                                Layout.fillWidth: true
                                placeholder: qsTr("For example, Service begins in")
                                onAccepted: root._show()
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.space.sm
                            FieldLabel { text: qsTr("When the countdown reaches 00:00") }
                            SegmentedControl {
                                Layout.fillWidth: true
                                options: [
                                    { value: "hold",    label: qsTr("Keep showing 00:00") },
                                    { value: "hide",    label: qsTr("Take it off screen") },
                                    { value: "message", label: qsTr("Show a message") }
                                ]
                                current: root.cdEndMode
                                onChanged: function(v) {
                                    root.cdEndMode = v
                                    if (v === "message") endMsgField.focusInput()
                                }
                            }
                            // Spells out what the audience will see, so the
                            // choice is never a guess.
                            Hint {
                                text: root.cdEndMode === "hide"
                                      ? qsTr("The countdown leaves the audience screen by itself at 00:00.")
                                      : root.cdEndMode === "message"
                                        ? (endMsgField.text.trim().length > 0
                                           ? qsTr("At 00:00 the countdown is replaced by this message, which stays until you press Hide.")
                                           : qsTr("Type the message to show at 00:00. Left empty, 00:00 stays on screen."))
                                        : qsTr("The countdown stays on the audience screen showing 00:00 until you press Hide.")
                            }
                            LineField {
                                id: endMsgField
                                visible: root.cdEndMode === "message"
                                Layout.fillWidth: true
                                placeholder: qsTr("For example, Welcome")
                                onAccepted: root._show()
                            }
                        }
                    }

                    // ── Count up ──
                    ColumnLayout {
                        spacing: Theme.space.md
                        Hint {
                            text: qsTr("Starts at 00:00 when you show it. Pause, resume or reset it here while it is on screen.")
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            FieldLabel { text: qsTr("Caption (optional)") }
                            LineField {
                                id: cuCaptionField
                                Layout.fillWidth: true
                                placeholder: qsTr("For example, Sermon")
                                onAccepted: root._show()
                            }
                        }
                        RowLayout {
                            spacing: Theme.space.sm
                            GhostButton {
                                text: LiveMessages.countupRunning ? qsTr("Pause") : qsTr("Resume")
                                iconName: LiveMessages.countupRunning ? "pause" : "play"
                                enabled: LiveMessages.active && LiveMessages.mode === "countup"
                                onClicked: {
                                    if (LiveMessages.countupRunning) LiveMessages.pauseCountup()
                                    else                             LiveMessages.resumeCountup()
                                }
                            }
                            GhostButton {
                                text: qsTr("Reset")
                                iconName: "rotate-ccw"
                                enabled: LiveMessages.active && LiveMessages.mode === "countup"
                                onClicked: LiveMessages.resetCountup()
                            }
                        }
                    }

                    // ── Clock ──
                    ColumnLayout {
                        spacing: Theme.space.md
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.space.md
                            FieldLabel { text: qsTr("24-hour time"); Layout.fillWidth: true }
                            ToggleSwitch {
                                value: LiveMessages.clock24h
                                onToggled: LiveMessages.setStyle("clock24h", !LiveMessages.clock24h)
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.space.md
                            FieldLabel { text: qsTr("Show seconds"); Layout.fillWidth: true }
                            ToggleSwitch {
                                value: LiveMessages.clockShowSeconds
                                onToggled: LiveMessages.setStyle("clockShowSeconds", !LiveMessages.clockShowSeconds)
                            }
                        }
                    }

                    // ── Message ──
                    ColumnLayout {
                        spacing: Theme.space.md
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            FieldLabel { text: qsTr("Message") }
                            LineField {
                                id: msgField
                                Layout.fillWidth: true
                                placeholder: qsTr("Type a message")
                                onAccepted: root._show()
                            }
                        }
                        FieldLabel { text: qsTr("Quick messages") }
                        Flow {
                            Layout.fillWidth: true
                            spacing: Theme.space.sm
                            Repeater {
                                model: LiveMessages.presets
                                delegate: Rectangle {
                                    id: chip
                                    required property var modelData
                                    radius: 0
                                    color: chipMa.containsMouse ? Theme.color.overlay : Theme.color.raised
                                    border.color: Theme.color.borderSubtle
                                    border.width: 1
                                    width: Math.min(chipText.implicitWidth + Theme.space.md * 2, parent.width)
                                    height: 28
                                    Text {
                                        id: chipText
                                        anchors.fill: parent
                                        anchors.leftMargin: Theme.space.md
                                        anchors.rightMargin: Theme.space.md
                                        verticalAlignment: Text.AlignVCenter
                                        text: chip.modelData
                                        color: Theme.color.textPrimary
                                        font.family: Theme.font.family
                                        font.pixelSize: Theme.font.smallSize
                                        elide: Text.ElideRight
                                    }
                                    MouseArea {
                                        id: chipMa
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            msgField.text = chip.modelData
                                            msgField.focusInput()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Item { Layout.fillHeight: true }

                Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    FieldLabel { text: qsTr("Look") }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.space.sm
                        Combobox {
                            id: themeCombo
                            Layout.fillWidth: true
                            searchable: root._themeOptions.length > 8
                            options: root._themeOptions
                            value: root._currentThemeLabel
                            onValueSelected: function(v) { root._pickTheme(v) }
                        }
                        GhostButton {
                            text: qsTr("Edit")
                            iconName: "edit"
                            enabled: root._currentTheme.id > 0
                            onClicked: root._editTheme(root._currentTheme.id)
                        }
                        GhostButton {
                            text: qsTr("New")
                            iconName: "plus"
                            onClicked: root._editTheme(-1)
                        }
                    }
                    Hint {
                        text: root._currentTheme.isBuiltin
                              ? qsTr("Edit makes your own copy of a built-in look: fonts, colours, where it sits and what is behind it, for the countdown, count up, clock and message each.")
                              : qsTr("Fonts, colours, where it sits and what is behind it, for the countdown, count up, clock and message each. Another screen can wear its own from the Themes tab.")
                    }
                }
            }

            // ── Right: preview ──────────────────────────────────────────
            ColumnLayout {
                Layout.preferredWidth: 280
                Layout.maximumWidth: 280
                Layout.fillHeight: true
                spacing: Theme.space.sm

                FieldLabel { text: qsTr("Preview") }

                // A stand-in for the live slide, so a dimmed, a corner and a
                // text-only look read differently.
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: width * 9 / 16
                    color: "transparent"
                    border.color: Theme.color.borderStrong
                    border.width: 1
                    clip: true

                    OverlayBackdrop {
                        anchors.fill: parent
                        anchors.margins: 1
                    }
                    LiveOverlayLayer {
                        id: previewLayer
                        anchors.fill: parent
                        anchors.margins: 1
                        shown:      true
                        text:       root._previewText
                        caption:    root.pendingMode === "countdown" ? captionField.text
                                  : root.pendingMode === "countup"   ? cuCaptionField.text : ""
                        isMessage:  root.pendingMode === "message"
                        mode:       root.pendingMode
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.space.sm
                    Rectangle {
                        Layout.preferredWidth: 8
                        Layout.preferredHeight: 8
                        Layout.alignment: Qt.AlignVCenter
                        radius: 4
                        color: LiveMessages.active ? Theme.color.live : Theme.color.textDisabled
                    }
                    Text {
                        id: statusText
                        Layout.fillWidth: true
                        text: LiveMessages.active
                              ? qsTr("On screen: %1").arg(root._modeLabel(LiveMessages.mode))
                              : qsTr("Nothing on screen")
                        color: LiveMessages.active ? Theme.color.textPrimary : Theme.color.textTertiary
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.smallSize
                        elide: Text.ElideRight
                    }
                }

                Item { Layout.fillHeight: true }
            }
        }

        // ── Footer ──────────────────────────────────────────────────────
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.space.sm

            GhostButton {
                text: qsTr("Hide")
                iconName: "eye-off"
                enabled: LiveMessages.active
                onClicked: LiveMessages.hide()
            }

            Item { Layout.fillWidth: true }

            GhostButton {
                text: qsTr("Close")
                onClicked: AppState.closeModal()
            }
            PrimaryButton {
                id: showButton
                variant: "live"
                iconName: "cast"
                text: qsTr("Show on screen")
                enabled: root._canShow
                onClicked: root._show()
            }
        }
    }
}
