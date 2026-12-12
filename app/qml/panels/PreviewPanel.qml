// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls.Basic

// Middle top pane — what the operator is *staging*. Shows pages of the
// currently-selected schedule item. A page-row list at the top, a mini
// monitor at the bottom.
Rectangle {
    id: root

    // Slide card view, picked from the header gear menu: "full" (as
    // designed), "compact" (tiny text, tight padding) or "lines" (one
    // line per slide, label inline).
    readonly property string _cardMode: SettingsService.previewCardMode
    readonly property bool   _cardsFull: _cardMode !== "compact" && _cardMode !== "lines"
    // ── Split screen scripture ──────────────────────────────────────────
    // The Preview header's split button: put the previewed passage next to
    // itself in another translation, or next to another passage, for
    // analysis. The result replaces what is previewed (the library preview
    // or the selected schedule row), ready to go live. See AppState
    // .buildSplitItem for how the slides are built.
    function _splitMenu() {
        const item = root.selectedItem
        const split = AppState.isSplitItem(item)
        const leftCode = String(item.scriptureRef.translationCode || "").toUpperCase()
        const rightCode = split
            ? String(item.splitRight.scriptureRef.translationCode || "").toUpperCase() : ""
        const trs = BibleService.translations()
        const compare = []
        for (let i = 0; i < trs.length; i++) {
            const code = String(trs[i].code)
            if (code.toUpperCase() === leftCode) continue
            // Name only when it says more than the code: many imported
            // Bibles are named after their code ("AMPC", "MSG 2").
            const name = String(trs[i].name || "")
            const same = name.replace(/\s+/g, "").toUpperCase() === code.replace(/\s+/g, "").toUpperCase()
            compare.push({
                label: (same || name.length === 0) ? code : code + "  ·  " + name,
                iconName: code.toUpperCase() === rightCode ? "check" : "",
                action: function() {
                    AppState.replacePreviewedItem(AppState.splitWithTranslation(root.selectedItem, code))
                }
            })
        }
        const menu = []
        if (compare.length > 0)
            menu.push({ label: qsTr("Compare with"), iconName: "book-open", submenu: compare })
        menu.push({ label: qsTr("Next to another passage…"), iconName: "columns-2",
                    action: function() { root._askSplitPassage("") } })
        if (split) {
            menu.push({ label: qsTr("Swap sides"), iconName: "arrow-left-right",
                        action: function() {
                            AppState.replacePreviewedItem(AppState.swapSplitSides(root.selectedItem))
                        } })
            menu.push({ label: qsTr("Show one passage"), iconName: "x",
                        action: function() {
                            AppState.replacePreviewedItem(AppState.unsplitItem(root.selectedItem))
                        } })
        }
        return menu
    }

    // A reference typed for the right side. One that doesn't resolve asks
    // again with the text kept, so a typo costs a keystroke, not a retype.
    function _askSplitPassage(seed) {
        const item = root.selectedItem
        Qt.callLater(function() {
            AppState.openModal("naming", {
                title:        seed.length > 0 ? qsTr("No passage found. Try again")
                                              : qsTr("Passage for the right side"),
                placeholder:  qsTr("e.g. Romans 5:8 or Gen 1:1-3 NIV"),
                confirmText:  qsTr("Split"),
                initialValue: seed,
                onConfirm: function(text) {
                    const next = AppState.splitWithPassage(item, text)
                    if (next) AppState.replacePreviewedItem(next)
                    else root._askSplitPassage(text)
                }
            })
        })
    }

    // A card's text. A split screen page shows its right side under the
    // left one, so both passages read at a glance.
    function _cardBody(page) {
        const left = (page && page.content) || ""
        if (!page || !page.contentRight) return left
        return left + "\n" + page.contentRight
    }

    function _cardViewMenu() {
        const opts = [
            { mode: "full",    label: qsTr("Full") },
            { mode: "compact", label: qsTr("Compact") },
            { mode: "lines",   label: qsTr("One line") }
        ]
        return opts.map(function(o) {
            return { label: o.label,
                     iconName: (root._cardMode === o.mode
                                || (o.mode === "full" && root._cardsFull)) ? "check" : "",
                     action: function() { SettingsService.previewCardMode = o.mode } }
        })
    }

    // Panel surface — matches electron's `bg.muted` panel container.
    color: Theme.color.elevated

    // What's currently in the Preview pane. Two sources:
    //   1. AppState.libraryPreviewItem ─ set when the operator clicks a row in
    //      Songs/Scripture/Media tab. Takes priority because library navigation
    //      is the most-recent intent.
    //   2. ScheduleService.currentItems[selectedScheduleIndex] ─ the existing
    //      schedule-driven selection.
    // Clicking a schedule row clears libraryPreviewItem (see AppState.selectScheduleItem),
    // so the two never disagree silently.
    readonly property var selectedItem:
        AppState.libraryPreviewItem !== null
            ? AppState.libraryPreviewItem
            : (AppState.selectedScheduleIndex >= 0
               && AppState.selectedScheduleIndex < ScheduleService.currentItems.length
                   ? ScheduleService.currentItems[AppState.selectedScheduleIndex]
                   : null)

    // True while an arrow or jump key is moving the page, so the
    // auto-scroll in onPreviewSubIndexChanged can tell keys from clicks.
    property bool _keyNav: false
    function _keyMove(f) { _keyNav = true; try { f() } finally { _keyNav = false } }

    // Canonical-shape items carry `pages` (array of {label, content}).
    //
    // Filter to pages that have *content* to display in the list. Media
    // items (image/video/pdf) carry a single placeholder page with empty
    // content — there's nothing textual to project, so showing an empty
    // bordered row for them is just visual noise. ThemedMonitor reads
    // item.pages directly (not this filtered list), so the bottom
    // thumbnail keeps rendering media correctly.
    //
    // Presentations are exempt from the filter. A deck's slides are AUTHORED
    // — the operator made each one and can project each one — where a media
    // item's single page is a synthetic placeholder this filter exists to
    // suppress. A slide legitimately carries no body (a title-only slide
    // renders as a section divider — see V010__presentations.sql), and a
    // slide still being written may be blank entirely, so `content` is the
    // wrong test for this kind: it dropped every such slide, leaving the
    // library row reading "6 slides" and the pane showing one card.
    //
    // Exempting them also re-aligns two indexes that had silently diverged.
    // The cards index into THIS list; ThemedMonitor, ProjectionService and
    // every arrow-key step index into the unfiltered item.pages. One dropped
    // slide put every card after it on the wrong slide.
    readonly property var pages: {
        const raw = selectedItem && selectedItem.pages ? selectedItem.pages : []
        if (selectedItem && selectedItem.kind === "presentation") return raw
        return raw.filter(function(p) {
            return p && p.content && String(p.content).length > 0
        })
    }

    // Crop-and-commit kinds. Only PDF uses the cropper for now — image
    // crop is deferred to a later version, so images fall back to the
    // plain ThemedMonitor display path with no crop rectangle and no
    // commit hint. Video stays out entirely (cropping a playing clip
    // means per-frame re-rasterize, and operator intent there is "watch +
    // send", not "frame + send").
    //
    // A PDF page is a dense document that needs room to read while drawing
    // a crop, so it gets the full body area.
    readonly property bool isPdfMedia:
        selectedItem !== null && selectedItem.kind === "pdf"
    readonly property bool isImageMedia:
        selectedItem !== null && selectedItem.kind === "image"
    readonly property bool isCroppableMedia: isPdfMedia

    // The staged clip, keyed the way MediaPlaybackService keys its players.
    readonly property string previewVideoUrl:
        (selectedItem !== null && selectedItem.kind === "video"
         && (selectedItem.mediaPath || "").length > 0)
            ? "file:///" + selectedItem.mediaPath : ""
    readonly property bool showTransport: previewVideoUrl.length > 0
    // Preview and Live share one player per file, so when the staged clip IS
    // the live clip a Preview pause or seek would move the audience picture.
    // The bar then only mirrors position and points at the Live controls.
    readonly property bool transportIsLive:
        showTransport && previewVideoUrl === AppState.liveVideoUrl

    // ── Header ──────────────────────────────────────────────────────────
    Item {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: Theme.d(40)

        Row {
            anchors.left: parent.left
            anchors.leftMargin: Theme.space.lg
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.space.sm

            AppIcon {
                anchors.verticalCenter: parent.verticalCenter
                name: "eye"
                // Neutral — the champagne channel tint stays on the page
                // cards below, not the panel header icon.
                color: Theme.color.textSecondary
                size: Theme.icon.md
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Preview")
                color: Theme.color.textPrimary
                font.family: Theme.font.family
                font.pixelSize: Theme.font.bodySize
                font.weight: Theme.font.weightMedium
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                // PDFs have no text "pages" (root.pages filters to content-
                // bearing entries, of which a PDF has none) — fall back to
                // the item's pageCount so the operator still sees "3 / 14"
                // while scrolling through a document.
                readonly property int _total: root.isPdfMedia
                    ? ((root.selectedItem && root.selectedItem.pageCount > 0)
                           ? root.selectedItem.pageCount : 1)
                    : root.pages.length
                visible: _total > 0
                text: "· " + (AppState.previewSubIndex + 1) + " / " + _total
                color: Theme.color.textTertiary
                font.family: Theme.font.family
                font.pixelSize: Theme.font.smallSize
            }
        }

        // Split screen: the previewed passage next to another translation
        // or another passage (root._splitMenu).
        IconButton {
            id: splitBtn
            anchors.right: copyBtn.visible ? copyBtn.left : settingsBtn.left
            anchors.rightMargin: Theme.space.xs
            anchors.verticalCenter: parent.verticalCenter
            visible: root.selectedItem !== null
                     && root.selectedItem.kind === "scripture"
                     && !!root.selectedItem.scriptureRef
            iconName: "columns-2"
            iconSize: Theme.icon.sm
            tooltip: qsTr("Split screen")
            // Brand-tinted while the previewed passage is split.
            tint: AppState.isSplitItem(root.selectedItem) ? Theme.color.brand : Theme.color.textSecondary
            onClicked: AppState.openContextMenuAt(splitBtn, splitBtn.width, splitBtn.height + 4,
                                                  root._splitMenu(), { dx: -240 })
        }

        // Copy the previewed scripture to the clipboard — same "quote +
        // attribution" format the Scripture tab produces. Only shown for
        // scripture items: songs/media carry no copyText, so the slot stays
        // empty for them rather than copying something meaningless.
        IconButton {
            id: copyBtn
            anchors.right: settingsBtn.left
            anchors.rightMargin: Theme.space.xs
            anchors.verticalCenter: parent.verticalCenter
            visible: root.selectedItem !== null
                     && root.selectedItem.kind === "scripture"
                     && !!root.selectedItem.copyText
            iconName: copyBtn._copied ? "check" : "copy"
            iconSize: Theme.icon.sm

            property bool _copied: false
            Timer {
                id: copiedReset
                interval: 1200
                onTriggered: copyBtn._copied = false
            }

            onClicked: {
                if (!root.selectedItem || !root.selectedItem.copyText) return
                ClipboardService.setText(AppState.scriptureCopyTextOf(root.selectedItem))
                copyBtn._copied = true
                copiedReset.restart()
            }
        }

        IconButton {
            id: settingsBtn
            anchors.right: parent.right
            anchors.rightMargin: Theme.space.md
            anchors.verticalCenter: parent.verticalCenter
            iconName: "settings"
            iconSize: Theme.icon.sm
            onClicked: {
                AppState.openContextMenuAt(settingsBtn,
                    settingsBtn.width, settingsBtn.height + 4, [
                    { label: qsTr("Card view"), iconName: "layout-list",
                      submenu: root._cardViewMenu() },
                    { label: qsTr("Preview settings…"), iconName: "settings",
                      action: function() { AppState.openModal("settings", {}) } }
                ], { dx: -220 })
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: 1
            color: Theme.color.borderSubtle
        }
    }

    // ── Body: empty state OR page list ──────────────────────────────────
    // Croppable media (image / PDF) no longer restructures the body — the
    // cropper now lives inside the existing mini-monitor frame below, so
    // the Preview card keeps the exact size it had before PDF support.
    Item {
        id: bodyArea
        anchors.top: header.bottom
        anchors.bottom: monitorWrap.top
        anchors.bottomMargin: Theme.space.md
        anchors.left: parent.left
        anchors.right: parent.right

        EmptyState {
            anchors.fill: parent
            visible: !root.selectedItem
            iconName: "eye"
            title: qsTr("No item selected")
            body: qsTr("Select an item from the schedule to preview")
        }

        ListView {
            id: pagesList
            ScrollBar.vertical: AppScrollBar {}
            anchors.fill: parent
            anchors.leftMargin: Theme.space.lg
            // Run to the panel's right edge so the scrollbar rides the gutter
            // instead of sitting on the cards; the delegate insets itself by
            // space.lg on the right (below) to keep the card width unchanged.
            anchors.rightMargin: 0
            anchors.topMargin: Theme.space.sm
            visible: root.selectedItem !== null && !root.isCroppableMedia
            model: root.pages
            clip: true
            cacheBuffer: 200
            spacing: Theme.space.sm
            boundsBehavior: Flickable.StopAtBounds

            // Production-cue card delegate. Three zones:
            //   • indexCol — a full-height 32px left strip carrying the
            //     page number (1, 2, …). Sits flush against the card's
            //     left edge so the column reads as a stable rail
            //     regardless of card height.
            //   • headerBand — top strip carrying just the section title
            //     ("Verse 1" / "Genesis 1:8 · KJV"). No play icon, no
            //     counter — both lived in this band before but moved out
            //     so the title gets the full width.
            //   • bodyArea — wrapped content.
            // Header band is the focal device — its colour shifts on
            // selection while the body stays calm. Card height stays
            // content-determined, but active vs inactive cards share the
            // same geometry (only colour changes), so selection produces
            // a colour event, not a geometry change.
            delegate: Rectangle {
                id: card

                readonly property bool   isActive: AppState.previewSubIndex === index
                readonly property bool   isHover:  pageMa.containsMouse
                // True while the Preview pane owns keyboard focus. When
                // focus moves to Schedule / Library / Live, gold chrome on
                // the active card mutes — bg drops to neutral, border drops
                // to previewMuted desat-gold. The channel identity persists
                // as a faint warm tint without shouting from an unfocused
                // pane.
                readonly property bool   _paneFocused: AppState.activeFocusPanel === "preview"
                // modelData.label carries meaningful context: "Genesis 1:8"
                // for scripture, "Verse 1" / "Chorus" for songs. Empty
                // string when a page has no label (the page index already
                // carries identity via the left-rail indexCol).
                readonly property string headLabel: (modelData && modelData.label && String(modelData.label).length > 0)
                                                    ? String(modelData.label)
                                                    : ""
                // Translation badge — only rendered when the parent item is
                // a scripture verse with a translationCode. Songs/media omit
                // the slot entirely so absence doesn't perform itself.
                // A split screen item names both sides ("KJV · WEB").
                readonly property string translationCode: {
                    const it = root.selectedItem
                    const left = (it && it.scriptureRef && it.scriptureRef.translationCode)
                        ? String(it.scriptureRef.translationCode) : ""
                    if (!AppState.isSplitItem(it)) return left
                    const right = String(it.splitRight.scriptureRef.translationCode || "")
                    return right.length > 0 && right !== left ? left + "  ·  " + right : left
                }
                // Header band hides entirely (height collapses to 0) when
                // there's nothing to render in it — songs without section
                // labels and any other pages whose `label` is empty. Saves
                // the operator from looking at an empty coloured strip.
                readonly property bool hasHeader: headLabel.length > 0
                                               || translationCode.length > 0

                // Inset on the right by space.lg + the scrollbar lane, so the
                // gap to the bar matches the space.lg gap on the left (equal
                // breathing room), with the bar beyond it at the panel edge.
                width:  pagesList.width - Theme.space.lg - Theme.size.scrollBar
                height: bodyArea.y + bodyArea.height + 1

                color: isActive && _paneFocused ? Theme.color.previewSubtle
                                                : isHover  ? Theme.color.overlay
                                                           : Theme.color.raised
                border.color: isActive
                              ? (_paneFocused ? Theme.color.preview
                                              : Theme.color.previewMuted)
                            : isHover  ? Qt.rgba(205/255, 183/255, 142/255, 0.22)
                                       : "transparent"
                border.width: 1

                                
                // ── Index column (left rail) ────────────────────────────
                // Tinted to match the header band so the L-shape (left
                // rail + top band) reads as one continuous frame around
                // the body. Index uses mono font so digit widths stay
                // consistent across 1-50 (single-digit cards don't look
                // misaligned next to double-digit ones).
                Rectangle {
                    id: indexCol
                    anchors.top:    parent.top
                    anchors.left:   parent.left
                    anchors.bottom: parent.bottom
                    anchors.topMargin:    1
                    anchors.leftMargin:   1
                    anchors.bottomMargin: 1
                    width: root._cardsFull ? 32 : 24

                    color: card.isActive && card._paneFocused ? Theme.color.cueRailPreview
                                                              : card.isHover  ? Theme.color.cueRailHover
                                                                              : Theme.color.cueRailIdle
                    
                    Text {
                        anchors.centerIn: parent
                        text: (index + 1).toString()
                        // White on active for symmetry with LivePanel's
                        // index rail. Mid-luminance brand colors (the
                        // champagne `Theme.color.preview`) read fine
                        // against #4a3d28, but textPrimary is even more
                        // legible and gives a consistent "active digit"
                        // appearance across both Preview and Live.
                        color: card.isActive ? Theme.color.textPrimary
                                             : Theme.color.textTertiary
                        font.family:    Theme.font.monoFamily
                        font.pixelSize: root._cardsFull ? Theme.font.bodySize : Theme.font.microSize
                        font.weight:    Theme.font.weightSemiBold
                                            }
                }

                // ── Vertical demarcator ─────────────────────────────────
                // 1px line separating the indexCol from the title/body
                // area. Without it the left rail and the right side read
                // as one continuous coloured block when their tints
                // happen to match (e.g. active card has both in champagne).
                Rectangle {
                    id: vDivider
                    anchors.top:    parent.top
                    anchors.bottom: parent.bottom
                    anchors.left:   indexCol.right
                    anchors.topMargin:    1
                    anchors.bottomMargin: 1
                    width: 1
                    color: card.isActive && card._paneFocused
                           ? Qt.rgba(205/255, 183/255, 142/255, 0.30)
                           : Theme.color.borderSubtle
                                    }

                // ── Header band ─────────────────────────────────────────
                // Collapses to zero height when there's no label to show
                // (and no scripture translation code) — see `hasHeader`
                // above. The horizontal `divider` collapses too, so
                // bodyArea naturally seats flush against the top inset.
                Rectangle {
                    id: headerBand
                    visible: card.hasHeader && root._cardMode !== "lines"
                    height:  visible ? (root._cardsFull ? 22 : 16) : 0
                    anchors.top:   parent.top
                    anchors.left:  vDivider.right
                    anchors.right: parent.right
                    anchors.rightMargin: 1
                    anchors.topMargin:   1

                    color: card.isActive && card._paneFocused ? Theme.color.cueRailPreview
                                                              : card.isHover  ? Theme.color.cueRailHover
                                                                              : Theme.color.cueRailIdle
                    
                    Text {
                        anchors.fill: parent
                        anchors.leftMargin:  Theme.space.sm
                        anchors.rightMargin: Theme.space.sm
                        verticalAlignment: Text.AlignVCenter
                        // Concatenate "REF · TRANSLATION" only when a
                        // translation is present. Songs render just the
                        // section label.
                        text: card.headLabel.toUpperCase()
                              + (card.translationCode.length > 0
                                   ? "  ·  " + card.translationCode
                                   : "")
                        color: card.isActive ? Theme.color.textPrimary : Theme.color.textSecondary
                        font.family:    Theme.font.family
                        font.pixelSize: Theme.font.microSize
                        font.weight:    Theme.font.weightSemiBold
                        font.letterSpacing: 1.2
                        elide: Text.ElideRight
                                            }
                }

                // 1px horizontal divider between header band and body.
                // Hidden along with the header when there's no label —
                // otherwise it'd render as a stray line at the card top.
                Rectangle {
                    id: divider
                    visible: headerBand.visible
                    height:  visible ? 1 : 0
                    anchors.top:   headerBand.bottom
                    anchors.left:  vDivider.right
                    anchors.right: parent.right
                    anchors.rightMargin: 1
                    color: card.isActive && card._paneFocused
                           ? Qt.rgba(205/255, 183/255, 142/255, 0.30)
                           : Theme.color.borderSubtle
                                    }

                // ── Body ────────────────────────────────────────────────
                Item {
                    id: bodyArea
                    anchors.top:   divider.bottom
                    anchors.left:  vDivider.right
                    anchors.right: parent.right
                    anchors.rightMargin: 1
                    readonly property int _pad: root._cardsFull ? Theme.space.sm : Theme.space.xs
                    height: pageText.implicitHeight + _pad * 2

                    Text {
                        id: pageText
                        anchors.top:   parent.top
                        anchors.left:  parent.left
                        anchors.right: parent.right
                        anchors.topMargin:   parent._pad
                        anchors.leftMargin:  Theme.space.sm
                        anchors.rightMargin: Theme.space.sm
                        // Route through dslToHtml so inline formatting
                        // (bold/italic/underline/color) renders inline
                        // — keeps the card a faithful miniature of what
                        // the projection shows. Plain-text content is a
                        // valid DSL string with no markers, so unformatted
                        // lyrics still render as themselves.
                        textFormat:     Text.RichText
                        // One-line view folds the slide's lines together
                        // after its label, and clips at one line.
                        text: root._cardMode === "lines"
                              ? ((card.headLabel.length > 0
                                    ? "<b>" + card.headLabel.toUpperCase() + "</b>&nbsp;&nbsp;" : "")
                                 + LyricsService.dslToHtml(AppState.withVerseNumberSetting(root._cardBody(modelData))
                                                               .split("\n").join(" / ")))
                              : LyricsService.dslToHtml(AppState.withVerseNumberSetting(root._cardBody(modelData)))
                        maximumLineCount: root._cardMode === "lines" ? 1 : 100000
                        clip: root._cardMode === "lines"
                        color:          Theme.color.textPrimary
                        font.family:    Theme.font.family
                        font.pixelSize: root._cardsFull ? Theme.font.bodySize : Theme.font.smallSize
                        wrapMode:       Text.WordWrap
                        lineHeight:     root._cardsFull ? 1.25 : 1.05
                    }
                }

                MouseArea {
                    id: pageMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape:  Qt.PointingHandCursor
                    onClicked: {
                        AppState.previewSubIndex = index
                        // Claim arrow-key navigation for this panel — the
                        // operator clicked here, so subsequent Up/Down
                        // should move within the page list rather than
                        // through the library or schedule.
                        AppState.setActiveFocus("preview")
                    }
                    // Push the page to live but do NOT raise the projection
                    // window. The projection only raises via the explicit
                    // TopBar "Go Live" button (or schedule double-click).
                    // Preview-card double-click is meant to be a quick "stage
                    // this page" without surprising the operator with an
                    // audience-facing window pop.
                    onDoubleClicked: {
                        AppState.previewSubIndex = index
                        AppState.setActiveFocus("preview")
                        AppState.goLive(false)
                    }
                }
            }
        }

        // Wheel scrolls straight to a fixed step and stops at the ends,
        // with no momentum or overshoot (see DirectWheel).
        DirectWheel { target: pagesList }

        // ── Keyboard navigation ─────────────────────────────────────────
        // Driven by Main.qml's window-level Up/Down shortcuts, which fan
        // out via AppState.previewNavigate{Up,Down} when
        // AppState.activeFocusPanel === "preview".
        //
        // Clamp-not-wrap matches the library list convention (see
        // ScriptureTab.onLibraryNavigateUp/Down). Scroll uses
        // ListView.Contain — only nudge the viewport when the active
        // card is off-screen, otherwise the list stays put. Matches the
        // scripture verse list's positionViewAtIndex policy.
        Connections {
            target: AppState
            function onPreviewNavigateUp() { root._keyMove(_navUp) }
            function onPreviewNavigateDown() { root._keyMove(_navDown) }
            function onPreviewJump(where) { root._keyMove(function() { _jump(where) }) }
            function _navUp() {
                // PDF: Up/Down moves the page (the same thing the mouse
                // wheel does inside the cropper — this is the keyboard
                // fallback when the cropper itself doesn't hold focus).
                // When the cropper IS focused it consumes the arrow keys
                // for crop-rectangle nudging and this never fires.
                if (root.isPdfMedia) {
                    if (!root.selectedItem) return
                    AppState.previewSubIndex = Math.max(AppState.previewSubIndex - 1, 0)
                    return
                }
                if (root.isImageMedia) return    // images are single-page
                if (root.pages.length === 0) return
                AppState.previewSubIndex = Math.max(AppState.previewSubIndex - 1, 0)
            }
            function _navDown() {
                if (root.isPdfMedia) {
                    if (!root.selectedItem) return
                    const total = (root.selectedItem.pageCount > 0)
                                      ? root.selectedItem.pageCount : 1
                    AppState.previewSubIndex = Math.min(AppState.previewSubIndex + 1,
                                                       Math.max(0, total - 1))
                    return
                }
                if (root.isImageMedia) return
                if (root.pages.length === 0) return
                AppState.previewSubIndex = Math.min(AppState.previewSubIndex + 1,
                                                   root.pages.length - 1)
            }
            // Home / End / Page Up / Page Down. A PDF has no section labels,
            // so only first and last apply to it.
            function _jump(where) {
                if (root.isPdfMedia) {
                    if (!root.selectedItem) return
                    const total = (root.selectedItem.pageCount > 0)
                                      ? root.selectedItem.pageCount : 1
                    if (where === "first") AppState.previewSubIndex = 0
                    else if (where === "last") AppState.previewSubIndex = total - 1
                    return
                }
                if (root.isImageMedia) return
                const t = AppState.pageJumpTarget(root.pages, AppState.previewSubIndex, where)
                if (t >= 0) AppState.previewSubIndex = t
            }
            function onPreviewSubIndexChanged() {
                // Fires on every previewSubIndex update — click, key,
                // schedule sync, anything. positionViewAtIndex with
                // Contain is a no-op when the card is already fully
                // visible (the common case on click), so the unified
                // handler is safe to wire here.
                // Arrow and jump keys honour Settings > Scrolling.
                if (root._keyNav && !SettingsService.autoScrollPreview) return
                if (pagesList.visible && AppState.previewSubIndex >= 0
                                      && AppState.previewSubIndex < root.pages.length) {
                    pagesList.positionViewAtIndex(AppState.previewSubIndex,
                                                  ListView.Contain)
                }
            }
            function onPreviewActivate() {
                // Enter on a focused preview card → push to live. For
                // croppable media this routes through the cropper's
                // crop-aware goLive path (so a staged rect goes live).
                // For songs/scriptures, same call as the existing
                // double-click path: goLive(false), no raise.
                if (root.isCroppableMedia) {
                    cropper.commitRequested()
                    return
                }
                if (root.pages.length === 0) return
                AppState.goLive(false)
            }
        }
    }

    // ── Mini monitor ────────────────────────────────────────────────────
    // Thumbnail-scale mirror of the projection: ThemedMonitor resolves the
    // appropriate theme for the selected item's kind (per-item override or
    // user default), or hands off to MediaMonitor when the item is an
    // image/video. Operator audio is muted here — live carries audio.
    //
    // Size + position policy:
    //   • Compact (page list has rows — songs, scripture): a small
    //     160×90 thumb anchored to the LEFT, with an info column to its
    //     right showing the item title and "Slide N of M". This gives
    //     the operator a "what's projected" reference alongside readable
    //     metadata without consuming centerline real estate.
    //   • Fullsize (page list is empty — media items, or pages all
    //     filtered for empty content): the monitor takes over the body
    //     area, centered horizontally. Info column hides — there's
    //     nothing to label that the bigger thumbnail isn't already
    //     showing.
    // Anchor swap is done via States/AnchorChanges (the only way QML
    // cleanly toggles between two anchors at runtime).
    Item {
        id: monitorWrap
        // Sits on the video transport for a staged clip. The bar collapses
        // to zero height otherwise, so the monitor keeps its old bottom edge.
        anchors.bottom: previewTransport.top
        anchors.bottomMargin: root.showTransport ? Theme.space.sm : 0
        anchors.leftMargin: Theme.space.lg

        // Guard on selectedItem — otherwise the empty pages list when
        // nothing is selected (fresh open, or after clear) would fire
        // fullsize and the monitor would squash the "No item selected"
        // EmptyState. We only want to expand when something is selected
        // *and* it has no text pages to render (i.e. media items —
        // image / video / pdf). Croppable media renders CroppableMediaPreview
        // inside this same frame.
        //
        // PDF gets the full body area (a document page needs room to read
        // while cropping); image / video keep the established 16:9 card.
        readonly property bool fullsize: root.selectedItem !== null && root.pages.length === 0
        readonly property real maxFullW: parent.width - Theme.space.lg * 2
        readonly property real maxFullH: parent.height - header.height
                                          - Theme.space.md      // body top gap
                                          - Theme.space.lg      // monitor bottom gap
                                          - (root.showTransport  // video transport
                                                 ? previewTransport.implicitHeight + Theme.space.sm
                                                 : 0)

        // Compact size tracks the pane instead of sitting at a hard 160x90.
        // The old constant meant the monitor never grew with the window: on
        // a wide console the operator got a postage stamp in a 900px pane,
        // which is the surface they actually watch. The floor keeps a 1080p
        // console identical to before (0.30 of that pane is under 160), and
        // the ceiling stops the monitor eating the pages list on an
        // ultrawide. monitorInfo beside it just elides earlier.
        readonly property real compactWidth:
            Math.max(160, Math.min(288, parent.width * 0.30))

        width:  root.isPdfMedia ? maxFullW
              : fullsize        ? Math.min(maxFullW, maxFullH * 16 / 9)
                                : compactWidth
        height: root.isPdfMedia ? maxFullH
                                : width * 9 / 16

        state: fullsize ? "fullsize" : "compact"
        states: [
            State {
                name: "compact"
                AnchorChanges {
                    target: monitorWrap
                    anchors.left: monitorWrap.parent.left
                    anchors.horizontalCenter: undefined
                }
            },
            State {
                name: "fullsize"
                AnchorChanges {
                    target: monitorWrap
                    anchors.left: undefined
                    anchors.horizontalCenter: monitorWrap.parent.horizontalCenter
                }
            }
        ]

        // Smooth the swap so a media→song selection change doesn't pop.
        Behavior on width  { NumberAnimation { duration: Theme.motion.normal; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: Theme.motion.normal; easing.type: Easing.OutCubic } }

        Rectangle {
            anchors.fill: parent
            radius: 0
            color: "#000000"
            border.color: Theme.color.borderStrong
            border.width: 1
            // Sharp corners — matches the rest of the operator console
            // (library tiles, schedule rows, scripture rows). clip stays
            // true so the inner gradient/monitor doesn't overhang the edge.
            clip: true

            Rectangle {
                anchors.fill: parent
                anchors.margins: 1
                radius: 0
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#0d0d12" }
                    GradientStop { position: 1.0; color: "#050508" }
                }
            }

            ThemedMonitor {
                anchors.fill: parent
                anchors.margins: 1
                visible: !root.isCroppableMedia
                item: root.selectedItem
                // What Go Live would put behind it: the row's own background,
                // else the one set for the rest of the service.
                backgroundMediaId: AppState.backgroundFor(root.selectedItem,
                    AppState.libraryPreviewItem !== null ? null : root.selectedItem)
                pageIndex: AppState.previewSubIndex
                muted: true
                // Reflect the item's saved crop + fit so the preview is WYSIWYG
                // against what will project (ThemedMonitor reads fit/loop/mute
                // off the item map; cropRect it takes here).
                cropRect: (root.selectedItem && root.selectedItem.cropRect)
                              ? root.selectedItem.cropRect : Qt.rect(0, 0, 1, 1)
            }

            // ── Quick fit control (image / video) ───────────────────────
            // A compact Contain/Cover/Stretch set overlaid bottom-centre for
            // image/video items — the fast path next to the full Edit… modal.
            // Persists via MediaService.setFitMode; the Media tab's reactive
            // re-push refreshes this preview so the change shows immediately.
            // (PDF nav also lives bottom-centre but is mutually exclusive —
            // fit is image/video only.)
            Rectangle {
                id: fitBar
                visible: root.selectedItem !== null
                         && (root.selectedItem.kind === "image"
                             || root.selectedItem.kind === "video")
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Theme.space.md
                width:  fitControl.width + Theme.space.sm * 2
                height: fitControl.height + Theme.space.xs * 2
                color: Qt.rgba(0, 0, 0, 0.72)
                border.color: Theme.color.borderStrong
                border.width: 1
                radius: 0

                // Absorb stray clicks on the bar padding.
                MouseArea { anchors.fill: parent }

                SegmentedControl {
                    id: fitControl
                    anchors.centerIn: parent
                    width: 210
                    height: 26
                    options: [
                        { value: "contain", label: qsTr("Contain") },
                        { value: "cover",   label: qsTr("Cover") },
                        { value: "stretch", label: qsTr("Stretch") }
                    ]
                    current: root.selectedItem ? root.selectedItem.fitMode : "default"
                    onChanged: function(v) {
                        if (root.selectedItem && root.selectedItem.mediaId)
                            MediaService.setFitMode(root.selectedItem.mediaId, v)
                    }
                }
            }

            // ── Crop-and-commit surface (PDF) ───────────────────────────
            // The operator drags a rectangle here and presses Enter to
            // commit the cropped section live. PDF page navigation is
            // driven by the prev/next buttons below — not by this component.
            CroppableMediaPreview {
                id: cropper
                anchors.fill: parent
                anchors.margins: 1
                visible: root.isCroppableMedia
                item:    root.isCroppableMedia ? root.selectedItem : null
                pageIndex: AppState.previewSubIndex

                // Claim preview keyboard ownership the instant the operator
                // touches the cropper. Without this the window-level Enter
                // shortcut (Main.qml) routes by AppState.activeFocusPanel —
                // which would still say "library"/"schedule" — and Enter
                // would commit through the non-crop-aware goLive() path,
                // silently dropping the crop.
                onInteracted: AppState.setActiveFocus("preview")

                // Mirror the live crop rectangle into AppState so the
                // button-driven go-live paths (TopBar Go Live, schedule
                // double-click, Ctrl+L) can apply the same crop the
                // operator sees — not just the Enter path.
                onCropChanged: AppState.previewCropRect = cropper.cropRect
                Component.onCompleted: AppState.previewCropRect = cropper.cropRect

                onCommitRequested: {
                    if (!root.selectedItem) return
                    AppState.setActiveFocus("preview")
                    // Crop-aware goLive overload. raise=false matches the
                    // existing preview-card double-click / Enter contract:
                    // the projector window only raises via explicit TopBar
                    // Go-Live or schedule double-click.
                    ProjectionService.goLiveWithCrop(root.selectedItem,
                                                      AppState.previewSubIndex,
                                                      cropper.cropRect)
                    // Mirror the schedule/live bookkeeping the regular
                    // goLive path does so LivePanel + ScheduleService agree.
                    AppState.liveScheduleIndex = AppState.libraryPreviewItem !== null
                                                     ? -1
                                                     : AppState.selectedScheduleIndex
                    AppState.liveSubIndex      = AppState.previewSubIndex
                    AppState.libraryLiveActive = (AppState.libraryPreviewItem !== null)
                    AppState.isClear           = false
                }
            }

            // Faint commit-hint chrome — only while a crop is drawn.
            Rectangle {
                visible: root.isCroppableMedia && cropper.cropActive
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: Theme.space.sm
                anchors.rightMargin: Theme.space.sm
                color: Qt.rgba(0, 0, 0, 0.65)
                border.color: Theme.color.brandHover
                border.width: 1
                radius: 0
                width: hintText.implicitWidth + Theme.space.md * 2
                height: hintText.implicitHeight + Theme.space.xs * 2

                Text {
                    id: hintText
                    anchors.centerIn: parent
                    text: qsTr("Press Enter to send selection")
                    color: Theme.color.textPrimary
                    font.family: Theme.font.family
                    font.pixelSize: Theme.font.smallSize
                    font.weight: Theme.font.weightSemiBold
                }
            }

            // ── PDF page navigation ─────────────────────────────────────
            // Two buttons + a page indicator, overlaid bottom-centre of the
            // cropper. Replaces wheel-scroll navigation, which read as
            // unintuitive. Each button also claims preview keyboard focus so
            // a subsequent Enter commits through the crop-aware path.
            Rectangle {
                id: pdfPageNav
                visible: root.isPdfMedia && root.selectedItem !== null
                         && root.selectedItem.pageCount > 1
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Theme.space.md
                width:  navRow.implicitWidth  + Theme.space.md * 2
                height: navRow.implicitHeight + Theme.space.xs * 2
                color: Qt.rgba(0, 0, 0, 0.72)
                border.color: Theme.color.borderStrong
                border.width: 1
                radius: 0

                readonly property int _total:
                    (root.selectedItem && root.selectedItem.pageCount > 0)
                        ? root.selectedItem.pageCount : 1

                // Absorb clicks on the bar's padding so they don't fall
                // through to the cropper underneath and start a crop drag.
                // Declared before navRow so the IconButtons stay on top.
                MouseArea { anchors.fill: parent }

                Row {
                    id: navRow
                    anchors.centerIn: parent
                    spacing: Theme.space.sm

                    IconButton {
                        anchors.verticalCenter: parent.verticalCenter
                        iconName: "chevron-left"
                        iconSize: Theme.icon.sm
                        enabled: AppState.previewSubIndex > 0
                        onClicked: {
                            AppState.setActiveFocus("preview")
                            AppState.previewSubIndex =
                                Math.max(AppState.previewSubIndex - 1, 0)
                        }
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: (AppState.previewSubIndex + 1) + " / " + pdfPageNav._total
                        color: Theme.color.textPrimary
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.smallSize
                        font.weight: Theme.font.weightMedium
                    }
                    IconButton {
                        anchors.verticalCenter: parent.verticalCenter
                        iconName: "chevron-right"
                        iconSize: Theme.icon.sm
                        enabled: AppState.previewSubIndex < pdfPageNav._total - 1
                        onClicked: {
                            AppState.setActiveFocus("preview")
                            AppState.previewSubIndex =
                                Math.min(AppState.previewSubIndex + 1,
                                         pdfPageNav._total - 1)
                        }
                    }
                }
            }
        }
    }

    // ── Video transport ─────────────────────────────────────────────────
    // The one place the operator drives a clip. Scrub to a spot, pause or
    // set loop here and Go Live carries it on from there (marksCue, see
    // MediaPlaybackService::cueForLive). A clip left alone still goes live
    // from its first frame. When the staged clip is the one on air the
    // player is shared, so the bar turns crimson: it now moves the audience
    // picture. No audio controls (Preview is silent) and no shortcut hints
    // (the console video shortcuts drive the live clip).
    MediaTransportBar {
        id: previewTransport
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.space.lg
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(parent.width - Theme.space.lg * 2,
                        Math.max(monitorWrap.width, 320))
        height: root.showTransport ? implicitHeight : 0
        visible: root.showTransport
        source: root.previewVideoUrl
        accent: root.transportIsLive ? Theme.color.live : Theme.color.preview
        showAudio: false
        marksCue: true
    }

    // ── Item info (right of monitor when compact) ──────────────────────
    // Shows the selected item's title plus "Slide N of M". Hidden when
    // the monitor is fullsize because the media takeover already
    // commands the operator's attention — adding text alongside would
    // just compete.
    Column {
        id: monitorInfo
        visible: !monitorWrap.fullsize && root.selectedItem !== null
        anchors.left:           monitorWrap.right
        anchors.leftMargin:     Theme.space.lg
        anchors.right:          parent.right
        anchors.rightMargin:    Theme.space.lg
        anchors.verticalCenter: monitorWrap.verticalCenter
        spacing: Theme.space.xs

        Text {
            width: parent.width
            text:  root.selectedItem && root.selectedItem.title
                       ? String(root.selectedItem.title)
                       : ""
            color: Theme.color.textPrimary
            font.family:    Theme.font.family
            font.pixelSize: Theme.font.bodySize
            font.weight:    Theme.font.weightMedium
            elide: Text.ElideRight
        }

        Text {
            visible: root.pages.length > 1
            text: qsTr("Slide %1 of %2")
                    .arg(AppState.previewSubIndex + 1)
                    .arg(root.pages.length)
            color: Theme.color.textSecondary
            font.family:    Theme.font.family
            font.pixelSize: Theme.font.smallSize
        }
    }

    // Right divider
    Rectangle {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: 1
        color: Theme.color.borderSubtle
    }
}
