// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Controls.Basic

// "A newer Crater is out." Opened by Main.qml once per launch, only when the
// background check finds an update while nothing is live and no other dialog
// is open: it must never land in front of an operator mid-service. Update
// starts the download and shows its progress in Settings > Updates, where
// installing stays an explicit press (see UpdateService).
ModalShell {
    id: root

    readonly property bool _hasNotes: UpdateService.releaseNotes !== ""

    dialogWidth: 480
    dialogHeight: _hasNotes ? 400 : 210
    title: qsTr("Update available")

    Item {
        anchors.fill: parent
        anchors.margins: Theme.space.lg

        Text {
            id: lead
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            text: qsTr("Crater %1 is out. You have %2.")
                      .arg(UpdateService.availableVersion)
                      .arg(UpdateService.currentVersion)
            color: Theme.color.textPrimary
            font.family: Theme.font.family
            font.pixelSize: Theme.font.bodySize
            wrapMode: Text.WordWrap
        }

        Rectangle {
            id: notesBox
            visible: root._hasNotes
            anchors.top: lead.bottom
            anchors.topMargin: Theme.space.md
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: buttons.top
            anchors.bottomMargin: Theme.space.lg
            color: Theme.color.canvas
            border.color: Theme.color.borderSubtle
            border.width: 1

            Flickable {
                id: notesFlick
                anchors.fill: parent
                anchors.margins: Theme.space.md
                clip: true
                contentHeight: notes.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: AppScrollBar {}

                Text {
                    id: notes
                    width: notesFlick.width - Theme.size.scrollBar
                    text: UpdateService.releaseNotes
                    textFormat: Text.MarkdownText
                    color: Theme.color.textSecondary
                    linkColor: Theme.color.brand
                    font.family: Theme.font.family
                    font.pixelSize: Theme.font.smallSize
                    wrapMode: Text.WordWrap
                    onLinkActivated: (link) => UpdateService.openReleasePage()
                }
            }
        }

        Text {
            visible: !root._hasNotes
            anchors.top: lead.bottom
            anchors.topMargin: Theme.space.sm
            anchors.left: parent.left
            text: qsTr("See what's new")
            color: Theme.color.brand
            font.family: Theme.font.family
            font.pixelSize: Theme.font.smallSize
            font.underline: seeMa.containsMouse
            MouseArea {
                id: seeMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: UpdateService.openReleasePage()
            }
        }

        GhostButton {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            text: qsTr("Skip This Version")
            onClicked: {
                UpdateService.skipAvailableVersion()
                AppState.closeModal()
            }
        }

        Row {
            id: buttons
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            spacing: Theme.space.sm

            GhostButton {
                text: qsTr("Later")
                onClicked: AppState.closeModal()
            }

            PrimaryButton {
                variant: "brand"
                text: qsTr("Update")
                onClicked: {
                    AppState.settingsSection = "updates"
                    AppState.openModal("settings", {})
                    UpdateService.downloadUpdate()
                }
            }
        }
    }
}
