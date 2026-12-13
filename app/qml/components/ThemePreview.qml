// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import Crater

// Renders a theme into a non-interactive preview surface. Letterboxed to
// the theme's canvas aspect inside `anchors.fill`. Mock content is used for
// text nodes so the preview reads the same way for everyone — actual live
// content only appears in ProjectionWindow.
//
// Used by the ThemesTab tile bodies (small thumbnails, autoPlay videos OFF).
// The actual node layout — including group/card stacking + auto-layout — is
// delegated to ThemedNodeGraph, the SAME renderer ProjectionWindow's live
// output uses, so a thumbnail is a faithful preview of what will go live
// (cards stack and hug here exactly as they do on the projection output).
// The theme editor canvas does NOT use this; it has its own NodeDelegate
// rendering that intentionally shows each node at its raw configured box.
//
// Pass a Theme (value type with `.tokens` etc.) via the `theme` property.
Item {
    id: root
    property var  theme               // crater::Theme value
    property bool autoPlayVideos: false   // off for tiles, on for the editor

    // Which of the theme's designs to preview. Empty renders the theme's
    // DEFAULT layout, which is the right answer for a Themes-tab tile: a
    // theme whose first design happened to be "Blank" would otherwise show
    // up in the picker as an empty rectangle. The slide editor's layout
    // chooser sets this per thumbnail so an operator picks a design by
    // looking at it rather than by reading its name.
    property string layoutId: ""

    readonly property var  _tokens: theme && theme.tokens ? theme.tokens : ({})
    readonly property var  _canvas: _tokens.canvas || ({ width: 1920, height: 1080 })
    readonly property var  _nodes:  ThemeService.layoutNodes(_tokens, layoutId)

    // Mock content for the live linkage values. Same mock strings shared by
    // every text node so the preview is deterministic per theme.
    readonly property string mockScriptureRef:  AppState.previewScriptureRef
    readonly property string mockScriptureText: "For God so loved the world, that he gave his only begotten Son, that whosoever believeth in him should not perish, but have everlasting life."
    readonly property string mockLyric:         "Amazing grace, how sweet the sound\nThat saved a wretch like me"
    // Short heading, longer body -- a presentation tile has to show the
    // title/body SIZE relationship, which is the whole thing an operator
    // judges a presentation theme on at thumbnail scale.
    readonly property string mockSlideTitle:    "The God Who Pursues"
    readonly property string mockSlideBody:     "He does not wait at the edge of the far country.\nHe runs."
    // Distinct mock strings per slot, so a two-column design reads as two
    // columns in the thumbnail instead of the same sentence twice, and a
    // title design's subtitle is visibly subordinate to its title.
    readonly property string mockSlideSubtitle:   "Luke 15"
    readonly property string mockSlideBodyRight:  "The elder son stayed home and was just as lost."
    readonly property string mockSongCredits:     "John Newton · CCLI 22025"
    // A Strong's entry, for the strongs* slots and for a Strong's theme's
    // reference / verse slots (an upgraded install's Strong's theme is a
    // copy of a scripture theme, and should preview as a Strong's entry).
    readonly property string mockStrongsWord: "G26 · ἀγάπη (agápē)"
    readonly property string mockStrongsPartOfSpeech: "Noun, feminine"
    readonly property string mockStrongsText: "Definition: love, goodwill\nUsage: love, benevolence, good will; plural: love-feasts."
    readonly property string mockStrongsPage: "1 / 2"
    readonly property bool _strongsKind: !!theme && theme.kind === "strongs"
    // Timers & messages: what each design shows, so a tile of the countdown
    // design reads as a countdown and the message design as a message.
    readonly property bool _overlayKind: !!theme && theme.kind === "overlay"
    function mockOverlayText(id) {
        switch (id) {
            case "countUp": return "12:34"
            case "clock":   return "10:30"
            case "message": return "Please silence your phones"
            default:        return "04:59"
        }
    }
    readonly property string mockOverlayCaption: "Service starts in"
    // The right-hand passage of a split screen slide.
    readonly property string mockScriptureRefRight:  "Romans 5:8 (KJV)"
    readonly property string mockScriptureTextRight: "But God commendeth his love toward us, in that, while we were yet sinners, Christ died for us."

    function resolveText(node) {
        if (!node || node.kind !== "text") return ""
        const data = node.data || {}
        switch (data.linkage) {
            case "scriptureRef":      return _strongsKind ? mockStrongsWord : mockScriptureRef
            case "scriptureText":     return _strongsKind ? mockStrongsText : mockScriptureText
            case "lyric":             return mockLyric
            case "presentationTitle": return mockSlideTitle
            case "presentationBody":  return mockSlideBody
            case "presentationSubtitle":  return mockSlideSubtitle
            case "presentationBodyRight": return mockSlideBodyRight
            case "songCredits":       return mockSongCredits
            case "strongsWord":         return mockStrongsWord
            case "strongsPartOfSpeech": return mockStrongsPartOfSpeech
            case "strongsText":         return mockStrongsText
            case "strongsPage":         return mockStrongsPage
            case "overlayText":         return mockOverlayText(layoutId)
            case "overlayCaption":      return layoutId === "countUp" ? "Sermon"
                                             : (layoutId === "clock" || layoutId === "message")
                                               ? "" : mockOverlayCaption
            case "scriptureRefRight":  return mockScriptureRefRight
            case "scriptureTextRight": return mockScriptureTextRight
            case "custom":            return data.text || ""
        }
        return data.text || ""
    }

    // Letterbox math — scale by the smaller axis so the canvas keeps its
    // aspect ratio regardless of parent shape.
    // Letterbox preserves the canvas aspect; the stage inside renders at
    // canvas-NATIVE pixels and is shrunk by a single `scale` transform — so a
    // node's absolute fontPixelSize (non-auto-fit text, e.g. a fixed-size
    // scripture reference) scales down in proportion with the canvas instead of
    // towering over a scaled-down box. Mirrors ProjectionScene's letterbox /
    // stage split exactly, which is why the thumbnail matches the live output.
    Item {
        id: letterbox
        anchors.centerIn: parent
        readonly property real _scale: Math.min(parent.width  / root._canvas.width,
                                                parent.height / root._canvas.height)
        width:  root._canvas.width  * _scale
        height: root._canvas.height * _scale
        clip: true

        // An overlay theme is drawn over content; show some.
        OverlayBackdrop {
            anchors.fill: parent
            visible: root._overlayKind
        }

        Item {
            id: stage
            width:  root._canvas.width
            height: root._canvas.height
            transformOrigin: Item.TopLeft
            scale: letterbox._scale

            // The whole node graph, INCLUDING group/card stacking + auto-layout,
            // rendered by the same ThemedNodeGraph the live projection output
            // uses. Mock content (root.resolveText) keeps the thumbnail
            // deterministic; videos + gradient animation stay off for a grid.
            ThemedNodeGraph {
                anchors.fill: parent
                nodes:              root._nodes
                resolveTextFn:      node => root.resolveText(node)
                autoPlayVideos:     root.autoPlayVideos
                suppressAnimations: true
                // A preview is never in the projection "clear" state.
                clearActive:        false
            }
        }
    }
}
