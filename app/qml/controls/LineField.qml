// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import Crater

// A one-line text box with a placeholder. Enter emits accepted(). Shared by
// the Messages and Stage dialogs.
Rectangle {
    id: tb
    property alias text: tbInput.text
    property string placeholder: ""
    signal accepted()
    function focusInput() { tbInput.forceActiveFocus(); tbInput.selectAll() }

    implicitHeight: 40
    radius: 0
    color: Theme.color.canvas
    border.color: tbInput.activeFocus ? Theme.color.brand : Theme.color.borderStrong
    border.width: 1
    Behavior on border.color { ColorAnimation { duration: Theme.motion.instant } }

    TextInput {
        id: tbInput
        anchors.fill: parent
        anchors.leftMargin: Theme.space.md
        anchors.rightMargin: Theme.space.md
        verticalAlignment: TextInput.AlignVCenter
        color: Theme.color.textPrimary
        font.family: Theme.font.family
        font.pixelSize: Theme.font.bodySize
        selectByMouse: true
        activeFocusOnTab: true
        maximumLength: 200
        clip: true
        onAccepted: tb.accepted()
        HoverHandler { cursorShape: Qt.IBeamCursor }

        Text {
            visible: tbInput.text.length === 0
            anchors.verticalCenter: parent.verticalCenter
            text: tb.placeholder
            color: Theme.color.textTertiary
            font.family: Theme.font.family
            font.pixelSize: Theme.font.bodySize
        }
    }
}
