// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick

// A stand-in for the live slide behind a Timers & messages theme, in the
// theme editor, the Themes tab tiles and the Messages dialog's preview. An
// overlay theme is mostly transparent, and drawn over black its Dimmed,
// Text only and Corner looks would be impossible to tell apart. A soft
// colour field with a few faint "lines of a slide" reads as content without
// competing with the overlay on top of it.
Item {
    id: root
    clip: true

    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: "#2f4a6b" }
            GradientStop { position: 0.55; color: "#5b4a78" }
            GradientStop { position: 1.0; color: "#8a5a5f" }
        }
    }

    // Three faint bars where a slide's text would be.
    Column {
        anchors.centerIn: parent
        width: parent.width * 0.62
        spacing: root.height * 0.05
        Repeater {
            model: [1.0, 0.86, 0.64]
            Rectangle {
                required property real modelData
                anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width * modelData
                height: Math.max(2, root.height * 0.045)
                radius: height / 2
                color: "#ffffff"
                opacity: 0.16
            }
        }
    }
}
