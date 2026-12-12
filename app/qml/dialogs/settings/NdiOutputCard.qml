// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Layouts

// One NDI output in Settings > NDI: its on/off switch, the source name
// receivers list, the stills-only mode and its tally. Bound to the output's
// NdiSender (NdiService.sender(id)); the built-in "ndi" output can't be
// removed, the ones added below it can.
ColumnLayout {
    id: card

    property string outputId: "ndi"
    // The sender object. NdiService owns it and only replaces it when the
    // set of outputs changes, which rebuilds this card anyway.
    readonly property var sender: NdiService.sender(outputId)

    readonly property bool _builtin: outputId === "ndi"
    readonly property bool _sending: !!sender && sender.sending
    readonly property string _title: {
        OutputService.outputs  // dep
        if (_builtin) return qsTr("Main output")
        const b = OutputService.output(outputId)
        return b.displayName || outputId
    }
    // The theme the output wears: the main output mirrors the projector
    // unless Dual output mode is on; an added one always has its own.
    readonly property string _themeNote: _builtin
        ? (SettingsService.outputMode === "dual"
            ? qsTr("Own theme: right-click a theme > Set as default > NDI Broadcast")
            : qsTr("Mirrors the projector. Turn on Dual output mode below for its own theme."))
        : qsTr("Own theme: right-click a theme > Set as default > %1").arg(_title)

    Layout.fillWidth: true
    spacing: 0

    // ── Header: name, tally, switch, remove ─────────────────────────────
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: Theme.space.md
        spacing: Theme.space.md

        AppIcon {
            name: "radio"
            color: card._sending ? Theme.color.brand : Theme.color.textTertiary
            size: Theme.icon.md
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2
            Text {
                Layout.fillWidth: true
                text: card._title
                elide: Text.ElideRight
                color: Theme.color.textPrimary
                font.family: Theme.font.family
                font.pixelSize: Theme.font.bodySize
                font.weight: Theme.font.weightMedium
            }
            Text {
                Layout.fillWidth: true
                text: card._themeNote
                wrapMode: Text.WordWrap
                color: Theme.color.textTertiary
                font.family: Theme.font.family
                font.pixelSize: Theme.font.smallSize
            }
        }

        // Tally: PGM = a receiver has this source on air, PVW = previewing
        // it. Hollow until lit; only while broadcasting.
        Row {
            spacing: Theme.space.xs
            visible: card._sending
            Repeater {
                model: [
                    { label: qsTr("PGM"), on: !!card.sender && card.sender.onProgram,
                      fill: Theme.color.live,    ink: "#ffffff" },
                    { label: qsTr("PVW"), on: !!card.sender && card.sender.onPreview,
                      fill: Theme.color.preview, ink: Theme.color.previewSubtle }
                ]
                delegate: Rectangle {
                    width: pill.implicitWidth + Theme.space.sm * 2
                    height: 20
                    radius: 0
                    color: modelData.on ? modelData.fill : "transparent"
                    border.color: modelData.on ? modelData.fill : Theme.color.borderSubtle
                    border.width: 1
                    Text {
                        id: pill
                        anchors.centerIn: parent
                        text: modelData.label
                        color: modelData.on ? modelData.ink : Theme.color.textTertiary
                        font.family: Theme.font.monoFamily
                        font.pixelSize: 10
                        font.weight: Theme.font.weightSemiBold
                        font.letterSpacing: 0.8
                    }
                }
            }
        }

        // On is "broadcasting now, and come up with the NDI button and at
        // launch"; off takes it down and leaves it out of both.
        ToggleSwitch {
            value: card._sending
            enabled: NdiService.available && !!card.sender
            opacity: enabled ? 1.0 : 0.45
            onToggled: {
                if (!card.sender) return
                if (card._sending) {
                    card.sender.stop()
                    card.sender.included = false
                } else {
                    card.sender.included = true
                    card.sender.start()
                }
            }
        }

        Rectangle {
            visible: !card._builtin
            width: 28; height: 28
            radius: 0
            color: removeMa.containsMouse ? Theme.color.liveSubtle : "transparent"
            Behavior on color { ColorAnimation { duration: Theme.motion.instant } }
            AppIcon {
                anchors.centerIn: parent
                name: "trash"
                color: removeMa.containsMouse ? Theme.color.live : Theme.color.textTertiary
                size: Theme.icon.sm
            }
            MouseArea {
                id: removeMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                // The sender stops and its settings go with the output
                // (NdiService::syncOutputs).
                onClicked: OutputService.unregisterOutput(card.outputId)
            }
        }
    }

    // Why it isn't sending, when it tried and couldn't.
    Text {
        Layout.fillWidth: true
        Layout.topMargin: Theme.space.xs
        visible: !card._sending && !!card.sender && card.sender.diagnostic.length > 0
        text: card.sender ? card.sender.diagnostic : ""
        wrapMode: Text.WordWrap
        color: Theme.color.live
        font.family: Theme.font.family
        font.pixelSize: Theme.font.smallSize
    }

    SettingRow {
        title: qsTr("Stream name")
        description: qsTr("What OBS, vMix or a switcher lists this source as")
        dimmed: !NdiService.available
        Rectangle {
            width: 220; height: 30
            radius: 0
            color: Theme.color.canvas
            border.color: nameInput.activeFocus ? Theme.color.brand : Theme.color.borderStrong
            border.width: 1
            opacity: NdiService.available ? 1.0 : 0.45

            TextInput {
                id: nameInput
                anchors.fill: parent
                anchors.leftMargin: Theme.space.md
                anchors.rightMargin: Theme.space.md
                verticalAlignment: TextInput.AlignVCenter
                clip: true
                // Pushed on editingFinished so a rename (which restarts a
                // live source) doesn't happen per keystroke.
                text: card.sender ? card.sender.streamName : ""
                color: Theme.color.textPrimary
                font.family: Theme.font.family
                font.pixelSize: Theme.font.smallSize
                enabled: NdiService.available && !!card.sender
                selectByMouse: true
                onEditingFinished: {
                    if (!card.sender) return
                    if (text.trim().length === 0) text = card.sender.streamName
                    else if (text !== card.sender.streamName) card.sender.streamName = text
                }
                HoverHandler { cursorShape: Qt.IBeamCursor }
            }
        }
    }

    SettingRow {
        title: qsTr("Stills only (saves resources)")
        description: SettingsService.useHeadlessNdi || !card._builtin
            ? qsTr("Sends a new frame only when the slide changes. Videos hold one frame, motion and fades are off. Best for a lyrics or lower-third feed on a busy computer.")
            : qsTr("Needs the headless renderer, below.")
        ToggleSwitch {
            enabled: !!card.sender && (SettingsService.useHeadlessNdi || !card._builtin)
            opacity: enabled ? 1.0 : 0.45
            value: !!card.sender && card.sender.stillsOnly
            onToggled: card.sender.stillsOnly = !card.sender.stillsOnly
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 1
        color: Theme.color.borderSubtle
    }
}
