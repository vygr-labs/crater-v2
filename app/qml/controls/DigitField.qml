// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import Crater

// A two or three digit number box for times: minutes, seconds, hours.
// Up and Down step it; Enter emits accepted(). Shared by the Messages and
// Stage dialogs.
Rectangle {
    id: nf
    property int value: initial
    property int maxValue: 59
    property int initial: 0
    signal accepted()
    function focusInput() { nfInput.forceActiveFocus(); nfInput.selectAll() }

    implicitWidth: 72
    implicitHeight: 44
    radius: 0
    color: Theme.color.canvas
    border.color: nfInput.activeFocus ? Theme.color.brand : Theme.color.borderStrong
    border.width: 1

    function _set(v) {
        nf.value = Math.max(0, Math.min(nf.maxValue, v))
        nfInput.text = LiveMessages.pad2(nf.value)
        nfInput.selectAll()
    }

    TextInput {
        id: nfInput
        anchors.fill: parent
        anchors.margins: 4
        horizontalAlignment: TextInput.AlignHCenter
        verticalAlignment: TextInput.AlignVCenter
        color: Theme.color.textPrimary
        font.family: Theme.font.family
        font.pixelSize: Theme.font.titleSize + 4
        font.weight: Theme.font.weightSemiBold
        font.features: { "tnum": 1 }
        selectByMouse: true
        activeFocusOnTab: true
        maximumLength: String(nf.maxValue).length
        validator: IntValidator { bottom: 0; top: nf.maxValue }
        text: LiveMessages.pad2(nf.initial)
        onTextChanged: {
            const v = parseInt(text, 10)
            nf.value = isNaN(v) ? 0 : Math.min(v, nf.maxValue)
        }
        onActiveFocusChanged: if (activeFocus) selectAll()
        onEditingFinished: text = LiveMessages.pad2(nf.value)
        onAccepted: nf.accepted()
        Keys.onUpPressed:   nf._set(nf.value + 1)
        Keys.onDownPressed: nf._set(nf.value - 1)
        HoverHandler { cursorShape: Qt.IBeamCursor }
    }
}
