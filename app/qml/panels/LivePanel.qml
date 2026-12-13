// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls.Basic

// Right top pane — what's currently on the projector. Shows the live
// item's pages with the live page highlighted in red.
Rectangle {
    id: root

    // Slide card view, picked from the header gear menu: "full" (as
    // designed), "compact" (tiny text, tight padding) or "lines" (one
    // line per slide, label inline).
    readonly property string _cardMode: SettingsService.liveCardMode
    readonly property bool   _cardsFull: _cardMode !== "compact" && _cardMode !== "lines"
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
                     action: function() { SettingsService.liveCardMode = o.mode } }
        })
    }

    // Panel surface — matches electron's `bg.muted` panel container.
    color: Theme.color.elevated

    // Live item, its projectable pages, and whether anything is live. The
    // derivations live in AppState (liveItem / livePages / liveIsActive) so
    // the live dock beside open dialogs reads the very same list: a row
    // index there means exactly what a card index means here.
    readonly property var  liveItem: AppState.liveItem
    readonly property var  pages:    AppState.livePages
    // True while an arrow or jump key is moving the live page, so the
    // auto-scroll in onLiveSubIndexChanged can tell keys from clicks.
    property bool _keyNav: false
    function _keyMove(f) { _keyNav = true; try { f() } finally { _keyNav = false } }
    readonly property bool isLive:   AppState.liveIsActive

    // Video transport under the monitor whenever the committed live item is a
    // clip. Keyed off AppState.liveVideoUrl (ProjectionService's item) so the
    // bar always drives the clip the audience output is playing.
    readonly property bool showTransport: isLive && AppState.liveVideoUrl.length > 0

    // ── Auto-advance ────────────────────────────────────────────────────
    // Steps a live, multi-slide item to its next page on a timer, honoring
    // the Settings > Song > Auto-advance preferences. Only songs (and any
    // future multi-page text kind) qualify — single-slide media/scripture
    // have pages.length <= 1 and are skipped. Blanking (AppState.isClear)
    // pauses it. The timer is re-armed for a FULL delay after every page
    // change (manual OR automatic) via _syncAutoAdvance(), so a manual jump
    // never gets a truncated interval and a resumed song starts fresh. We
    // drive start/stop imperatively rather than binding `running` because a
    // bound `running` can't coexist with the restart() we need for re-arming.
    Timer {
        id: autoAdvanceTimer
        interval: Math.max(1, SettingsService.autoAdvanceDelaySeconds) * 1000
        repeat: true
        onTriggered: {
            const last = root.pages.length - 1
            if (last < 1) { root._stopAutoAdvance(); return }
            if (AppState.liveSubIndex < last) {
                AppState.liveSubIndex = AppState.liveSubIndex + 1
                ProjectionService.setPage(AppState.liveSubIndex)
            } else if (SettingsService.autoAdvanceLoop) {
                AppState.liveSubIndex = 0
                ProjectionService.setPage(AppState.liveSubIndex)
            } else {
                root._stopAutoAdvance()   // reached the end, nothing to loop to
            }
        }
    }

    function _syncAutoAdvance() {
        const last = root.pages.length - 1
        const shouldRun = SettingsService.autoAdvance
                       && root.isLive
                       && last >= 1
                       && !AppState.isClear
                       && (SettingsService.autoAdvanceLoop || AppState.liveSubIndex < last)
        if (shouldRun) {
            autoAdvanceTimer.restart()   // (re)arm a fresh full interval
            AppState.autoAdvanceIntervalMs = autoAdvanceTimer.interval
            AppState.autoAdvanceDueAt = Date.now() + autoAdvanceTimer.interval
        } else {
            _stopAutoAdvance()
        }
    }

    function _stopAutoAdvance() {
        autoAdvanceTimer.stop()
        AppState.autoAdvanceDueAt = 0
        AppState.autoAdvanceIntervalMs = 0
    }

    // The timer repeats on its own when looping back to a page it is already
    // on; keep the published due time moving with it.
    Connections {
        target: autoAdvanceTimer
        function onTriggered() {
            if (autoAdvanceTimer.running)
                AppState.autoAdvanceDueAt = Date.now() + autoAdvanceTimer.interval
        }
    }
    Component.onDestruction: { AppState.autoAdvanceDueAt = 0; AppState.autoAdvanceIntervalMs = 0 }

    // Re-sync on every input that gates or paces the timer. liveSubIndex
    // firing here (from either a manual jump or the timer's own advance) is
    // what re-arms the full delay for the next slide.
    // One handler, two jobs — QML permits only a single `onPagesChanged`
    // declaration on this object, so the Ctrl+Arrow reset lives here rather
    // than in its own block next to the `pages` property it reacts to.
    //
    // The reset: whatever the operator was pointing at with Ctrl+Arrow stops
    // meaning anything once a different item goes live, because the index
    // would carry over onto an unrelated page list. Drop the highlight rather
    // than let it land somewhere arbitrary.
    onPagesChanged: {
        AppState.liveScrubIndex = -1
        _syncAutoAdvance()
    }
    onIsLiveChanged: _syncAutoAdvance()
    Connections {
        target: SettingsService
        function onAutoAdvanceChanged()             { root._syncAutoAdvance() }
        function onAutoAdvanceDelaySecondsChanged() { root._syncAutoAdvance() }
        function onAutoAdvanceLoopChanged()         { root._syncAutoAdvance() }
    }
    Connections {
        target: AppState
        function onIsClearChanged()      { root._syncAutoAdvance() }
        function onLiveSubIndexChanged() { root._syncAutoAdvance() }
    }

    // ── Header ──────────────────────────────────────────────────────────
    Item {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: Theme.d(40)

        // LIVE pill — visible only when something's live.
        Rectangle {
            id: livePill
            visible: root.isLive
            anchors.left: parent.left
            anchors.leftMargin: Theme.space.lg
            anchors.verticalCenter: parent.verticalCenter
            height: 22
            width: liveLabel.implicitWidth + Theme.space.md * 2 + liveDot.width + Theme.space.xs
            radius: 4
            color: Theme.color.live

            Row {
                anchors.centerIn: parent
                spacing: Theme.space.xs

                Rectangle {
                    id: liveDot
                    anchors.verticalCenter: parent.verticalCenter
                    width: 6; height: 6; radius: 3
                    color: "#ffffff"

                    SequentialAnimation on opacity {
                        running: root.isLive
                        loops: Animation.Infinite
                        NumberAnimation { from: 1.0; to: 0.4; duration: 800; easing.type: Easing.InOutQuad }
                        NumberAnimation { from: 0.4; to: 1.0; duration: 800; easing.type: Easing.InOutQuad }
                    }
                }
                Text {
                    id: liveLabel
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("LIVE")
                    color: "#ffffff"
                    font.family: Theme.font.family
                    font.pixelSize: Theme.font.smallSize
                    font.weight: Theme.font.weightSemiBold
                    font.letterSpacing: 1.0
                }
            }
        }

        // Idle label when nothing is live (keeps header height consistent).
        Row {
            id: idleLabel
            visible: !root.isLive
            anchors.left: parent.left
            anchors.leftMargin: Theme.space.lg
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.space.sm

            AppIcon {
                anchors.verticalCenter: parent.verticalCenter
                name: "radio"
                color: Theme.color.textTertiary
                size: Theme.icon.md
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Live")
                color: Theme.color.textSecondary
                font.family: Theme.font.family
                font.pixelSize: Theme.font.bodySize
                font.weight: Theme.font.weightMedium
            }
        }

        // The background set for the rest of the service (Media tab > Use
        // as Background), named so it's never a mystery why every song looks
        // different, with the way back to the themes' own one click away.
        // A row's own background shows on its schedule row instead.
        Rectangle {
            id: bgChip
            visible: AppState.serviceBackground !== null
            anchors.left: root.isLive ? livePill.right : idleLabel.right
            anchors.leftMargin: Theme.space.sm
            anchors.right: settingsBtn.left
            anchors.rightMargin: Theme.space.sm
            anchors.verticalCenter: parent.verticalCenter
            height: 22
            color: "transparent"

            Rectangle {
                height: parent.height
                width: Math.min(parent.width, chipRow.implicitWidth + Theme.space.sm * 2)
                radius: height / 2
                color: Theme.color.raised
                border.color: Theme.color.borderStrong
                border.width: 1

                Row {
                    id: chipRow
                    anchors.left: parent.left
                    anchors.leftMargin: Theme.space.sm
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.space.xs

                    AppIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: "image"
                        size: Theme.icon.sm
                        color: Theme.color.textSecondary
                    }
                    Text {
                        id: bgChipLabel
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth,
                                        bgChip.width - Theme.space.sm * 2 - Theme.icon.sm - 18 - Theme.space.xs * 2)
                        text: qsTr("Service background: %1").arg(AppState.serviceBackground
                                                         ? AppState.serviceBackground.title : "")
                        elide: Text.ElideRight
                        color: Theme.color.textSecondary
                        font.family: Theme.font.family
                        font.pixelSize: Theme.font.smallSize
                    }
                    IconButton {
                        id: bgChipClear
                        anchors.verticalCenter: parent.verticalCenter
                        width: 18; height: 18
                        iconName: "x"
                        iconSize: Theme.icon.sm
                        tooltip: qsTr("Back to the themes' own backgrounds")
                        onClicked: AppState.setServiceBackground(0)
                    }
                }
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
                    { separator: true },
                    { label: qsTr("Clear output"),     iconName: "x",
                      action: function() { AppState.clearLive() } },
                    { label: qsTr("Toggle logo"),      iconName: "image",
                      action: function() { AppState.toggleLogo() } },
                    { separator: true },
                    { label: qsTr("Output settings…"), iconName: "monitor",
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

    // ── Body ────────────────────────────────────────────────────────────
    Item {
        anchors.top: header.bottom
        anchors.bottom: monitorWrap.top
        anchors.bottomMargin: Theme.space.md
        anchors.left: parent.left
        anchors.right: parent.right

        EmptyState {
            anchors.fill: parent
            visible: !root.isLive
            iconName: "radio"
            // `isClear` no longer collapses isLive (see property comment
            // above), so the previous "Display cleared" branch is now
            // unreachable. Single message when no live item exists.
            title: qsTr("Nothing live")
            body: qsTr("Double-click a preview item to go live")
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
            visible: root.isLive
            model: root.pages
            clip: true
            cacheBuffer: 200
            spacing: Theme.space.sm
            boundsBehavior: Flickable.StopAtBounds

            // Production-cue card delegate — same anatomy as PreviewPanel's
            // delegate, but channel-recoloured to crimson. Structure
            // mirrored so the operator sees a parallel pair of cue lists:
            // champagne = staged, crimson = on-air. Three zones (indexCol,
            // headerBand, bodyArea) — see PreviewPanel.qml for the
            // detailed rationale.
            delegate: Rectangle {
                id: card

                readonly property bool   isActive: AppState.liveSubIndex === index
                readonly property bool   isHover:  pageMa.containsMouse
                // Ctrl+Arrow scrub target — where the operator is pointing
                // while the chord is held, which is NOT what the audience is
                // seeing. Deliberately dressed in the champagne preview
                // channel rather than crimson: the console already teaches
                // "champagne = staged, crimson = on-air", so a scrub reads as
                // a staged page that happens to be sitting in the Live list.
                // The live card keeps its crimson underneath, so the operator
                // can see both "on screen now" and "about to be" at once.
                readonly property bool   isScrub:  AppState.liveScrubIndex === index
                // True while the Live pane owns keyboard focus. When focus
                // moves to Schedule / Library / Preview, the crimson chrome
                // on the active card mutes — bg drops to neutral, border
                // drops to liveMuted desat-maroon. The channel identity
                // persists as a faint warm tint without shouting from an
                // unfocused pane. The "● LIVE" pill in the panel header is
                // NOT gated by this property — it lives in the header and
                // continues to read regardless of pane focus.
                readonly property bool   _paneFocused: AppState.activeFocusPanel === "live"
                readonly property string headLabel: (modelData && modelData.label && String(modelData.label).length > 0)
                                                    ? String(modelData.label)
                                                    : ""
                // Translation badge — scripture only. Songs/media omit the
                // separator and code entirely so absence doesn't perform.
                readonly property string translationCode:
                    (root.liveItem && root.liveItem.scriptureRef && root.liveItem.scriptureRef.translationCode)
                        ? String(root.liveItem.scriptureRef.translationCode)
                        : ""
                // Header band collapses to zero height when there's no
                // label and no translation code. Mirrors PreviewPanel.
                readonly property bool hasHeader: headLabel.length > 0
                                               || translationCode.length > 0

                // Inset on the right by space.lg + the scrollbar lane, so the
                // gap to the bar matches the space.lg gap on the left (equal
                // breathing room), with the bar beyond it at the panel edge.
                width:  pagesList.width - Theme.space.lg - Theme.size.scrollBar
                height: bodyArea.y + bodyArea.height + 1

                color: isScrub ? Theme.color.previewSubtle
                     : isActive && _paneFocused ? Theme.color.liveSubtle
                                                : isHover  ? Theme.color.overlay
                                                           : Theme.color.raised
                border.color: isScrub ? Theme.color.preview
                            : isActive
                              ? (_paneFocused ? Theme.color.live
                                              : Theme.color.liveMuted)
                            : isHover  ? Qt.rgba(177/255, 54/255, 52/255, 0.22)
                                       : "transparent"
                border.width: 1

                                
                // ── Index column (left rail) ────────────────────────────
                Rectangle {
                    id: indexCol
                    anchors.top:    parent.top
                    anchors.left:   parent.left
                    anchors.bottom: parent.bottom
                    anchors.topMargin:    1
                    anchors.leftMargin:   1
                    anchors.bottomMargin: 1
                    width: root._cardsFull ? 32 : 24

                    color: card.isScrub ? Theme.color.cueRailPreview
                         : card.isActive && card._paneFocused ? Theme.color.cueRailLive
                                                              : card.isHover  ? Theme.color.cueRailHover
                                                                              : Theme.color.cueRailIdle
                    
                    Text {
                        anchors.centerIn: parent
                        text: (index + 1).toString()
                        // Active text uses textPrimary (white) rather than
                        // a tinted crimson. Saturated reds like
                        // Theme.color.live sit at mid-luminance, so even
                        // lightened (Qt.lighter, 1.5x) they stay in the
                        // red family — close in brightness to the
                        // #4d1918 rail bg, giving the digit only a faint
                        // glow against it. The active "this is live" cue
                        // is already carried by the rail tint, the
                        // crimson card border, and the title in the
                        // header band; the digit doesn't also need to be
                        // red-on-red. White wins clarity outright.
                        color: (card.isActive || card.isScrub)
                                             ? Theme.color.textPrimary
                                             : Theme.color.textTertiary
                        font.family:    Theme.font.monoFamily
                        font.pixelSize: root._cardsFull ? Theme.font.bodySize : Theme.font.microSize
                        font.weight:    Theme.font.weightSemiBold
                                            }
                }

                // ── Vertical demarcator ─────────────────────────────────
                // Mirrors PreviewPanel — 1px line separating the indexCol
                // from the title/body area so the L-shape doesn't blur
                // into one continuous block when tints match.
                Rectangle {
                    id: vDivider
                    anchors.top:    parent.top
                    anchors.bottom: parent.bottom
                    anchors.left:   indexCol.right
                    anchors.topMargin:    1
                    anchors.bottomMargin: 1
                    width: 1
                    color: card.isActive && card._paneFocused
                           ? Qt.rgba(177/255, 54/255, 52/255, 0.30)
                           : Theme.color.borderSubtle
                                    }

                // ── Header band ─────────────────────────────────────────
                // Collapses to zero height when there's no label/translation.
                Rectangle {
                    id: headerBand
                    visible: card.hasHeader && root._cardMode !== "lines"
                    height:  visible ? (root._cardsFull ? 22 : 16) : 0
                    anchors.top:   parent.top
                    anchors.left:  vDivider.right
                    anchors.right: parent.right
                    anchors.rightMargin: 1
                    anchors.topMargin:   1

                    color: card.isScrub ? Theme.color.cueRailPreview
                         : card.isActive && card._paneFocused ? Theme.color.cueRailLive
                                                              : card.isHover  ? Theme.color.cueRailHover
                                                                              : Theme.color.cueRailIdle
                    
                    Text {
                        anchors.fill: parent
                        anchors.leftMargin:  Theme.space.sm
                        anchors.rightMargin: Theme.space.sm
                        verticalAlignment: Text.AlignVCenter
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

                // 1px horizontal divider — hides along with the header.
                Rectangle {
                    id: divider
                    visible: headerBand.visible
                    height:  visible ? 1 : 0
                    anchors.top:   headerBand.bottom
                    anchors.left:  vDivider.right
                    anchors.right: parent.right
                    anchors.rightMargin: 1
                    color: card.isActive && card._paneFocused
                           ? Qt.rgba(177/255, 54/255, 52/255, 0.30)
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
                        // Mirror PreviewPanel: RichText so the live card
                        // shows the same formatting the projection does.
                        textFormat:     Text.RichText
                        // One-line view folds the slide's lines together
                        // after its label, and clips at one line.
                        text: root._cardMode === "lines"
                              ? ((card.headLabel.length > 0
                                    ? "<b>" + card.headLabel.toUpperCase() + "</b>&nbsp;&nbsp;" : "")
                                 + LyricsService.dslToHtml(AppState.withVerseNumberSetting(modelData.content)
                                                               .split("\n").join(" / ")))
                              : LyricsService.dslToHtml(AppState.withVerseNumberSetting(modelData.content))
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
                        // Claim arrow-key navigation for this panel —
                        // mirrors PreviewPanel. Subsequent Up/Down moves
                        // through the live page list.
                        AppState.setActiveFocus("live")
                        // Push the page to the projection immediately.
                        // The Live pane is a control surface, not a
                        // preview — clicking a card is the operator
                        // commanding "audience sees this now", not just
                        // changing what the mini monitor renders.
                        // commitLivePage re-reads an edited song before
                        // committing (a bare setPage would re-show the
                        // pre-edit snapshot) and otherwise degrades to
                        // setPage, which is a no-op when the page is
                        // already current. Both paths leave a standing
                        // Clear alone.
                        AppState.commitLivePage(index)
                    }
                }
            }
        }

        // Wheel scrolls straight to a fixed step and stops at the ends,
        // with no momentum or overshoot (see DirectWheel).
        DirectWheel { target: pagesList }

        // ── Keyboard navigation ─────────────────────────────────────────
        // Mirrors PreviewPanel's Connections block but scrolls with
        // ListView.Center rather than ListView.Contain. Reason: the live
        // panel is the operator's "what's on the projector right now"
        // surface; keeping the active card centered means the cards
        // immediately before and after it are always visible, which is
        // what the operator looks at when deciding what to advance to
        // next. The preview panel uses Contain because that list is
        // about browsing stages, not anchoring on a single focal cue.
        Connections {
            target: AppState
            // Arrow-key navigation in the Live pane is a control gesture,
            // not a preview gesture — pressing Up/Down advances both the
            // operator's local highlight AND the audience-facing page.
            // Same rationale as the card-click handler (see pageMa above):
            // the Live pane is a control surface. setPage is a no-op when
            // the resolved index already matches, so clamp-at-bounds
            // keypresses don't burn a re-render.
            function onLiveNavigateUp()   { root._keyMove(function() { AppState.stepLivePage(-1) }) }
            function onLiveNavigateDown() { root._keyMove(function() { AppState.stepLivePage( 1) }) }
            // Home / End / Page Up / Page Down. Goes straight to the
            // projector, like the arrows.
            function onLiveJump(where) {
                const t = AppState.pageJumpTarget(root.pages, AppState.liveSubIndex, where)
                if (t >= 0 && t !== AppState.liveSubIndex)
                    root._keyMove(function() { AppState.commitLivePage(t) })
            }
            // ── Ctrl+Arrow scrub ────────────────────────────────────
            // Same clamp as the plain-arrow handlers above, minus the
            // commit: these only move AppState.liveScrubIndex, so the
            // projector holds whatever page it was already showing. The
            // first step departs from the live page (not from 0), so the
            // operator is always navigating relative to what the audience
            // can see.
            function onLiveScrubUp() {
                if (root.pages.length === 0) return
                const from = AppState.liveScrubIndex >= 0
                    ? AppState.liveScrubIndex : AppState.liveSubIndex
                AppState.liveScrubIndex = Math.max(from - 1, 0)
            }
            function onLiveScrubDown() {
                if (root.pages.length === 0) return
                const from = AppState.liveScrubIndex >= 0
                    ? AppState.liveScrubIndex : AppState.liveSubIndex
                AppState.liveScrubIndex = Math.min(from + 1,
                                                   root.pages.length - 1)
            }
            // Ctrl released. Clear the highlight BEFORE committing so the
            // card resolves straight to its live styling rather than
            // flashing champagne-over-crimson for a frame. A bare Ctrl tap
            // lands here with nothing staged and returns.
            function onLiveScrubCommit() {
                if (AppState.liveScrubIndex < 0) return
                const target = AppState.liveScrubIndex
                AppState.liveScrubIndex = -1
                if (target >= 0 && target < root.pages.length)
                    root._keyMove(function() { AppState.commitLivePage(target) })
            }
            function onLiveScrubIndexChanged() {
                // Keep the scrub highlight centered as it walks, matching
                // what onLiveSubIndexChanged does for the live page.
                if (!SettingsService.autoScrollLive) return
                if (pagesList.visible && AppState.liveScrubIndex >= 0
                                      && AppState.liveScrubIndex < root.pages.length) {
                    pagesList.positionViewAtIndex(AppState.liveScrubIndex,
                                                  ListView.Center)
                }
            }

            function onLiveSubIndexChanged() {
                // Fires on every liveSubIndex update: click, key, schedule
                // advance, etc. Arrow and jump keys centre the live card
                // (or leave the list alone when Settings > Scrolling turns
                // that off). Anything else, a click included, scrolls only
                // as far as needed to show the whole card, and not at all
                // when it is already in view.
                if (root._keyNav && !SettingsService.autoScrollLive) return
                if (pagesList.visible && AppState.liveSubIndex >= 0
                                      && AppState.liveSubIndex < root.pages.length) {
                    pagesList.positionViewAtIndex(AppState.liveSubIndex,
                                                  root._keyNav ? ListView.Center
                                                               : ListView.Contain)
                }
            }
        }
    }

    // ── Mini monitor ────────────────────────────────────────────────────
    // Rendering priority (top -> bottom of z-stack):
    //   1. Logo overlay (when AppState.showLogo) — always wins.
    //   2. ThemedMonitor — renders the live item through its resolved theme
    //      (or via MediaMonitor for image/video kinds). isClear / showLogo
    //      are passed through so the content layer suppresses itself when
    //      output is cleared or logo is up.
    //   3. Gradient backdrop (always behind everything).
    //
    // Audio: ownership flips with OutputService.projectionOpen. When the
    // projection window is on the audience screen, ProjectionScene's
    // MediaMonitor is the unmuted subscriber (audience-facing) and this
    // monitor goes muted — same audio bus, single voice. When projection
    // is parked (NDI-only mode, or no second monitor configured yet), the
    // live mini-monitor unmutes so the operator still hears the clip. The
    // shared MediaPlaybackService takes the OR of all subscribers'
    // wantsAudio votes, so flipping this flag is a real "this surface
    // wants audio" toggle rather than a double-routing concern.
    // Size + position policy mirrors PreviewPanel:
    //   • Compact: 160×90 thumb anchored left, with the item info
    //     column on the right (title + "Slide N of M").
    //   • Fullsize (media items): centered, expanded to fit the body area.
    // Live shares Preview's compact sizing rule. The crimson border on the
    // monitor frame is enough visual separation — making live physically
    // larger would over-emphasise it and break the paired-pane symmetry.
    Item {
        id: monitorWrap
        // Sits on the video transport when one is showing. The bar collapses
        // to zero height otherwise, so the monitor keeps its old bottom edge.
        anchors.bottom: liveTransport.top
        anchors.bottomMargin: root.showTransport ? Theme.space.sm : 0
        anchors.leftMargin: Theme.space.lg

        // Guard on isLive — otherwise the empty pages list on fresh open
        // (nothing live yet) would fire fullsize and the monitor would
        // bloom into the body, squashing the "Nothing live" EmptyState.
        // We only want to expand when there's a real live item *and* it
        // has no text pages to render (i.e. media items).
        readonly property bool fullsize: root.isLive && root.pages.length === 0
        readonly property real maxFullW: parent.width - Theme.space.lg * 2
        readonly property real maxFullH: parent.height - header.height
                                          - Theme.space.md
                                          - Theme.space.lg
                                          - (root.showTransport
                                                 ? liveTransport.implicitHeight + Theme.space.sm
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

        width:  fullsize ? Math.max(0, Math.min(maxFullW, maxFullH * 16 / 9)) : compactWidth
        height: width * 9 / 16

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

        Behavior on width  { NumberAnimation { duration: Theme.motion.normal; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: Theme.motion.normal; easing.type: Easing.OutCubic } }

        Rectangle {
            anchors.fill: parent
            radius: 0
            color: "#000000"
            border.color: root.isLive ? Theme.color.live : Theme.color.borderStrong
            border.width: 1.5
            clip: true

            Behavior on border.color { ColorAnimation { duration: Theme.motion.normal } }

            Rectangle {
                anchors.fill: parent
                anchors.margins: 1.5
                radius: 0
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#0d0d12" }
                    GradientStop { position: 1.0; color: "#050508" }
                }
            }

            ThemedMonitor {
                anchors.fill: parent
                anchors.margins: 1.5
                item: root.liveItem
                pageIndex: AppState.liveSubIndex
                // Mute when the audience-facing projection is up; unmute
                // when it's parked (NDI-only) so the operator still hears
                // the audio. See the audio-ownership paragraph above.
                muted: OutputService.projectionOpen
                isClear: AppState.isClear
                showLogo: AppState.showLogo
                // Mirror the audience's crop. The user instruction was
                // explicit: "Live Pane should only contain the section
                // being displayed." ProjectionService.cropRect is the
                // committed snapshot from the most recent goLive — image
                // and PDF live items render at that crop here, while
                // songs/scriptures get the identity rect their goLive()
                // overload resets to. No crop UI ever appears in Live
                // because LivePanel doesn't host CroppableMediaPreview;
                // only the rendered output reflects the operator's commit.
                cropRect: ProjectionService.cropRect
            }

            // Mirror the projection's logo overlay at mini-monitor scale —
            // LogoView renders the configured image OR video (or the
            // Crater mark fallback) so the operator sees exactly what the
            // audience is seeing. Declared last so it sits above
            // ThemedMonitor when both are active.
            LogoView {
                anchors.fill: parent
                anchors.margins: 1.5
                active: AppState.showLogo
                visible: AppState.showLogo
            }

            // And the timers and messages overlay, which sits above the logo
            // on the audience screen too. Without it a solid countdown could
            // cover the projector while this monitor still showed the slide.
            LiveOverlayLayer {
                anchors.fill: parent
                anchors.margins: 1.5
            }
        }
    }

    // ── Video transport ─────────────────────────────────────────────────
    // Position, remaining time and volume for the live clip. Read-only for
    // the picture: the operator cues and drives clips from Preview, so a
    // stray click here can never jump what the audience sees. Width follows
    // the (centered, fullsize) monitor so the seek bar lines up under the
    // picture, with a floor so the controls never crush on a short pane.
    MediaTransportBar {
        id: liveTransport
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.space.lg
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(parent.width - Theme.space.lg * 2,
                        Math.max(monitorWrap.width, 320))
        height: root.showTransport ? implicitHeight : 0
        visible: root.showTransport
        source: AppState.liveVideoUrl
        accent: Theme.color.live
        showAudio: true
        shortcutHints: true
        readOnly: true
        readOnlyHint: qsTr("Control this clip from Preview")
    }

    // ── Item info (right of monitor when compact) ──────────────────────
    // Shows the live item's title plus "Slide N of M". Hidden when the
    // monitor is fullsize (media takeover already commands attention) or
    // when nothing is live (the EmptyState above carries the message).
    Column {
        id: monitorInfo
        visible: !monitorWrap.fullsize && root.isLive
        anchors.left:           monitorWrap.right
        anchors.leftMargin:     Theme.space.lg
        anchors.right:          parent.right
        anchors.rightMargin:    Theme.space.lg
        anchors.verticalCenter: monitorWrap.verticalCenter
        spacing: Theme.space.xs

        Text {
            width: parent.width
            text:  root.liveItem && root.liveItem.title
                       ? String(root.liveItem.title)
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
                    .arg(AppState.liveSubIndex + 1)
                    .arg(root.pages.length)
            color: Theme.color.textSecondary
            font.family:    Theme.font.family
            font.pixelSize: Theme.font.smallSize
        }
    }
}
