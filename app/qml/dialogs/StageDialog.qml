// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Layouts
import Crater

// The stage display's controls: its timer (StageTimer) and a message for the
// person on stage (StageMessage), beside a live preview of what the stage
// display shows. Opened from the top bar's Stage button.
//
// Everything here goes to the stage display only. The audience screen's
// timers and messages are the Messages dialog's.
//
// Unlike the Messages dialog, a quick message is sent the moment its chip is
// pressed: "Wrap up" is needed now, not after a second click.
ModalShell {
    id: root

    dialogWidth: 820
    dialogHeight: 620
    title: qsTr("Stage display")

    // "countdown" | "until" | "elapsed": which kind of timer Start begins.
    // Opens on the running timer, as it was set; set once, not bound, so
    // stopping the timer leaves the panel where it is.
    property string timerKind: "countdown"

    readonly property int _seconds: minField.value * 60 + secField.value
    readonly property bool _canStart: timerKind !== "countdown" || _seconds > 0

    function _start() {
        if (!_canStart) return
        if (timerKind === "elapsed")        StageTimer.startElapsed()
        else if (timerKind === "until")     StageTimer.startCountdownUntil(hourField.value, minuteField.value)
        else                                StageTimer.startCountdownSeconds(_seconds)
    }

    function _send() {
        StageMessage.send(msgField.text)
    }

    readonly property bool _stageOn: {
        const list = OutputService.outputs
        for (let i = 0; i < list.length; i++)
            if (list[i].enabled && list[i].contentMode === "stage") return true
        return false
    }

    Component.onCompleted: {
        if (StageTimer.setAs !== "") timerKind = StageTimer.setAs
        if (StageMessage.shown) msgField.text = StageMessage.text
        // The fields show the running timer, not their defaults.
        if (StageTimer.setAs === "countdown") {
            const s = Math.round(StageTimer.durationMs / 1000)
            minField._set(Math.floor(s / 60))
            secField._set(s % 60)
        }
        if (StageTimer.setAs === "until") {
            hourField._set(StageTimer.untilHour)
            minuteField._set(StageTimer.untilMinute)
        } else {
            // Otherwise the next whole hour, the likeliest time to count to.
            hourField._set((new Date().getHours() + 1) % 24)
            minuteField._set(0)
        }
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

    component SectionTitle: Text {
        color: Theme.color.textPrimary
        font.family: Theme.font.family
        font.pixelSize: Theme.font.bodySize
        font.weight: Theme.font.weightSemiBold
    }

    // A pressable chip, like the Messages dialog's quick messages.
    component Chip: Rectangle {
        id: chip
        property string text: ""
        property bool lit: false
        signal clicked()
        radius: 0
        color: chipMa.containsMouse ? Theme.color.overlay
             : lit ? Theme.color.brandSubtle : Theme.color.raised
        border.color: lit ? Theme.color.brand : Theme.color.borderSubtle
        border.width: 1
        implicitWidth: chipText.implicitWidth + Theme.space.md * 2
        implicitHeight: 28
        Text {
            id: chipText
            anchors.centerIn: parent
            text: chip.text
            color: Theme.color.textPrimary
            font.family: Theme.font.family
            font.pixelSize: Theme.font.smallSize
        }
        MouseArea {
            id: chipMa
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: chip.clicked()
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.space.lg
        spacing: Theme.space.lg

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: Theme.space.xl

            // ── Left: timer, then message ───────────────────────────────
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumWidth: 300
                spacing: Theme.space.md

                SectionTitle { text: qsTr("Timer") }

                SegmentedControl {
                    Layout.fillWidth: true
                    options: [
                        { value: "countdown", label: qsTr("Countdown") },
                        { value: "until",     label: qsTr("Until a time") },
                        { value: "elapsed",   label: qsTr("Count up") }
                    ]
                    current: root.timerKind
                    onChanged: function(v) { root.timerKind = v }
                }

                RowLayout {
                    visible: root.timerKind === "countdown"
                    spacing: Theme.space.sm
                    ColumnLayout {
                        spacing: 2
                        FieldLabel { text: qsTr("Minutes") }
                        DigitField { id: minField; initial: 30; maxValue: 999; onAccepted: root._start() }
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
                        DigitField { id: secField; initial: 0; maxValue: 59; onAccepted: root._start() }
                    }
                    Item { Layout.fillWidth: true }
                }

                // Common lengths: one press fills the fields and starts.
                Flow {
                    visible: root.timerKind === "countdown"
                    Layout.fillWidth: true
                    spacing: Theme.space.sm
                    Repeater {
                        model: [5, 10, 15, 20, 30, 45, 60]
                        delegate: Chip {
                            required property int modelData
                            text: qsTr("%1 min").arg(modelData)
                            onClicked: {
                                minField._set(modelData)
                                secField._set(0)
                                StageTimer.startCountdownSeconds(modelData * 60)
                            }
                        }
                    }
                }

                ColumnLayout {
                    visible: root.timerKind === "until"
                    spacing: Theme.space.xs
                    RowLayout {
                        spacing: Theme.space.sm
                        ColumnLayout {
                            spacing: 2
                            FieldLabel { text: qsTr("Hour") }
                            DigitField { id: hourField; initial: 12; maxValue: 23; onAccepted: root._start() }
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
                            DigitField { id: minuteField; initial: 0; maxValue: 59; onAccepted: root._start() }
                        }
                    }
                    Hint { text: qsTr("24-hour time, for when a slot must end. If it has passed today, it counts to tomorrow.") }
                }

                Hint {
                    visible: root.timerKind === "elapsed"
                    text: qsTr("Counts up from 0:00, for how long the service or a sermon has run.")
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.space.sm

                    PrimaryButton {
                        variant: "brand"
                        iconName: "play"
                        text: StageTimer.active ? qsTr("Start new") : qsTr("Start")
                        enabled: root._canStart
                        onClicked: root._start()
                    }
                    GhostButton {
                        visible: StageTimer.active
                        iconName: StageTimer.running ? "pause" : "play"
                        text: StageTimer.running ? qsTr("Pause") : qsTr("Resume")
                        onClicked: StageTimer.running ? StageTimer.pause() : StageTimer.resume()
                    }
                    GhostButton {
                        visible: StageTimer.active
                        iconName: "rotate-ccw"
                        text: qsTr("Restart")
                        enabled: StageTimer.canRestart
                        onClicked: StageTimer.restart()
                    }
                    GhostButton {
                        visible: StageTimer.active
                        iconName: "square"
                        text: qsTr("Stop")
                        onClicked: StageTimer.stop()
                    }
                    Item { Layout.fillWidth: true }
                }

                Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: Theme.color.borderSubtle }

                SectionTitle { text: qsTr("Message to the stage") }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.space.sm
                    LineField {
                        id: msgField
                        Layout.fillWidth: true
                        placeholder: qsTr("Type a message")
                        onAccepted: root._send()
                    }
                    PrimaryButton {
                        variant: "brand"
                        iconName: "message-square"
                        text: qsTr("Send")
                        enabled: msgField.text.trim().length > 0
                        onClicked: root._send()
                    }
                }

                Flow {
                    Layout.fillWidth: true
                    spacing: Theme.space.sm
                    Repeater {
                        model: StageMessage.presets
                        delegate: Chip {
                            required property string modelData
                            text: modelData
                            lit: StageMessage.text === modelData
                            onClicked: {
                                msgField.text = modelData
                                StageMessage.send(modelData)
                            }
                        }
                    }
                }

                Item { Layout.fillHeight: true }
            }

            // ── Right: what the stage display shows ─────────────────────
            ColumnLayout {
                Layout.preferredWidth: 340
                Layout.maximumWidth: 340
                Layout.fillHeight: true
                spacing: Theme.space.sm

                FieldLabel { text: qsTr("Stage display") }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: width * 9 / 16
                    color: "#08090c"
                    border.color: Theme.color.borderStrong
                    border.width: 1
                    clip: true

                    // Laid out at a real screen size and scaled down, so the
                    // preview has the stage display's proportions rather
                    // than a layout squeezed into 340 px.
                    StageScene {
                        width: 1280
                        height: 720
                        transformOrigin: Item.TopLeft
                        scale: (parent.width - 2) / 1280
                        x: 1
                        y: 1
                    }
                }

                Hint {
                    visible: !root._stageOn
                    text: qsTr("No output is showing the stage display. Set one to Stage in Settings > Projection > Multiple outputs.")
                }

                GhostButton {
                    iconName: "settings"
                    text: qsTr("Stage display settings")
                    onClicked: {
                        AppState.settingsSection = "projection"
                        AppState.openModal("settings", {})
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
                text: qsTr("Clear message")
                iconName: "x"
                enabled: StageMessage.shown
                onClicked: StageMessage.clear()
            }
            Item { Layout.fillWidth: true }
            GhostButton {
                text: qsTr("Close")
                onClicked: AppState.closeModal()
            }
        }
    }
}
