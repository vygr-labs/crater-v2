// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import Crater

// One renderable layer of the projection scene — image / video / PDF / theme
// nodes for a single (item, kind, page, cropRect) snapshot. Pure rendering:
// no logo, no clear-text fade, no opacity animation. The scene that owns the
// layer is responsible for fading between two of these instances during a
// transition.
//
// Why a reusable component (rather than inlining the rendering twice in
// ProjectionScene): the transition controller needs the outgoing and the
// incoming content rendered side by side so it can fade between them. It
// keeps two instances of this component and alternates which one takes the
// next item, so the one on air is never rewritten mid-fade. It also keeps
// audio mute and theme resolution scoped to a single layer rather than
// racing across two parallel renderers.
//
// Inputs are imperative state, set by the scene when new content arrives.
// They are NOT bound to ProjectionService here, so the scene decides which
// layer shows what. The scene owns the lifecycle; this component just
// renders what it's told.
// Root id is `root`, NOT `layer` — every Item has a built-in `layer`
// attached property of type QQuickItemLayer (Qt's shader-effect opt-in).
// Using `id: layer` here would silently work for top-level child bindings
// (no scope nesting between binding and id) but get shadowed inside any
// nested Item, where `layer` resolves to the inner Item's OWN attached
// property — yielding `TypeError: Property 'X' of object QQuickItemLayer
// is not a function` for the Repeater delegate's clear-fade NodeRenderer
// binding `root.resolveText(modelData)`.
Item {
    id: root

    // ── Required input properties (set by the containing scene) ─────────
    // layerItem mirrors ProjectionService.currentItem's shape — a deep-copy
    // QVariantMap. Reading e.g. layerItem.mediaPath or layerItem.pages here
    // is safe because the scene snapshots whole maps, not bindings.
    property var    layerItem: ({})
    property string layerKind: ""
    property int    layerPage: 0
    property rect   layerCrop: Qt.rect(0, 0, 1, 1)

    // Which output this layer feeds — the OutputService registry id.
    // Drives per-output, per-kind theme resolution (AppState.resolveItemTheme
    // reads OutputService.themeIdFor(outputKind, item.kind)) and audio
    // routing (only the primary scene's current layer is allowed to drive
    // system audio).
    property string outputKind: "primary"

    // Stills only (ProjectionScene.stillsOnly): videos hold one frame and
    // theme motion is off.
    property bool stillsOnly: false

    // Bump-counter forwarded from the scene; rises when ThemeService
    // defaults change, when AllThemes refresh, or when an OutputBinding
    // mutates in the OutputService registry. Pulling it as a dependency
    // of _theme forces re-evaluation in lock-step with the scene's other
    // layer, so a theme edit doesn't leave the two layers out of sync.
    property int    themeRevision: 0

    // Scene sets this true on the current layer and false on the previous
    // (out-going) layer at transition kickoff. Mute follows so the outgoing
    // video frees the audio bus the instant a new item promotes — the
    // alternative (both layers fighting for audio) clicks.
    property bool   audioEnabled: false

    // Duration of the Clear fade inside this layer: the text nodes, the
    // scripture footer and the song credits. The scene passes the output's
    // Clear transition (0 for Cut). Default 280 keeps the historical
    // behavior when this layer is used in isolation (e.g. a future preview
    // tile).
    property int    passiveFadeMs: 280

    // Settings > Projection > Clear hides: Everything. Clear then takes the
    // whole layer off (theme nodes, pictures, video), not only the text.
    property bool   clearAll: false

    // ── Motion ──────────────────────────────────────────────────────────
    // A theme whose nodes carry data.motion brings itself in and takes
    // itself out node by node. The scene drives `shown` and asks how long
    // each takes; for a theme without motion `shown` does nothing and the
    // scene fades this layer as one piece, as it always has.
    property bool   shown: true
    readonly property bool hasMotion: !_isMediaItem && graph.hasMotion
    function entryMs() { return graph.entryMs() }
    function exitMs()  { return graph.exitMs() }
    // Which design is on screen: the theme and the slide's layout. Two
    // slides with the same key can swap their text in place.
    readonly property string designKey: (theme && theme.id ? theme.id : 0) + "|" + _slideLayout

    // ── Readiness ───────────────────────────────────────────────────────
    // True once everything this layer shows has something to paint: the
    // PDF page has rasterized, and every picture and video in the layer
    // (the live media item and any theme background) has decoded or has its
    // first frame. The scene polls this before fading the layer in, because
    // a fade that starts before the media is there ends on black and the
    // media then pops in, which reads as a jump cut.
    //
    // Media components advertise themselves through a `mediaReady`
    // property, found by walking the visible tree. Hidden subtrees don't
    // count, so a suppressed or inactive branch can't hold a transition.
    //
    // `skip` is a set of video urls (activeUrl) not to wait for: the scene
    // passes the ones that already timed out once, so a broken background
    // video costs one wait, not one on every slide.
    function isReady(skip) {
        if (!layerKind) return true
        if (pdfPageImage.visible && pdfPageImage.source.toString() !== ""
                && pdfPageImage.status === Image.Loading)
            return false
        return _walkPending(root, skip || ({}), null)
    }
    // The urls of the videos still holding this layer, for the scene to
    // remember when it gives up waiting.
    function pendingUrls() {
        const out = []
        _walkPending(root, ({}), out)
        return out
    }
    // True when nothing is pending. With `out`, keeps walking and collects
    // the pending videos' urls instead of stopping at the first.
    function _walkPending(item, skip, out) {
        if (!item || item.visible === false) return true
        let ok = true
        if (item.mediaReady === false && !(item.activeUrl && skip[item.activeUrl])) {
            if (!out) return false
            if (item.activeUrl) out.push(item.activeUrl)
            ok = false
        }
        const kids = item.children
        for (let i = 0; i < kids.length; ++i)
            if (!_walkPending(kids[i], skip, out)) {
                if (!out) return false
                ok = false
            }
        return ok
    }

    // ── Theme resolution ────────────────────────────────────────────────
    // Reads through to AppState.resolveItemTheme so this layer honors the
    // outputKind-pinned theme. Depends on themeRevision so external
    // signals from ThemeService / SettingsService propagate in. `theme` is
    // intentionally public — the owning scene reads it to size its
    // letterbox to the current layer's canvas and to gate the no-theme
    // fallback message.
    readonly property var theme: {
        themeRevision  // dep
        // Empty live channel (nothing committed yet → layerKind is "") must
        // render BLANK, not a default-theme background. The operator can now
        // open the audience window before pushing content (TopBar "Go Live"
        // only raises — see AppState.openProjector), and resolveItemTheme would
        // otherwise fall through to ThemeService.defaultFor("song") — line 271
        // defaults an empty item's kind to "song" — and paint that theme's
        // background on a screen that should be dark. The Live pane already
        // shows its "Nothing live" empty state in this case (it gates on
        // liveScheduleIndex / libraryLiveActive); returning an empty theme keeps
        // the projection in agreement. Any real commit sets a non-empty kind,
        // which restores normal resolution.
        if (!layerKind) return ({})
        return AppState.resolveItemTheme(layerItem, outputKind)
    }
    readonly property var _tokens : theme && theme.tokens ? theme.tokens : ({})
    readonly property var _canvas : _tokens.canvas || ({ width: 1920, height: 1080 })
    // The nodes for THIS page's layout, not the theme's whole node list.
    // A v3 theme carries several designs; ThemeService.layoutNodes picks the
    // one the slide names, falls back to the theme's default when the slide
    // was authored under a different theme, and binds the picture
    // placeholder to the slide's own media. A v2 theme resolves to its
    // single implicit layout, so nothing here branches on version. The
    // operator's background (AppState "Operator background") arrives
    // stamped on the snapshot and goes where the design paints its own.
    readonly property var _nodes: ThemeService.layoutNodes(
        _tokens, root._slideLayout, root._slideMediaId,
        Number((layerItem && layerItem.liveBackgroundId) || 0))

    // ── Content classification ──────────────────────────────────────────
    // True when the live item is itself a picture / video / PDF (vs a
    // song/scripture whose theme may have a media background). For these
    // the stage = the media; theme nodes are suppressed so they don't
    // paint over the visible media.
    readonly property bool _isMediaItem: {
        if (!layerItem) return false
        if (layerKind === "image" || layerKind === "video") {
            return (layerItem.mediaPath || "").length > 0
        }
        if (layerKind === "pdf") {
            return (layerItem.mediaId || 0) > 0
        }
        return false
    }

    // Settings > NDI > "Hide pictures and video". Scoped to the NDI
    // scenes (every NDI output): the audience layer keeps painting the
    // media, only the broadcast copies go dark. This is why the check sits here rather
    // than at NdiService's send boundary — `blank` there kills the whole
    // feed, whereas an operator asking to withhold a licensed clip still
    // wants lyrics and scripture reaching the receivers.
    //
    // Only effective on the headless capture path, which builds its own
    // ProjectionScene { outputKind: "ndi" } in BOTH single and dual
    // output mode (see NdiRenderer's kSceneQml). The legacy grabToImage
    // fallback in single mode re-photographs the audience window, so
    // there is no separate NDI scene to suppress — NdiSection says so on
    // the row rather than letting the toggle silently do nothing.
    readonly property bool _mediaSuppressed:
        AppState.isNdiOutput(outputKind) && SettingsService.ndiHideMedia

    // ── Text resolution ─────────────────────────────────────────────────
    // The current page's text content, the reference label, and a helper
    // that maps a text node's linkage to the right string. Matches the
    // pre-extraction logic in ProjectionScene 1:1.
    readonly property string _pageText: {
        if (!layerItem) return ""
        const pages = layerItem.pages
        if (!pages || pages.length === 0) return ""
        const idx = Math.min(layerPage, pages.length - 1)
        const p = pages[idx]
        return (p && p.content) || ""
    }
    readonly property string _refText: {
        if (!layerItem) return ""
        return layerItem.title || layerItem.reference || ""
    }
    // Where the page on screen sits in the item ("1 / 3"), for a Strong's
    // entry that runs over several pages. Empty for a one-page item.
    readonly property string _pageCounter: {
        const pages = (layerItem && layerItem.pages) || []
        if (pages.length < 2) return ""
        return (Math.min(layerPage, pages.length - 1) + 1) + " / " + pages.length
    }
    // A split screen page names each side's passage itself (AppState
    // .buildSplitItem); the item title holds both.
    readonly property string _pageRef: _slideField("ref") || _refText
    // A split screen item's longest verse part, either side, any slide:
    // the verse text is sized for it so the size holds across the slides.
    readonly property string _splitFitText: {
        const it = layerItem
        if (!it || !it.splitRight || !it.pages) return ""
        let best = "", bestLen = -1
        for (let i = 0; i < it.pages.length; i++) {
            const p = it.pages[i]
            const sides = [p.content || "", p.contentRight || ""]
            for (let j = 0; j < 2; j++) {
                const n = sides[j].replace(/\{[^}]*\}|\*\*/g, "").length
                if (n > bestLen) { best = sides[j]; bestLen = n }
            }
        }
        return best
    }
    // Settings > Scripture > Split screen divider: the derived split design's
    // centre line (ThemeTokens deriveSplitNodes) is dropped when it's off.
    function _withoutDivider(nodes) {
        if (SettingsService.splitDivider || !nodes) return nodes
        return nodes.filter(function(n) { return n.id !== "split-divider" })
    }

    // A presentation slide's heading, read off the SAME pages array every
    // other kind uses -- pages[i].title alongside pages[i].content. Nothing
    // in ProjectionService needed to change for this: pages are QVariantMaps
    // already, so a deck simply fills a field the other kinds leave unset,
    // and a song or scripture page (no title key) resolves to "" here and
    // renders an empty title box, which the theme's group card then hugs
    // away to nothing.
    readonly property string _slideTitle: _slideField("title")

    // The rest of the per-slide state, read off the same page map. Every one
    // of these is "" / 0 for a song or scripture page, which is what lets the
    // shared renderer stay kind-agnostic.
    readonly property string _slideSubtitle:  _slideField("subtitle")
    readonly property string _slideBodyRight: _slideField("bodyRight")
    readonly property string _slideLayout:    _slideField("layout")
    readonly property int    _slideMediaId: {
        const p = _currentPage()
        return (p && p.mediaId) || 0
    }

    function _currentPage() {
        if (!layerItem) return null
        const pages = layerItem.pages
        if (!pages || pages.length === 0) return null
        return pages[Math.min(layerPage, pages.length - 1)] || null
    }

    function _slideField(key) {
        const p = _currentPage()
        return (p && p[key]) || ""
    }

    // Composed "Book chapter:verse[-verse]" for the optional footer overlay.
    // Prefers the structured scriptureRef (drops the translation parenthetical
    // the title carries) and falls back to the title/reference.
    readonly property string _footerText: {
        if (layerKind !== "scripture" || !layerItem) return ""
        const r = layerItem.scriptureRef
        if (r && r.book) {
            let s = r.book + " " + r.chapter
            if (r.verseStart) {
                s += ":" + r.verseStart
                if (r.verseEnd && r.verseEnd !== r.verseStart) s += "-" + r.verseEnd
            }
            return s
        }
        return _refText
    }

    // Song credits (Settings > Song > Show author / Show CCLI number), for
    // the `songCredits` linkage and the fallback credits line below.
    readonly property string _songCreditsText:
        layerKind === "song" ? AppState.songCreditsText(layerItem) : ""

    // A theme that places its own credits node owns the credits, so the
    // fallback line stands down rather than printing them twice.
    readonly property bool _themeHasCredits: {
        const n = _nodes || []
        for (let i = 0; i < n.length; i++) {
            if (n[i] && n[i].kind === "text" && n[i].data
                    && n[i].data.linkage === "songCredits")
                return true
        }
        return false
    }

    function resolveText(node) {
        if (!node || node.kind !== "text") return ""
        const data = node.data || {}
        switch (data.linkage) {
            case "scriptureRef":      return _pageRef
            case "scriptureText":     return _pageText
            case "scriptureRefRight":  return _slideField("refRight")
            case "scriptureTextRight": return _slideField("contentRight")
            case "lyric":             return _pageText
            case "presentationTitle": return _slideTitle
            case "presentationBody":  return _pageText
            case "presentationSubtitle":  return _slideSubtitle
            case "presentationBodyRight": return _slideBodyRight
            case "songCredits":       return _songCreditsText
            case "strongsWord":         return _refText
            case "strongsPartOfSpeech": return (layerItem && layerItem.subtitle) || ""
            case "strongsText":         return _pageText
            case "strongsPage":         return _pageCounter
            case "custom":            return data.text || ""
        }
        return data.text || ""
    }

    // ── Media-item branch ───────────────────────────────────────────────
    // Renders when layerKind is image/video and a mediaPath is present.
    // MediaMonitor handles both kinds via its mediaKind switch AND the whole
    // display-option set (fit mode incl. the "default" sentinel, the crop
    // sub-region for image + video, per-item loop + force-mute). Sits inside
    // the layer at canvas-native size — when the scene scales the stage Item
    // this scales with it.
    MediaMonitor {
        id: mediaItemMonitor
        anchors.fill: parent
        visible: root._isMediaItem && !root._mediaSuppressed
                 && (root.layerKind === "image" || root.layerKind === "video")
        mediaKind: visible ? root.layerKind : ""
        mediaPath: visible ? (root.layerItem.mediaPath || "") : ""
        // Fit + crop + loop come off the committed item snapshot. layerCrop is
        // the go-live crop (identity unless the operator committed a section);
        // it matches the item's saved crop once the cropper seeds from it.
        fitMode:  root.layerItem ? (root.layerItem.fitMode || "default") : "default"
        cropRect: root.layerCrop
        loop:     (root.layerItem && root.layerItem.loopVideo !== undefined)
                      ? root.layerItem.loopVideo : true
        freeze:   root.stillsOnly
        // Audio routing: only when this layer is "current" AND its scene is the
        // primary AND the audience window is actually visible AND the item
        // isn't force-muted. The outgoing layer always mutes (audioEnabled set
        // false at transition kickoff) so two videos never fight for the bus.
        muted: !root.audioEnabled
               || root.outputKind !== "primary"
               || !OutputService.projectionOpen
               || (root.layerItem && root.layerItem.muted === true)
               || (ProjectionService.isClear && root.clearAll)
        // Clear hides: Everything takes a live picture or video off too, and
        // its sound with it. Opacity, not visible, so the video keeps its
        // place and picks up where it is when Clear lifts.
        opacity: (ProjectionService.isClear && root.clearAll) ? 0 : 1
        Behavior on opacity { NumberAnimation { duration: root.passiveFadeMs; easing.type: Easing.InOutCubic } }
    }

    // ── PDF page renderer ───────────────────────────────────────────────
    // image://pdfpage/<id>?page=N&cx=...&cy=...&cw=...&ch=... routes through
    // PdfPageImageProvider, which calls MediaService::renderPdfPage. Cropping
    // is done at the rasterizer (pdfium re-renders at canvas DPI for the
    // cropped sub-region) rather than at the QML scenegraph — crisper text
    // inside cropped regions than sourceClipRect would give.
    Image {
        id: pdfPageImage
        anchors.fill: parent
        visible: root._isMediaItem && root.layerKind === "pdf"
        asynchronous: true
        cache: true
        // Keep the page currently on the projection output painted while
        // the next page / crop rasterizes — without this the audience sees
        // a blank frame for the full pdfium render on every page change.
        retainWhileLoading: true
        sourceSize.width:  width
        sourceSize.height: height
        source: {
            if (!visible || !root.layerItem) return ""
            const id   = Number(root.layerItem.mediaId || 0)
            const page = Math.max(0, root.layerPage)
            const c    = root.layerCrop
            return "image://pdfpage/" + id
                 + "?page=" + page
                 + "&cx="   + c.x
                 + "&cy="   + c.y
                 + "&cw="   + c.width
                 + "&ch="   + c.height
        }
        fillMode: Image.PreserveAspectFit
        opacity: (ProjectionService.isClear && root.clearAll) ? 0 : 1
        Behavior on opacity { NumberAnimation { duration: root.passiveFadeMs; easing.type: Easing.InOutCubic } }
    }

    // ── Themed node graph (shared with ThemePreview) ────────────────────
    // The node layout — group/card stacking, autoHeight (hug content), and
    // autoPosition (stack relative to) — lives in ThemedNodeGraph so the live
    // output and the ThemesTab thumbnails render through the SAME renderer.
    // They used to diverge: a card stacked its members live but the preview
    // showed every node at its pre-stack box, so card themes previewed wrong.
    // Suppressed when the live item is itself a media item (see _isMediaItem)
    // so theme nodes don't paint over the visible media — we feed it an empty
    // node list in that case. resolveText maps each text node's linkage to the
    // current live content; clearActive drives the per-text clear fade.
    ThemedNodeGraph {
        id: graph
        anchors.fill: parent
        nodes:          root._isMediaItem ? [] : root._withoutDivider(root._nodes)
        resolveTextFn:  node => root.resolveText(node)
        splitFitText:   root._splitFitText
        clearActive:    ProjectionService.isClear
        clearAll:       root.clearAll
        passiveFadeMs:  root.passiveFadeMs
        // Reduce Motion turns theme motion off along with the transitions,
        // and so does an NDI output's stills-only mode.
        motionEnabled:  !SettingsService.reduceMotion && !root.stillsOnly
        shown:          root.shown
        swapText:       true
        // Live output runs full motion (gradients animate, videos play),
        // except in stills-only, where they hold still at full resolution.
        autoPlayVideos: true
        freezeVideos:   root.stillsOnly
    }

    // ── Scripture reference footer (global toggle) ──────────────────────
    // A render-time reference line, drawn on TOP of the theme regardless of
    // whether the theme authored its own reference node, so Settings >
    // Scripture > "Show book:chapter in footer" is always honored. Neutral
    // white-with-outline styling reads on both light and dark theme
    // backgrounds; sizes/positions relative to the (scaled) layer so it
    // tracks the output resolution. Hidden when blanked, matching the text
    // clear fade.
    Text {
        id: scriptureFooter
        visible: root.layerKind === "scripture"
                 && SettingsService.showScriptureFooter
                 && text.length > 0
        text: root._footerText
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Math.round(root.height * 0.045)
        color: "#ffffff"
        style: Text.Outline
        styleColor: "#cc000000"
        font.family: Theme.font.family
        font.pixelSize: Math.max(12, Math.round(root.height * 0.030))
        font.weight: Theme.font.weightSemiBold
        // Clear fades it with the text. Switching `visible` instead made it
        // vanish in one frame while everything around it faded.
        opacity: ProjectionService.isClear ? 0 : 0.92
        Behavior on opacity { NumberAnimation { duration: root.passiveFadeMs; easing.type: Easing.InOutCubic } }
    }

    // ── Song credits line (global toggles) ──────────────────────────────
    // The fallback for themes without a `songCredits` node: Show author /
    // Show CCLI number draw their own line on top of the theme, the same way
    // the scripture footer above does. Slightly smaller, since it is
    // attribution rather than content. A theme with its own credits node
    // places and styles them itself, so this stays hidden there.
    Text {
        id: songCredits
        visible: root.layerKind === "song"
                 && !root._themeHasCredits
                 && text.length > 0
        text: root._songCreditsText
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Math.round(root.height * 0.035)
        width: Math.min(implicitWidth, root.width * 0.9)
        elide: Text.ElideRight
        color: "#ffffff"
        style: Text.Outline
        styleColor: "#cc000000"
        font.family: Theme.font.family
        font.pixelSize: Math.max(11, Math.round(root.height * 0.024))
        opacity: ProjectionService.isClear ? 0 : 0.85
        Behavior on opacity { NumberAnimation { duration: root.passiveFadeMs; easing.type: Easing.InOutCubic } }
    }
}
