// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

pragma Singleton
import QtQuick

// A message for the person on stage: "Wrap up", "Five minutes". Shown in a
// banner across the stage display, never on the audience screen, and it
// stays until the operator clears it. Sent from the Stage dialog.
//
// Session state, like StageTimer: nothing is saved.
QtObject {
    id: root

    property string text: ""
    readonly property bool shown: text.length > 0
    // Bumped on every send, so the stage display can flash even when the
    // same message goes out twice.
    property int sendCount: 0

    readonly property var presets: [
        qsTr("Wrap up"),
        qsTr("5 minutes"),
        qsTr("2 minutes"),
        qsTr("Slow down"),
        qsTr("Speed up"),
        qsTr("Check your mic"),
        qsTr("Look at the stage monitor")
    ]

    function send(msg) {
        const t = String(msg || "").trim()
        if (t.length === 0) return
        text = t
        sendCount++
    }

    function clear() {
        text = ""
    }
}
