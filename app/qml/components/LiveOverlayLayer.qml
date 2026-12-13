// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import Crater

// Draws the live overlay (LiveMessages) over whatever hosts it. Mounted in
// ProjectionScene's canvas stage, so the projector, every mirror output and
// NDI each get one, and in the Live monitors so the operator sees what the
// audience sees. The Messages dialog's preview mounts one with its inputs
// bound to the settings it has not shown yet.
//
// How it looks is a Timers & messages theme (kind "overlay"): the one pinned
// to this output, else the overlay default. The theme carries a design per
// thing the overlay shows (countdown, countUp, clock, message); a missing
// one falls back to the theme's default design. Its overlayText node gets
// the time or the message and overlayCaption the caption. Everything the
// design leaves uncovered is transparent, so the content shows through.
//
// It renders through ThemedNodeGraph at the theme's canvas size, scaled
// into this item, exactly as ProjectionScene renders content, so the editor,
// the thumbnails, the monitors and the projector all agree.
Item {
    id: layer

    // The live singleton by default; the dialog's preview overrides them.
    property bool   shown:     LiveMessages.active
    property string text:      LiveMessages.text
    property string caption:   LiveMessages.captionText
    property bool   isMessage: LiveMessages.showingMessage
    property string mode:      LiveMessages.mode

    // The output this layer draws for, for its pinned overlay theme.
    property string outputKind: "primary"
    // A theme id to use instead (the dialog previewing a pick); 0 resolves.
    property int    themeId: 0

    // Bumped when themes, defaults or output pins change, so an edit in the
    // theme editor reaches a countdown that is already up.
    property int _rev: 0
    Connections {
        target: ThemeService
        function onDefaultsChanged()  { layer._rev++ }
        function onAllThemesChanged() { layer._rev++ }
    }
    Connections {
        target: OutputService
        function onOutputsChanged() { layer._rev++ }
    }
    Connections {
        target: SettingsService
        function onOutputModeChanged() { layer._rev++ }
    }

    readonly property var theme: {
        _rev  // dep
        if (themeId > 0) {
            const t = ThemeService.theme(themeId)
            if (t.id > 0) return t
        }
        return AppState.resolveItemTheme({ kind: "overlay" }, outputKind)
    }
    readonly property var _tokens: theme && theme.tokens ? theme.tokens : ({})
    readonly property var _canvas: _tokens.canvas || ({ width: 1920, height: 1080 })

    // The design for what is up. A message at the end of a countdown is a
    // message, not a countdown.
    readonly property string layoutId:
          isMessage           ? "message"
        : mode === "countup"  ? "countUp"
        : mode === "clock"    ? "clock"
                              : "countdown"
    readonly property var _nodes: {
        _rev  // dep
        return _tokens.layouts ? ThemeService.layoutNodes(_tokens, layoutId, 0, 0) : []
    }

    function _resolve(node) {
        const data = node.data || {}
        switch (data.linkage) {
            case "overlayText":    return layer.text
            case "overlayCaption": return layer.caption
            case "custom":         return data.text || ""
            default:               return ""
        }
    }

    opacity: shown ? 1 : 0
    visible: opacity > 0
    Behavior on opacity {
        NumberAnimation { duration: Theme.motion.normal; easing.type: Easing.InOutCubic }
    }

    // Letterboxed to the theme's canvas, rendered at canvas pixels and
    // scaled, as ProjectionScene does. Loaded only while shown, so a hidden
    // overlay holds no video decoder for a theme with a moving background.
    Loader {
        id: graphLoader
        anchors.fill: parent
        active: layer.visible && layer._nodes.length > 0
        sourceComponent: Item {
            Item {
                id: letterbox
                anchors.centerIn: parent
                readonly property real _scale: Math.min(parent.width  / layer._canvas.width,
                                                        parent.height / layer._canvas.height)
                width:  layer._canvas.width  * _scale
                height: layer._canvas.height * _scale
                clip: true

                Item {
                    width:  layer._canvas.width
                    height: layer._canvas.height
                    transformOrigin: Item.TopLeft
                    scale: letterbox._scale

                    ThemedNodeGraph {
                        anchors.fill: parent
                        nodes:         layer._nodes
                        resolveTextFn: node => layer._resolve(node)
                        // The time changes every second; entrances replaying
                        // each tick would make it flicker.
                        suppressAnimations: true
                        clearActive:   false
                    }
                }
            }
        }
    }

    // No overlay theme at all (a database a newer build wrote and this one
    // cannot read the themes of): plain text, so a countdown still shows.
    Text {
        anchors.centerIn: parent
        width: parent.width * 0.86
        visible: !graphLoader.active && layer.visible
        text: layer.text
        color: "#ffffff"
        horizontalAlignment: Text.AlignHCenter
        font.family: Theme.font.family
        font.weight: Theme.font.weightBold
        font.pixelSize: Math.max(8, layer.height * 0.2)
        font.features: { "tnum": 1 }
        fontSizeMode: Text.Fit
        minimumPixelSize: 8
        wrapMode: Text.WordWrap
        style: Text.Outline
        styleColor: "#000000"
    }
}
